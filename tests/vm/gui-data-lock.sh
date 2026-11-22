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
logout() {
  root 'runuser -u $(id -un 1000) -- env XDG_RUNTIME_DIR=/run/user/1000 NIRI_SOCKET=$(ls /run/user/1000/niri.*.sock) niri msg action quit --skip-confirmation' >/dev/null
  sleep 15
}
# the guest button: centred, 84 px under the field (both screens, 1280x800)
# Away first: QEMU sends no motion for a position it already sent, and a
# fresh niri (the login screen) starts its pointer mid-screen.
guest() { vnc move 10 10 pause 0.3 move 640 569 pause 0.3 click 1; sleep 12; }

shot 1-boot
check "boot: data closed" "$locked_data"
check "boot: session starts locked" "$session_locked"

guest; shot 2-boot-guest
check "lock-screen guest: unlocked" "! $session_locked"
check "lock-screen guest: data still closed" "$locked_data"

logout; shot 3-logout-guest
check "guest logout: login screen" "loginctl list-sessions --no-legend | grep -q greeter"
check "guest logout: data closed" "$locked_data"

vnc type wrongpass key enter; sleep 5; shot 4-login-wrong
check "login wrong password: no session" "! loginctl list-sessions --no-legend | grep -q ' user '"
check "login wrong password: data closed" "$locked_data"

vnc type secretsecret key enter; sleep 15; shot 5-login-password
check "login password: data open" "$open_data"
check "login password: session not locked" "! $session_locked"

logout; shot 6-logout
check "logout: data closed again" "$locked_data"

guest; shot 7-login-guest
check "login-screen guest: session" "loginctl list-sessions --no-legend | grep -q ' user '"
check "login-screen guest: not locked" "! $session_locked"
check "login-screen guest: data closed" "$locked_data"
check "login-screen guest: pass used up" "! [ -e /run/mujo/guest-pass ]"
check "login-screen guest: udisks hides the volume" "udisksctl info -b /dev/mapper/btrfs_vg-data | grep -q 'HintIgnore: *true'"

logout; shot 8-logout-guest
check "second guest logout: data closed" "$locked_data"

echo "$fails failed"
exit $((fails > 0))
