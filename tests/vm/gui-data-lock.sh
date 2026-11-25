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

logout 1001; shot 3-logout-guest
check "guest logout: login screen" "loginctl list-sessions --no-legend | grep -q greeter"
check "guest logout: no guest started again" "! loginctl list-sessions --no-legend | grep -q ' 1001 '"

# a wrong password takes a while: greetd's PAM still tries it on the LUKS
# volume (argon2id, 1 GiB) after pam_unix's own failure delay. Typing into
# the screen while it still says "checking…" is lost.
vnc type wrongpass key enter; sleep 12; shot 4-login-wrong
check "login wrong password: no session" "! loginctl list-sessions --no-legend | grep -q ' user '"
check "login wrong password: data closed" "$locked_data"

vnc type secretsecret key enter; sleep 15; shot 5-login-password
check "login password: data open" "$open_data"
check "login password: session not locked" "! $session_locked"
# pi's preset (nixos/apps/pi.nix) is linked once ~/.pi is bound, fresh disk included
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

logout 1001; shot 8-logout-guest
check "guest logout: data closed" "$locked_data"
check "guest logout: home wiped" "! [ -e /home/guest/left-behind ] && [ -d /home/guest ]"
check "guest logout: its /tmp files wiped" "! [ -e /tmp/guest-left-behind ]"

echo "$fails failed"
exit $((fails > 0))
