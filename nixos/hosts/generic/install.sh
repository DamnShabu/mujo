#!/usr/bin/env bash
set -euo pipefail

MUJO_FLAKE="${MUJO_FLAKE:-}"
step="startup"
pwfile=""
workdir=""
ud=""
sbctl_conf=""

say() { gum style --bold --foreground 12 "$1"; }
die() {
  gum style --bold --foreground 196 "Error ($step): $1" >&2
  exit 1
}

cleanup() {
  set +e
  [ -n "$sbctl_conf" ] && rm -f "$sbctl_conf"
  if [ -n "$ud" ]; then
    mountpoint -q /mnt/var/lib/sbctl 2>/dev/null && umount /mnt/var/lib/sbctl 2>/dev/null
    mountpoint -q "$ud" 2>/dev/null && umount "$ud" 2>/dev/null
    rmdir "$ud" 2>/dev/null
    [ -e /dev/mapper/data ] && cryptsetup close data 2>/dev/null
  fi
  [ -n "$pwfile" ] && rm -f "$pwfile"
  [ -n "$workdir" ] && rm -rf "$workdir"
}

on_err() {
  local rc=$?
  gum style --bold --foreground 196 "Failed during [$step] (exit $rc)" >&2
  exit "$rc"
}

trap cleanup EXIT
trap on_err ERR

# 1. Preflight checks
step="1/11 Preflight checks"
[ "$(id -u)" -eq 0 ] || die "Run as root (with sudo)."
[ "$(uname -m)" = "x86_64" ] || die "x86_64 architecture is required."
[ -n "$MUJO_FLAKE" ] && [ -d "$MUJO_FLAKE" ] || die "Flake source path is missing."
curl -fsSIL --max-time 5 https://cache.nixos.org >/dev/null ||
  die "Network unreachable (cannot reach cache.nixos.org). Connect to the internet first."

bios=0
if [ ! -d /sys/firmware/efi ]; then
  bios=1
  gum style --border rounded --border-foreground 214 --padding "1 2" \
    "$(gum style --bold --foreground 214 'Legacy BIOS mode detected (/sys/firmware/efi not found)')" \
    "" \
    "Legacy BIOS boot works (GRUB), but Secure Boot and the boot-time" \
    "store tamper check (store-verify) will be disabled." \
    "UEFI is recommended — switch your firmware to UEFI mode if it has it."
  if ! gum confirm "Continue in legacy BIOS mode anyway?"; then
    exit 0
  fi
fi

# 2. Welcome
step="2/11 Welcome"
gum style --border rounded --border-foreground 12 --padding "1 2" \
  "$(gum style --bold 'mujō NixOS installer')" \
  "" \
  "Installs mujō (tmpfs root, btrfs /persist, LUKS2 encrypted user data, lanzaboote)." \
  "$(gum style --foreground 214 'Warning: the target disk you choose will be completely wiped.')"
if ! gum confirm "Continue to disk selection?"; then
  exit 0
fi

# 3. Disk selection
step="3/11 Select target disk"
say "[$step] Choose the target disk (live boot medium and disks under 64G are hidden)."

live_disks=" "
for mp in / /iso /nix/.ro-store /nix/store /run/initramfs/live; do
  src_dev=$(findmnt -n -o SOURCE "$mp" 2>/dev/null || true)
  src_dev="${src_dev%%\[*}"
  [ -b "$src_dev" ] || continue
  if [[ "$src_dev" == /dev/loop* ]]; then
    bf=$(losetup -n -O BACK-FILE "$src_dev" 2>/dev/null || true)
    [ -n "$bf" ] && src_dev=$(findmnt -n -o SOURCE -T "$bf" 2>/dev/null || true)
    src_dev="${src_dev%%\[*}"
  fi
  [ -b "$src_dev" ] || continue
  while read -r anc; do
    [ -b "/dev/$anc" ] && live_disks="${live_disks}/dev/${anc} "
  done < <(lsblk -s -n -o KNAME "$src_dev" 2>/dev/null || true)
done

choices=()
while read -r dev bytes type; do
  [ "$type" = "disk" ] || continue
  case "$dev" in /dev/zram* | /dev/loop* | /dev/sr* | /dev/fd*) continue ;; esac
  case "$live_disks" in *" $dev "*) continue ;; esac
  [ "$bytes" -ge 64000000000 ] || continue
  size_h=$(lsblk -dnpo SIZE "$dev" | xargs)
  model=$(lsblk -dnpo MODEL "$dev" 2>/dev/null | xargs || true)
  choices+=("$dev  $size_h  ${model:-unknown}")
done < <(lsblk -bdnpo NAME,SIZE,TYPE)

[ "${#choices[@]}" -gt 0 ] || die "No eligible disks >= 64G found (excluding live boot medium)."
picked=$(gum choose --header="Target disk:" "${choices[@]}")
disk_dev=$(awk '{print $1}' <<<"$picked")

by_id=""
for link in /dev/disk/by-id/*; do
  [ -e "$link" ] || continue
  case "$link" in *-part[0-9]*) continue ;; esac
  if [ "$(readlink -f "$link")" = "$disk_dev" ]; then
    case "$link" in
      */wwn-* | */nvme-eui.*) [ -n "$by_id" ] || by_id="$link" ;;
      *) by_id="$link"; break ;;
    esac
  fi
done
target_dev="${by_id:-$disk_dev}"

# 4. Username & Password
step="4/11 Account & encryption password"
say "[$step] Set your login name (home is always /home/user)."
default_user=$(tr -d '[:space:]' < "$MUJO_FLAKE/nixos/core/username")
while true; do
  username=$(gum input --value "$default_user" --prompt "Username: ")
  if [[ "$username" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] && [ "$username" != "root" ] && [ "$username" != "guest" ]; then
    break
  fi
  gum style --foreground 196 "Invalid username (use lowercase letters/digits/_/-, max 32 chars; not root/guest)."
done

say "[$step] Set your password (unlocks both login and encrypted data; unrecoverable if lost)."
while true; do
  pw=$(gum input --password --prompt "Password (min 8 chars): ")
  if [ "${#pw}" -lt 8 ]; then
    gum style --foreground 196 "Password must be at least 8 characters."
    continue
  fi
  pw2=$(gum input --password --prompt "Confirm password: ")
  if [ "$pw" != "$pw2" ]; then
    gum style --foreground 196 "Passwords do not match. Try again."
    continue
  fi
  break
done

umask_old=$(umask)
umask 077
pwfile=$(mktemp /tmp/mujo-pw.XXXXXX)
printf '%s' "$pw" > "$pwfile"
umask "$umask_old"
unset pw pw2

# 5. Summary + typed confirmation
step="5/11 Confirm disk wipe"
disk_base=$(basename "$disk_dev")
summary_lines=(
  "$(gum style --bold 'Installation summary')"
  "Disk:     $picked"
  "By-ID:    $target_dev"
  "Username: $username (home: /home/user)"
  "Layout:   tmpfs /, 40%VG system LV, LUKS2 encrypted data LV"
)
[ "$bios" = 1 ] && summary_lines+=("Boot:     Legacy BIOS (GRUB; Secure Boot & store-verify off)")
summary_lines+=("" "$(gum style --foreground 196 "ALL DATA ON $disk_dev WILL BE DESTROYED.")")
gum style --border rounded --border-foreground 214 --padding "1 2" "${summary_lines[@]}"

confirm=$(gum input --placeholder "$disk_base" --header "Type '$disk_base' to confirm wiping $disk_dev:")
if [ "$confirm" != "$disk_base" ]; then
  die "Confirmation '$confirm' did not match '$disk_base'. Nothing was modified."
fi

# 6. Prepare writable flake copy
step="6/11 Prepare flake configuration"
say "[$step] Generating hardware configuration for this machine..."
workdir=$(mktemp -d /tmp/mujo-install.XXXXXX)
cp -a "$MUJO_FLAKE"/. "$workdir"/
chmod -R u+w "$workdir"
printf '%s\n' "$username" > "$workdir/nixos/core/username"

hwcfg=$(nixos-generate-config --no-filesystems --show-hardware-config)
machine_header="{...}: {"
machine_boot=""
if [ "$bios" = 1 ]; then
  machine_header="{lib, ...}: {"
  machine_boot="  security.mujo.boot.secureBoot = lib.mkForce false;
  boot.loader.grub.devices = lib.mkForce [\"$target_dev\"];
  boot.loader.grub.efiSupport = lib.mkForce false;
  boot.loader.grub.efiInstallAsRemovable = lib.mkForce false;
"
fi
cat > "$workdir/nixos/hosts/generic/_machine.nix" <<EOF
$machine_header
  imports = [
    (
$hwcfg
    )
  ];
  disko.devices.disk.main.device = "$target_dev";
  disko.devices.lvm_vg.btrfs_vg.lvs.data.content.passwordFile = "$pwfile";
$machine_boot}
EOF
git -C "$workdir" init -q
git -C "$workdir" add -A

# 7. Partition, format, mount
step="7/11 Partition and format disk"
say "[$step] Running disko (destroy, format, mount)..."
disko --mode destroy,format,mount --yes-wipe-all-disks --flake "$workdir#generic"

# Strip format-time passwordFile before nixos-install and copying to ~/nixconf.
grep -v 'lvs\.data\.content\.passwordFile' "$workdir/nixos/hosts/generic/_machine.nix" > "$workdir/nixos/hosts/generic/_machine.nix.tmp"
mv "$workdir/nixos/hosts/generic/_machine.nix.tmp" "$workdir/nixos/hosts/generic/_machine.nix"
git -C "$workdir" add -A

# 8. Login password hash
step="8/11 Write login password hash"
say "[$step] Writing yescrypt password hash to /mnt/persist/passwd..."
install -d -m 755 /mnt/persist
(
  umask 077
  mkpasswd -m yescrypt -R 11 -s < "$pwfile" > /mnt/persist/passwd
)
chmod 600 /mnt/persist/passwd

# 9. Encrypted userdata: signing keys + repo copy
step="9/11 Populate encrypted data volume"
say "[$step] Preparing signing keys and copying repo to encrypted userdata..."
if [ ! -e /dev/mapper/data ]; then
  cryptsetup open --allow-discards --key-file="$pwfile" /dev/btrfs_vg/data data
fi
ud=$(mktemp -d /tmp/mujo-userdata.XXXXXX)
mount -t btrfs -o subvol=userdata,noatime,compress=zstd:1 /dev/mapper/data "$ud"

if [ "$bios" = 0 ]; then
  install -d -m 700 "$ud/sbctl"
  sbctl_conf=$(mktemp /tmp/mujo-sbctl.XXXXXX)
  printf 'keydir: %s/sbctl/keys\nguid: %s/sbctl/GUID\n' "$ud" "$ud" > "$sbctl_conf"
  sbctl --disable-landlock --config "$sbctl_conf" create-keys
  rm -f "$sbctl_conf"
  sbctl_conf=""

  (
    umask 077
    openssl genpkey -algorithm ed25519 -out "$ud/sbctl/mujo-store.key"
  )
  openssl pkey -in "$ud/sbctl/mujo-store.key" -pubout > "$workdir/nixos/security/store-verify.pub"
else
  rm -f "$workdir/nixos/security/store-verify.pub"
fi
git -C "$workdir" add -A

install -d -o 1000 -g 100 -m 700 "$ud/home/user"
install -d -o 1000 -g 100 -m 755 "$ud/home/user/nixconf"
cp -a "$workdir"/. "$ud/home/user/nixconf"/
chown -R 1000:100 "$ud/home/user/nixconf"

if [ "$bios" = 0 ]; then
  # Expose the encrypted sbctl keys during nixos-install so lzbt + mujoStoreSign sign the boot chain and store closure.
  install -d -m 700 /mnt/var/lib/sbctl
  mount --bind "$ud/sbctl" /mnt/var/lib/sbctl
fi

# 10. Install NixOS
step="10/11 Install NixOS"
say "[$step] Installing system closure and bootloader..."
nixos-install --flake "$workdir#generic" --root /mnt --no-root-passwd

# 11. Unmount & Done
step="11/11 Unmount and finish"
say "[$step] Unmounting filesystems and locking encrypted volume..."
mountpoint -q /mnt/var/lib/sbctl && umount /mnt/var/lib/sbctl
umount "$ud"
rmdir "$ud"
ud=""
umount -R /mnt
cryptsetup close data
vgchange -an btrfs_vg || true

done_lines=(
  "$(gum style --bold --foreground 10 'Installation complete!')"
  ""
  "1. Remove the live USB and reboot."
  "2. Log in with your password at the lock screen to unlock your data."
)
if [ "$bios" = 0 ]; then
  done_lines+=(
    "3. Secure Boot auto-enrollment files are prepared after your first unlock"
    "   (see docs/physical-security.md §2a to enforce Secure Boot in firmware)."
  )
fi
gum style --border rounded --border-foreground 10 --padding "1 2" "${done_lines[@]}"

if gum confirm "Reboot now?"; then
  systemctl reboot
fi
