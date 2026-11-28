# mujō

Personal NixOS flake for a single host, `main`: Intel CPU + AMD GPU, dual monitor, Niri on Wayland, tmpfs root with impermanence; user data on a LUKS2 volume opened at the lock screen.

## Apply

```bash
nh os switch ~/nixconf/
# or
pkexec nixos-rebuild switch --flake /home/user/nixconf#main
```

**`--flake` must be an absolute path** — pkexec runs as root from `/root`. **`git add` new files first**; the flake only sees git-tracked source.

## Fresh install

> Run from a **NixOS live USB** (UEFI, x86_64), not from the system being replaced.

### Guided installer

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  run --accept-flake-config github:DamnShabu/mujo#install
```

It wipes the chosen disk, partitions and formats (`disko`), sets your username and LUKS2/login password, generates `nixos/hosts/generic/_machine.nix`, creates Secure Boot and store-verify keys on the encrypted volume, copies the configured repo into `~/nixconf`, and runs `nixos-install --flake …#generic`. Legacy BIOS also works (with Secure Boot and `store-verify` disabled), though UEFI is recommended.

### Manual fallback

From a checkout of this repo on the live system (`git clone … nixconf && cd nixconf`):

```bash
# 1. Configure target hardware + user, and remove main's store-verify public key
#    (re-enable per docs/physical-security.md §2c after first unlock; an
#    unsigned fresh store otherwise stops boot at the tamper warning).
echo "<username>" > nixos/core/username
# Edit nixos/hosts/generic/_machine.nix with hardware-configuration + disko.devices.disk.main.device
rm -f nixos/security/store-verify.pub
git add -A

# 2. Partition + format + mount (`generic` or `.#hostMain` for main).
sudo nix --extra-experimental-features 'nix-command flakes' \
  run github:nix-community/disko -- --mode destroy,format,mount --flake .#generic

# 3. Login password hash (read by users.users.<name>.hashedPasswordFile).
nix-shell -p mkpasswd --run 'mkpasswd -m yescrypt -R 11 -s' | sudo tee /mnt/persist/passwd >/dev/null
sudo chmod 600 /mnt/persist/passwd

# 4. Copy the repo onto the encrypted `userdata` subvolume (NOT /mnt/persist/userdata,
#    which is on the plain root LV and gets hidden underneath the mount after unlock).
sudo mkdir -p /tmp/userdata
sudo mount -t btrfs -o subvol=userdata,noatime,compress=zstd:1 /dev/mapper/data /tmp/userdata
sudo install -d -o 1000 -g 100 -m 700 /tmp/userdata/home/user
sudo cp -a . /tmp/userdata/home/user/nixconf
sudo chown -R 1000:100 /tmp/userdata/home/user/nixconf
sudo umount /tmp/userdata

# 5. Install and reboot (`#generic` or `#main`).
sudo nixos-install --flake .#generic --root /mnt --no-root-passwd
reboot
```

The home is always `/home/user` (uid 1000); the login name comes from `nixos/core/username`.

> Reinstalling over an existing system: use `nixos-rebuild switch`, **not** `nixos-install`, to keep `/persist`.

## Map

| Path | What |
|---|---|
| **`AGENTS.md`** | **Source of truth** — commands, constraints, layout, module discovery |
| `docs/` | Security, storage, privacy and performance specs |
| `nixos/overrides/README.md` | Machine-local drop-in modules |
| `flake.nix` | Entrypoint and module auto-discovery |
