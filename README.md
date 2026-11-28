# mujō

Personal NixOS flake: Niri on Wayland with the yami shell, a tmpfs root that resets every boot (impermanence), and user data on a LUKS2 volume opened at the lock screen. Two hosts: `main` (this machine: Intel CPU + AMD GPU, dual monitor) and `generic` (any x86_64 PC, set up by the installer below).

## Apply

```bash
nh os switch ~/nixconf/
# or
pkexec nixos-rebuild switch --flake /home/user/nixconf#main
```

**`--flake` must be an absolute path** — pkexec runs as root from `/root`. **`git add` new files first**; the flake only sees git-tracked source.

## Fresh install

> Run from a **NixOS live USB** (x86_64, UEFI recommended), not from the system being replaced.

### Guided installer

Connect to the internet, then:

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  run --accept-flake-config github:DamnShabu/mujo#install
```

A TUI in yami's style walks through 11 steps: pick the disk (the live USB and disks under 64 GB are hidden), choose a username and one password (it is both the login and the key of the encrypted data, and cannot be recovered), type the disk's name to confirm the wipe, and wait. Behind the screens it:

- partitions and formats with `disko` (tmpfs `/`, btrfs system volume, LUKS2 data volume);
- writes `nixos/hosts/generic/_machine.nix` for this PC (hardware config + disk) and your username;
- creates the Secure Boot and store-verify keys on the encrypted volume;
- copies the configured repo to `~/nixconf` on the encrypted volume;
- builds the system with live progress, then `nixos-install --system` installs the bootloader.

Nearly nothing compiles: `--accept-flake-config` adds this repo's binary cache (`mujo-cache.cachix.org`, also in `flake.nix` and `nixos/core/nix.nix`), so packages are downloaded; only small per-machine pieces (initrd, `/etc`, units) build, in seconds. The full log is in `/tmp/mujo-install.log`.

`--demo` walks through every screen with a fake disk and touches nothing: `nix run github:DamnShabu/mujo#install -- --demo`.

Legacy BIOS works too (GRUB; Secure Boot and the store tamper check are off), but UEFI is recommended.

### After the install

1. Remove the USB stick and restart. The session comes up behind the lock screen; your password unlocks the data.
2. Secure Boot (UEFI): after the first unlock the keys exist. Enforcing them is a firmware step, `docs/physical-security.md` §2a; check with `mujo-secureboot status`.
3. Rebuild with `#generic`, not `#main`: `pkexec nixos-rebuild switch --flake /home/user/nixconf#generic`.
4. `~/nixconf` starts with its own git history. To pull updates: `git -C ~/nixconf remote add origin https://github.com/DamnShabu/mujo`. Keep this machine's own `nixos/core/username`, `nixos/hosts/generic/_machine.nix` and `nixos/security/store-verify.pub` when merging: upstream's store-verify key would fail the tamper check on every boot.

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

### Keeping the cache current

After changes that touch packages, push the prebuilt closures so installs stay download-only (needs the Cachix token, `cachix authtoken …`, kept in `~/.config/cachix` on the data volume):

```bash
nix run .#cache-push
```

## Map

| Path | What |
|---|---|
| **`AGENTS.md`** | **Source of truth** — commands, constraints, layout, module discovery |
| `docs/` | Security, storage, privacy and performance specs |
| `nixos/overrides/README.md` | Machine-local drop-in modules |
| `flake.nix` | Entrypoint and module auto-discovery |
