#!/usr/bin/env bash
# Moves an installed host's user data (/persist/userdata, /persist/usercache)
# onto the encrypted data volume of disko.nix, in place, without a reinstall.
# As root, one phase at a time:
#
#   prepare  shrink the system volume to make room, create btrfs_vg/data
#   format   LUKS2 with the login password (checked), subvolumes, first copy
#   final    from a tty with the session logged out: last copy, the shell's
#            look to /persist/userplain, `nixos-rebuild boot`
#   cleanup  after a good boot of the new generation: delete the old copies,
#            system volume to disko.nix's 512G, the rest to the data
#
# Until cleanup, the old copies stay on the system volume (under the new
# mount), so the previous generation boots as before.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root: pkexec bash $0 $*" >&2; exit 1; }
if [ -z "${MIGRATE_TOOLS:-}" ]; then
  export MIGRATE_TOOLS=1
  exec nix shell nixpkgs#cryptsetup nixpkgs#perl nixpkgs#rsync -c bash "$0" "$@"
fi

vg=btrfs_vg
dev=/dev/$vg/data
user=$(id -un 1000)
home=/home/user
flake=/home/user/nixconf#main
plain=(.config/yami .local/state/yami .local/share/yami .local/share/icons .config/kitty .local/state/welcome .cache/yami)
G=$((1024 ** 3))
say() { printf '\n== %s\n' "$*"; }
die() { echo "stop: $*" >&2; exit 1; }
used() { btrfs filesystem usage -b "$1" | awk '/^ *Used:/ {print $2; exit}'; }

ask_password() { # sets pw, checked against the login password
  local h again
  h=$(cat /persist/passwd)
  read -rsp "login password of $user: " pw; echo
  [ "$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$pw" "$h")" = "$h" ] || die "not the login password"
  if [ "${1:-}" = twice ]; then
    read -rsp "again: " again; echo
    [ "$pw" = "$again" ] || die "the two differ"
  fi
}

open_data() {
  [ -e /dev/mapper/data ] && return
  ask_password
  printf %s "$pw" | cryptsetup open --allow-discards --disable-keyring --key-file=- "$dev" data
}

copy() { # copy [--delete]
  mkdir -p /mnt/data
  mountpoint -q /mnt/data || mount /dev/mapper/data /mnt/data
  for s in userdata usercache; do
    say "copy /persist/$s"
    rsync -aHAXS --info=progress2 "$@" /persist/$s/ /mnt/data/$s/
  done
}

case "${1:-}" in
prepare)
  lvs $vg/data >/dev/null 2>&1 && die "$vg/data exists already"
  u=$(used /persist)
  [ "$u" -lt $((1300 * G)) ] || die "$((u / G))G used: needs under 1300G to fit twice"
  say "system volume: 1500G filesystem in a 1600G volume"
  btrfs filesystem resize 1500G /persist
  lvreduce -y --fs ignore -L 1600G $vg/root
  btrfs filesystem resize max /persist
  lvcreate -y -l 100%FREE -n data $vg
  lvs $vg
  ;;
format)
  cryptsetup isLuks "$dev" && die "$dev is LUKS already"
  ask_password twice
  printf %s "$pw" | cryptsetup luksFormat -q --type luks2 --key-file=- "$dev"
  printf %s "$pw" | cryptsetup open --allow-discards --disable-keyring --key-file=- "$dev" data
  mkfs.btrfs -q /dev/mapper/data
  mkdir -p /mnt/data
  mount /dev/mapper/data /mnt/data
  btrfs subvolume create /mnt/data/userdata
  btrfs subvolume create /mnt/data/usercache
  copy
  umount /mnt/data
  say "first copy done. Next: log out, Ctrl+Alt+F2, log in, pkexec bash $0 final"
  ;;
final)
  pgrep -u "$user" -x niri >/dev/null && die "log out of the desktop first (a tty login is fine)"
  open_data
  copy --delete
  say "the shell's look, unencrypted, to /persist/userplain"
  for d in "${plain[@]}"; do
    for s in userdata usercache; do
      src=/persist/$s$home/$d
      [ -e "$src" ] || continue
      mkdir -p "/persist/userplain$home/$(dirname "$d")"
      rsync -aHAX --delete "$src/" "/persist/userplain$home/$d/"
    done
  done
  # the parents mkdir made: the user's, as in the home
  find /persist/userplain$home -type d -user root -exec chown 1000:users {} +
  umount /mnt/data
  cryptsetup close data
  say "nixos-rebuild boot"
  nixos-rebuild boot --flake "$flake"
  say "done. reboot: the session starts locked, your password opens the data"
  ;;
cleanup)
  mountpoint -q /persist/userdata || die "the data volume is not mounted: unlock first, on the new generation"
  [ "$(findmnt -no SOURCE /persist/userdata)" = "/dev/mapper/data[/userdata]" ] || die "/persist/userdata is not the data volume"
  mkdir -p /mnt/old
  mount -o subvol=/persist /dev/$vg/root /mnt/old
  say "delete the old copies on the system volume"
  # contents only: the dirs are the data volume's mount points (same dentry
  # via /persist), so removing them fails with EBUSY
  find /mnt/old/userdata /mnt/old/usercache -xdev -mindepth 1 -delete
  umount /mnt/old
  btrfs filesystem sync /persist
  u=$(used /persist)
  [ "$u" -lt $((400 * G)) ] || die "$((u / G))G still used on the system volume: not shrinking"
  say "system volume to 512G, the rest to the data"
  btrfs filesystem resize 500G /persist
  lvreduce -y --fs ignore -L 512G $vg/root
  btrfs filesystem resize max /persist
  lvextend -l +100%FREE $vg/data
  cryptsetup resize data
  btrfs filesystem resize max /persist/userdata
  lvs $vg
  ;;
*)
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
  ;;
esac
