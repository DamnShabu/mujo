#!/usr/bin/env bash
# The data lock end to end, in the VM of gui.sh (already booted, untouched):
#
#   bash tests/vm/gui.sh DIR &   # wait for it to boot
#   bash tests/vm/gui-data-lock.sh DIR
#
# Drives the screen over VNC (seat0, as a real keyboard and mouse), checks
# state as root over the serial console, leaves a screenshot per step in DIR.
set -uo pipefail
dir=$(realpath "${1:?usage: gui-data-lock.sh DIR}")
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
vncdo=$(nix build --no-link --print-out-paths nixpkgs#python3Packages.vncdotool)/bin/vncdo
socat=$(nix build --no-link --print-out-paths nixpkgs#socat)/bin/socat
port=59$((RANDOM % 90 + 10))
$socat TCP-LISTEN:$port,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:"$dir/vnc" &
trap 'kill $!' EXIT
sleep 1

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
  sleep 15
}
# the guest button: centred, 84 px under the field (both screens, 1280x800)
# Away first: QEMU sends no motion for a position it already sent, and a
# fresh niri (the login screen) starts its pointer mid-screen.
guest() { vnc move 10 10 pause 0.3 move 640 569 pause 0.3 click 1; sleep 12; }

shot 1-boot
check "boot: data closed" "$locked_data"
check "boot: session starts locked" "$session_locked"
check "boot: no Secure Boot keys while locked" "! mountpoint -q /var/lib/sbctl && ! [ -e /var/lib/sbctl/keys ]"
# before the unlock no process of the user's but the session's own: niri
# takes no key bindings (a keyboard got a terminal in the moment before the
# lock), and the shell's unlock helper is not taken from the environment
check "boot: niri without key bindings" "[ -e /run/user/1000/mujo-niri-locked ] && pgrep -u 1000 -f 'niri --session --config' >/dev/null"
check "boot: unlock helper not in the session environment" "! tr '\\\\0' '\\\\n' < /proc/\$(pgrep -u 1000 -x yami-shell | head -1)/environ | grep -q YAMI_DATA_UNLOCK"

# the lock screen's guest never unlocks this session: one click logs it out
# and the login screen starts the guest account by itself
guest; sleep 10; shot 2-boot-guest
check "lock-screen guest: the guest account's session" "loginctl list-sessions --no-legend | grep -q ' 1001 guest '"
check "lock-screen guest: owner's session gone" "! loginctl list-sessions --no-legend | grep -q ' 1000 '"
check "lock-screen guest: data closed" "$locked_data"
check "lock-screen guest: request used up" "! [ -e /run/mujo/guest-next ]"

boot_id() { root 'cat /proc/sys/kernel/random/boot_id' | tr -d '[:space:]'; }
b=$(boot_id)
logout 1001; sleep 60; shot 3-logout-guest
# a guest session ends in a reboot (data-lock.nix: mujo-guest-wipe)
check "guest logout: rebooted" "[ \$(cat /proc/sys/kernel/random/boot_id) != $b ]"
check "guest logout: back on the locked owner session" "$locked_data && $session_locked"

# the lock screen opens the data, as after any boot
vnc type secretsecret key enter; sleep 15; shot 3a-unlock
check "unlock: data open" "$open_data"

# Sentry (sentry.py): plugging an input device in while locked wipes the data key
# (keyd grabs every keyboard, so its keys could not be watched); the lock screen's password brings it back.
since=$(root 'date +%s' | tr -d '[:space:]')
root "runuser -u \$(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 yami-shell msg lock" >/dev/null
sleep 5; shot 3c1-sentry-lock
check "sentry: locked with data open" "$session_locked && $open_data"
check "sentry: armed" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'armed, '"
qmp device_add '{"driver":"usb-kbd","id":"evil"}' >/dev/null
sleep 12; shot 3c2-sentry-wipe # 2 s sentry select loop + mujo-data-sleep
check "sentry: new input device detected" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'new input device while locked'"
check "sentry: data suspended, key wiped" "dmsetup info data | grep -q SUSPENDED && [ -e /run/mujo/data-locked ]"
check "sentry: wipe logged" "journalctl -u mujo-sentry --since @$since -o cat | grep -q 'key wiped: input device plugged in while locked'"
qmp device_del '{"id":"evil"}' >/dev/null
vnc type secretsecret key enter; sleep 15; shot 3c3-sentry-unlock
check "sentry: data back" "$open_data && ! dmsetup info data | grep -q SUSPENDED"
check "sentry: session unlocked" "! $session_locked"

logout; shot 3d-logout
check "logout: data closed" "$locked_data"

# a wrong password takes a while: greetd's PAM still tries it on the LUKS
# volume (argon2id, 1 GiB) after pam_unix's own failure delay. Typing into
# the screen while it still says "checking…" is lost.
vnc type wrongpass key enter; sleep 12; shot 4-login-wrong
check "login wrong password: no session" "! loginctl list-sessions --no-legend | grep -q ' user '"
check "login wrong password: data closed" "$locked_data"

vnc type secretsecret key enter; sleep 15; shot 5-login-password
check "login password: data open" "$open_data"
check "login password: session not locked" "! $session_locked"
# pi's preset (nixos/apps/pi/pi.nix) is linked once ~/.pi is bound, fresh disk included
check "login password: pi preset linked" "a=\$(getent passwd 1000 | cut -d: -f6)/.pi/agent && [ \$(readlink \$a/extensions) = /etc/pi-agent/extensions ] && [ \$(readlink \$a/skills) = /etc/pi-agent/skills ] && [ \$(readlink \$a/agents) = /etc/pi-agent/agents ]"
check "login password: Secure Boot keys from the data volume" "mountpoint -q /var/lib/sbctl && [ -e /persist/userdata/sbctl/keys/db/db.key ]"
# With the data already open, the helper still checks the password: it once
# answered "ok" to anything then, and the lock screen trusts that answer.
# socat: the VM's own, the one the PAM hook runs.
check "unlock helper: wrong password refused while open" "s=\$(grep -o '/nix/store/[^ ]*/bin/socat' \$(grep -o '/nix/store/[^ ]*mujo-data-unlock-pam' /etc/pam.d/greetd)) && ! printf wrong | \$s -t 120 - UNIX-CONNECT:/run/mujo-unlock.sock | grep -qx ok"
check "unlock helper: lock file root-only" "[ \$(stat -c %a /run/mujo-priv) = 700 ]"

logout; shot 6-logout
check "logout: data closed again" "$locked_data"
check "logout: Secure Boot keys gone" "! mountpoint -q /var/lib/sbctl"

guest; shot 7-login-guest
check "login-screen guest: the guest account's session" "loginctl list-sessions --no-legend | grep -q ' 1001 guest '"
check "login-screen guest: not the owner" "! loginctl list-sessions --no-legend | grep -q ' 1000 '"
check "login-screen guest: data closed" "$locked_data"
check "login-screen guest: not wheel" "! id -nG guest | grep -qw wheel"
check "login-screen guest: owner's plain files unreadable" "! runuser -u guest -- ls /persist/userplain/home/\$(id -un 1000) >/dev/null 2>&1"
check "login-screen guest: udisks hides the volume" "udisksctl info -b /dev/mapper/btrfs_vg-data | grep -q 'HintIgnore: *true'"
root 'runuser -u guest -- touch /home/guest/left-behind /tmp/guest-left-behind' >/dev/null

b=$(boot_id)
logout 1001; sleep 60; shot 8-logout-guest
check "guest logout: rebooted again" "[ \$(cat /proc/sys/kernel/random/boot_id) != $b ]"
check "guest logout: data closed" "$locked_data"
check "guest logout: home wiped" "! [ -e /home/guest/left-behind ] && [ -d /home/guest ]"
check "guest logout: its /tmp files wiped" "! [ -e /tmp/guest-left-behind ]"

# back on the locked owner session after the guest's restart: open the data for the suspend
vnc type secretsecret key enter; sleep 15; shot 9-unlock
check "unlock after the guest: data open" "$open_data"

# Suspend (data-sleep.nix): the programs frozen and pushed to the swapfile on
# the data volume, the key wiped, the password brings it back. A program that
# holds a known string stands in for the user's.
root "runuser -u \$(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --unit=mujo-test-secret bash -c 'x=\$(printf MUJOSECRET%.0s {1..200000}); sleep infinity'" >/dev/null
sleep 3
key_before=$(root 'dmsetup table --showkeys data | cut -d" " -f5' | tr -d '[:space:]')
sleep_verb=suspend
# shortcut: last, as in this VM virtio-gpu (virgl) breaks after S3: the next logout resets the VM into a hung firmware; upgrade when the VM GPU survives resume
root "systemctl $sleep_verb" >/dev/null 2>&1
sleep 20
qmp system_wakeup >/dev/null; sleep 10; shot 3b-suspend-wake
check "suspend: data suspended, key wiped" "dmsetup info data | grep -q SUSPENDED && [ \"\$(dmsetup table --showkeys data | cut -d' ' -f5)\" != '$key_before' ]"
check "suspend: lock screen asks for the data password" "[ -e /run/mujo/data-locked ] && $session_locked"
check "suspend: the program's memory went to the data volume" "c=\$(find /sys/fs/cgroup/user.slice -name mujo-test-secret.service) && [ \$(cat \$c/memory.current) -lt 1048576 ] && [ \$(cat \$c/cgroup.freeze) = 1 ]"
check "suspend: no other swap active" "! grep -q zram /proc/swaps"
vnc type wrongpass key enter; sleep 12
check "wake wrong password: still suspended" "dmsetup info data | grep -q SUSPENDED"
vnc type secretsecret key enter; sleep 15; shot 3c-resume
check "wake: data back" "$open_data && ! dmsetup info data | grep -q SUSPENDED"
check "wake: session unlocked" "! $session_locked"
check "wake: the program runs again" "c=\$(find /sys/fs/cgroup/user.slice -name mujo-test-secret.service) && [ \$(cat \$c/cgroup.freeze) = 0 ]"
check "wake: zram back, swapfile off" "grep -q zram /proc/swaps && ! grep -q swapfile /proc/swaps"
check "wake: swap limits restored" "[ \$(cat /sys/fs/cgroup/system.slice/memory.swap.max) = max ]"

echo "$fails failed"
exit $((fails > 0))
