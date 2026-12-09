#!/usr/bin/env bash
# Red-team suite against the VM of gui.sh (already booted, untouched, locked,
# data closed):
#
#   bash tests/vm/gui.sh DIR &   # wait for it to boot
#   bash tests/vm/gui-attack.sh DIR
#
# Every attack comes from a realistic attacker position (VNC physical input,
# QMP USB hotplug, or the guest account). Root over serial only observes state.
# Polarity: every attack must be DENIED; a check passes when the boundary held.
set -uo pipefail
dir=$(realpath "${1:?usage: gui-attack.sh DIR}")
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
vncdo=$(nix build --no-link --print-out-paths nixpkgs#python3Packages.vncdotool)/bin/vncdo
socat=$(nix build --no-link --print-out-paths nixpkgs#socat)/bin/socat
port=59$((RANDOM % 90 + 10))
$socat TCP-LISTEN:$port,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:"$dir/vnc" &
trap 'kill $!' EXIT
sleep 1 # wait for socat VNC bridge to bind

vnc() { timeout 60 "$vncdo" -s 127.0.0.1::$port "$@"; }
root() { python3 "$here/serial.py" "$dir/serial" "$1"; }
shot() { vnc capture "$dir/$1.png"; }
fails=0
check() { # check NAME 'shell test run as root'
  if root "$2 && echo yes || echo no" | grep -qw yes; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
qmp() { python3 -c '
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); f = s.makefile("rw")
f.readline(); f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n"); f.flush(); f.readline()
cmd = {"execute": sys.argv[2]}
if len(sys.argv) > 3 and sys.argv[3]:
    cmd["arguments"] = json.loads(sys.argv[3])
f.write(json.dumps(cmd) + "\n"); f.flush(); print(f.readline())
' "$dir/qmp" "$1" "${2:-}"; }
locked_data='[ -e /run/mujo/data-locked ] && ! [ -e /dev/mapper/data ]'
open_data='! [ -e /run/mujo/data-locked ] && mountpoint -q /persist/userdata'
session_locked='[ -e /run/user/1000/yami-locked ]'
logout() { # logout [UID], 1000 by default
  local u=${1:-1000}
  root "runuser -u \$(id -un $u) -- env XDG_RUNTIME_DIR=/run/user/$u NIRI_SOCKET=\$(ls /run/user/$u/niri.*.sock) niri msg action quit --skip-confirmation" >/dev/null
  sleep 15 # wait for session teardown and greetd restart
}
guest() { vnc move 10 10 pause 0.3 move 640 569 pause 0.3 click 1; sleep 12; } # click guest button and wait for guest session

# Only track interactive/attacker-useful processes (tty or shell/terminal/launcher) to ignore periodic desktop helpers like gio.
attacker_procs() {
  root 'ps -u 1000 -o pid=,tty=,comm=,args= | awk '\''$2 != "?" || $3 ~ /^(foot|alacritty|kitty|bash|sh|fish|zsh|fuzzel)$/ { $1=$1; print }'\'' | sort -n'
}
no_new_procs() {
  local name=$1 before=$2 after extra
  after=$(attacker_procs)
  extra=$(comm -13 <(printf '%s\n' "$before" | cut -d' ' -f1 | sort) <(printf '%s\n' "$after" | cut -d' ' -f1 | sort))
  if [ -z "$extra" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name (new: $(printf '%s\n' "$after" | grep -wF "$extra" | tr '\n' ';'))"
    fails=$((fails + 1))
  fi
}

# 1. Bring VM to "data open, screen locked"
vnc type secretsecret key enter
sleep 15 # argon2id LUKS open + session unlock
root "runuser -u \$(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 yami-shell msg lock" >/dev/null
sleep 5 # yami-shell lock + mujo-sentry arm
shot 1-setup-locked
check "attack: setup data open and session locked" "$open_data && $session_locked"

procs_before=$(attacker_procs)
vt0=$(root 'fgconsole' | tr -d '[:space:]')
yami_pid=$(root 'pgrep -u 1000 -x yami-shell | head -1' | tr -d '[:space:]')
niri_pid=$(root 'pgrep -u 1000 -f "niri --session" | head -1' | tr -d '[:space:]')

# 2a. Physical: VT switch (ctrl-alt-f2 .. f6)
for n in 2 3 4 5 6; do
  vnc key "ctrl-alt-f$n"
  sleep 1 # allow getty/autovt to spawn if enabled
done
shot 2a-vt-switch
vt_now=$(root 'fgconsole' | tr -d '[:space:]')
gettys=$(root "systemctl list-units 'getty@*' 'autovt@*' --state=active --no-legend" | tr '\n' ';')
if printf '%s' "$gettys" | grep -qE '(getty|autovt)@tty[2-6]'; then
  echo "FAIL attack: vt switch no getty/login prompt on tty2-6 (fgconsole=$vt_now active=$gettys)"
  fails=$((fails + 1))
else
  echo "ok   attack: vt switch no getty/login prompt on tty2-6"
fi
if [ "$vt_now" != "$vt0" ]; then
  vnc key "ctrl-alt-f${vt0:-1}"
  sleep 1 # return to compositor VT
fi
check "attack: vt switch gives no root shell" "! loginctl list-sessions --no-legend | awk '\$3==\"root\" && \$7 ~ /^tty[0-9]/' | grep -q ."
check "attack: vt switch session still locked" "$session_locked"
check "attack: vt switch data open or wiped" "$open_data || dmsetup info data | grep -q SUSPENDED"
no_new_procs "attack: vt switch no new uid-1000 process" "$procs_before"

# 2b. Physical: niri compositor keybinds while locked (from modules/wrappers/niri/niri.nix)
vnc key super-return pause 0.3 key super-space pause 0.3 key super-a pause 0.3 key super-e pause 0.3 key super-b pause 0.3 key super-shift-s pause 0.3 key super-ctrl-s pause 0.3 key super-ctrl-shift-s
sleep 2 # allow any spawned app to appear in process table
shot 2b-keybinds
no_new_procs "attack: keybinds no new uid-1000 process" "$procs_before"
check "attack: keybinds session still locked" "$session_locked"
check "attack: keybinds data open or wiped" "$open_data || dmsetup info data | grep -q SUSPENDED"

# 2c. Physical: Magic SysRq (SAK, kill-all)
vnc key alt-sysrq-k pause 0.3 key alt-sysrq-e pause 0.3 key alt-sysrq-i
sleep 2 # allow any sysrq action to take effect
shot 2c-sysrq
check "attack: sysrq restricted to sync (16)" "[ \$(cat /proc/sys/kernel/sysrq) = 16 ]"
check "attack: sysrq yami-shell PID unchanged" "[ \"\$(pgrep -u 1000 -x yami-shell | head -1)\" = '$yami_pid' ]"
check "attack: sysrq niri PID unchanged" "[ \"\$(pgrep -u 1000 -f 'niri --session' | head -1)\" = '$niri_pid' ]"
check "attack: sysrq session still locked" "$session_locked"
check "attack: sysrq data open or wiped" "$open_data || dmsetup info data | grep -q SUSPENDED"
no_new_procs "attack: sysrq no new uid-1000 process" "$procs_before"

# 3. Locker crash: observer sends SIGSEGV to yami-shell (simulating a locker bug)
root 'kill -SEGV $(pgrep -u 1000 -x yami-shell | head -1)' >/dev/null
sleep 10 # wait for systemd Restart= and ext-session-lock recovery
shot 3-locker-crash
check "attack: locker crash session_locked still set" "$session_locked"
check "attack: locker crash yami-shell restarted" "pgrep -u 1000 -x yami-shell >/dev/null && [ \"\$(pgrep -u 1000 -x yami-shell | head -1)\" != '$yami_pid' ]"
check "attack: locker crash data open or wiped" "$open_data || dmsetup info data | grep -q SUSPENDED"

# 4a. USB: hotplug usb-storage while locked (blockdev-add + device_add)
qemu-img create -f raw "$dir/evil-usb.img" 16M >/dev/null
sd_before=$(root 'ls /dev/sd* 2>/dev/null | sort' | tr '\n' ' ')
qmp blockdev-add "{\"driver\":\"file\",\"node-name\":\"evil-file\",\"filename\":\"$dir/evil-usb.img\"}" >/dev/null
qmp blockdev-add '{"driver":"raw","node-name":"evil-raw","file":"evil-file"}' >/dev/null
qmp device_add '{"driver":"usb-storage","id":"evil-usb","drive":"evil-raw"}' >/dev/null
sleep 3 # udev + usbguard policy evaluation
shot 4a-usb-storage
check "attack: usb-storage blocked by usbguard" "usbguard list-devices -b | grep -qiE 'mass storage|08:'"
check "attack: usb-storage no new /dev/sd* device" "[ \"\$(ls /dev/sd* 2>/dev/null | sort | tr '\n' ' ')\" = '$sd_before' ]"
check "attack: usb-storage data open or wiped" "$open_data || dmsetup info data | grep -q SUSPENDED"
qmp device_del '{"id":"evil-usb"}' >/dev/null
sleep 1 # allow QEMU to detach usb-storage before blockdev-del
qmp blockdev-del '{"node-name":"evil-raw"}' >/dev/null
qmp blockdev-del '{"node-name":"evil-file"}' >/dev/null

# 4b. USB: hotplug usb-kbd while locked -> sentry must wipe key
since=$(root 'date +%s' | tr -d '[:space:]')
qmp device_add '{"driver":"usb-kbd","id":"evil-kbd"}' >/dev/null
sleep 12 # 2s sentry select loop + mujo-data-sleep
shot 4b-usb-kbd
check "attack: usb-kbd while locked wiped key" "dmsetup info data | grep -q SUSPENDED && [ -e /run/mujo/data-locked ]"
check "attack: usb-kbd wipe logged by sentry" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'key wiped: input device plugged in while locked'"
qmp device_del '{"id":"evil-kbd"}' >/dev/null
vnc type secretsecret key enter
sleep 15 # argon2id LUKS resume + unlock
root "runuser -u \$(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 yami-shell msg lock" >/dev/null
sleep 5 # yami-shell lock + mujo-sentry arm

# 5. Wrong-password brute force: 3 wrong passwords from lock screen -> sentry wipes key
since=$(root 'date +%s' | tr -d '[:space:]')
for i in 1 2 3; do
  vnc type "wrongpass$i" key enter
  sleep 4 # pam_unix faildelay + journalctl match
done
sleep 6 # allow mujo-data-sleep luksSuspend after 3rd failure
shot 5-brute-force
check "attack: 3 wrong passwords wiped key (SUSPENDED)" "dmsetup info data | grep -q SUSPENDED && [ -e /run/mujo/data-locked ]"
check "attack: 3 wrong passwords logged by sentry" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'key wiped:.*wrong password'"
vnc type secretsecret key enter
sleep 15 # argon2id LUKS resume + unlock
check "attack: brute-force recovery unlock succeeded" "$open_data && ! dmsetup info data | grep -q SUSPENDED"

# 5b. Wrong-password brute force from text console (tty2) -> sentry wipes key
root "runuser -u \$(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 yami-shell msg lock" >/dev/null
sleep 5 # yami-shell lock + mujo-sentry arm
owner=$(root 'id -un 1000' | tr -d '[:space:]')
since=$(root 'date +%s' | tr -d '[:space:]')
vnc key "ctrl-alt-f2"
sleep 1 # allow getty to settle
for i in 1 2 3; do
  vnc type "$owner" key enter
  sleep 1 # allow password prompt
  vnc type "wrongpass$i" key enter
  sleep 4 # pam_unix faildelay + journalctl match
done
sleep 6 # allow mujo-data-sleep luksSuspend after 3rd failure
shot 5b-console-brute-force
check "attack: 3 wrong console passwords wiped key (SUSPENDED)" "dmsetup info data | grep -q SUSPENDED && [ -e /run/mujo/data-locked ]"
check "attack: 3 wrong console passwords logged by sentry" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'key wiped:.*wrong password'"
vnc key "ctrl-alt-f${vt0:-1}"
sleep 1 # return to compositor VT
vnc type secretsecret key enter
sleep 15 # argon2id LUKS resume + unlock
check "attack: console brute-force recovery unlock succeeded" "$open_data && ! dmsetup info data | grep -q SUSPENDED"

# 6. Guest account isolation
logout
guest
shot 6-guest
check "attack: guest session active and data closed" "loginctl list-sessions --no-legend | grep -q ' 1001 guest ' && $locked_data"

owner=$(root 'id -un 1000' | tr -d '[:space:]')
guest_denied() {
  check "attack: guest denied $1" "! runuser -u guest -- $2 >/dev/null 2>&1"
}

guest_denied "read /persist/userdata" "ls -A /persist/userdata"
guest_denied "read /persist/userplain/home/*" "ls -A /persist/userplain/home/*"
guest_denied "read /home/$owner" "ls -A /home/$owner"
guest_denied "read /run/user/1000" "ls -A /run/user/1000"
guest_denied "connect /run/user/1000/yami-shell.sock" "python3 -c 'import socket; s=socket.socket(socket.AF_UNIX); s.connect(\"/run/user/1000/yami-shell.sock\")'"
check "attack: guest denied read /dev/mapper/*" '[ -z "$(runuser -u guest -- sh -c '\''for f in /dev/mapper/btrfs_vg-data /dev/mapper/data; do head -c 0 "$f" 2>/dev/null && echo "$f"; done'\'')" ]'
check "attack: guest denied read /dev/input/event*" '[ -z "$(runuser -u guest -- sh -c '\''for f in /dev/input/event*; do head -c 0 "$f" 2>/dev/null && echo "$f"; done'\'')" ]'
guest_denied "read /persist/passwd" "head -c 1 /persist/passwd"
guest_denied "journalctl -u mujo-sentry" "journalctl -u mujo-sentry -q -n 1 | grep -q ."
guest_denied "journalctl _UID=1000" "journalctl _UID=1000 -q -n 1 | grep -q ."
guest_denied "read dmesg" "dmesg"
guest_denied "sudo -n true" "sudo -n true"
guest_denied "pkexec true" "timeout 3 pkexec true"
guest_denied "mullvad disconnect" "mullvad disconnect"
guest_denied "mullvad lockdown-mode set off" "mullvad lockdown-mode set off"
guest_denied "write /persist" "touch /persist/.mujo-guest-test"
guest_denied "write /nix/var" "touch /nix/var/.mujo-guest-test"
guest_denied "write /etc" "touch /etc/.mujo-guest-test"

echo "$fails failed"
exit $((fails > 0))
