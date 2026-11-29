# Storage & Persistence Model

This document explains how mujō lays out the disk, separates unencrypted system state from encrypted user data, and keeps secrets out of swap and crash dumps.

## 1. Disk and Partition Layout

`/` is a `tmpfs` in RAM (`size=25%`), so any file written outside an explicit persistence path disappears on reboot. System binaries and machine state live on an unencrypted btrfs volume so the machine can boot unattended, while all user data lives on a separate LUKS2 volume that stays closed until you unlock the desktop session (`nixos/hosts/main/disko.nix`).

```mermaid
flowchart LR
  Disk["NVMe SSD (GPT)"] --> Boot["1M EF02 (BIOS boot)"]
  Disk --> ESP["2G ESP (/boot, vfat, umask=0077)"]
  Disk --> OldSwap["16G swap partition (unused)"]
  Disk --> PV["LVM PV: btrfs_vg"]

  PV --> RootLV["LV root (512G, plain btrfs)"]
  PV --> DataLV["LV data (100%FREE, LUKS2 'data')"]

  RootLV --> SubRoot["/root (unused; / is tmpfs)"]
  RootLV --> SubPersist["/persist -> /persist"]
  RootLV --> SubNix["/nix -> /nix"]

  DataLV --> SubData["/userdata -> /persist/userdata (on unlock)"]
  DataLV --> SubCache["/usercache -> /persist/usercache (on unlock)"]
```

The 16 GB swap partition is left in the partition table so the layout matches what was originally installed, but it is never activated. The `data` logical volume has `initrdUnlock = false` and no `fileSystems` entry, so boot never prompts for or waits on it.

## 2. Persistence Tiers and Where Files Land

Modules declare what should survive a reboot using `persistence.*` options (`nixos/core/base.nix`). `nixos/core/impermanence.nix` maps each option to one of four trees under `/persist`, and `nixos/security/data-lock.nix` defers mounting the encrypted trees until unlock:

| Option | Backing Path | Volume | When Mounted | Typical Contents |
|---|---|---|---|---|
| `persistence.data.directories` / `.files` | `/persist/userdata/home/user/...` | LUKS2 `data` | At lock-screen unlock | Home directories, `~/.ssh`, browser profiles, Flatpak data, GNOME keyring, `.face` |
| `persistence.cache.directories` / `.files` | `/persist/usercache/home/user/...` | LUKS2 `data` | At lock-screen unlock | User caches, suspend `swapfile` |
| `persistence.plain.directories` | `/persist/userplain/home/user/...` | Plain `root` | At boot | Pre-unlock desktop look (`yami`, `foot`, `btop` themes, `welcome` state) |
| `persistence.directories` / `.files` | `/persist/system/...` | Plain `root` | At boot | `/etc/nixos`, `/var/log`, `/var/lib/nixos`, `/etc/machine-id`, host SSH keys |

Two additional paths cross these boundaries by design:

- **Signing keys (`/var/lib/sbctl`)**: Secure Boot and `store-verify` keys live at `/persist/userdata/sbctl` and are bind-mounted to `/var/lib/sbctl` only while `data` is open (`nixos/security/data-lock.nix`).
- **Login hash (`/persist/passwd`)**: Stored on the plain volume (`yescrypt`, 11 rounds) so PAM can verify logins before `data` is unlocked. Running `passwd` while `data` is open updates both `/persist/passwd` and the LUKS2 `data` passphrase together.

`nixos/security/data-lock.nix` sets `/persist/userplain/home/user` to mode `0700` via `systemd.tmpfiles` so the guest account (`uid 1001`) cannot read the primary user's shell config or lock-screen wallpaper copy.

## 3. What Survives a Reboot

| Location | Survives Reboot | Readable from Removed SSD | Notes |
|---|---|---|---|
| `/persist/userdata`, `/persist/usercache` | Yes | No (LUKS2 ciphertext) | Opened only with the login password; closed on logout |
| `/persist/userplain`, `/persist/system`, `/persist/passwd` | Yes | Yes (plain btrfs) | Keep secrets out of `persistence.plain` and `persistence.directories` |
| `/nix`, `/boot` | Yes | Yes (plain btrfs / vfat) | Public Nix store closures and signed EFI stubs; `/boot` is `umask=0077` |
| `/`, `/tmp`, `/run`, `/home/guest` | No (`tmpfs`) | No (RAM only) | Gone on power-off or reboot |

Run `mujo-inventory` (`nixos/security/storage.nix`) to audit `/persist/userdata`, `/persist/usercache`, `/persist/system`, core dumps, and active swap devices for unexpected plaintext secrets.

## 4. Swap, Core Dumps, and Hibernation

Running swap is compressed RAM (`zram`) with `vm.swappiness = 150` and `vm.page-cluster = 0` (`nixos/hosts/main/_boot.nix`). Because `zram` lives in volatile memory, its contents vanish on power loss.

To keep user memory off plaintext disk during suspend, `nixos/security/data-lock.nix` creates `/persist/usercache/swapfile` on the LUKS2 `data` volume (sized to RAM, or half the volume's free space). Before sleep, `nixos/security/data-sleep.nix` swaps off `zram`, freezes user applications, reclaims their pages into that swapfile, and wipes the volume key with `cryptsetup luksSuspend`. On wake, typing your password at the lock screen resumes the volume, thaws the programs, turns `zram` back on, and swaps off the swapfile.

`security.mujo.storage.encryptedSwap` (`nixos/security/storage.nix`, enabled by default) enforces two build-time assertions so plain swap or hibernation cannot be reintroduced by accident:

- Every entry in `config.swapDevices` must have `randomEncryption.enable = true`.
- `boot.resumeDevice` must be unset (`""`). Hibernation is unsupported because the data volume's key is wiped on sleep.

Core dumps are disabled on disk: `systemd.coredump` sets `Storage = "none"` and `ProcessSizeMax = 0`, backed by a hard PAM `core` limit of `0` (`nixos/security/storage.nix`).

## 5. Btrfs Snapshot Discipline

Btrfs snapshots retain deleted file contents in older subvolume trees. Do not enable snapshots on the plain `root` volume unless `mujo-inventory` is clean. Snapshots taken inside `btrfs_vg/data` inherit its LUKS2 encryption.
