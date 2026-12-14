# Storage and persistence model

mujō splits the disk between an unencrypted system volume and an encrypted user data volume so the machine can boot straight to the lock screen without a pre-boot passphrase, while keeping personal files, keys, and memory off plaintext storage. This guide explains the partition layout, where persisted files land, and how swap and crash dumps avoid leaking secrets.

## At a glance

- `/` lives in RAM (`tmpfs`, 25% of memory) and disappears on every reboot.
- The system volume (`btrfs_vg/root`) is unencrypted Btrfs so the machine boots unattended.
- The user data volume (`btrfs_vg/data`) is LUKS2-encrypted and stays closed until you unlock at the yami lock screen.
- Running swap uses compressed RAM (`zram`); suspend moves user memory to an encrypted swapfile and wipes the volume key.
- Core dumps to disk and hibernation are disabled.

## Disk and partition layout

Because `/` is a `tmpfs` in RAM, any file written outside an explicit persistence path vanishes on reboot. System binaries and machine state live on the plain Btrfs volume, while personal data stays on a separate LUKS2 volume with `initrdUnlock = false` and no `fileSystems` mount at boot, so startup never prompts for or waits on it.

```mermaid
flowchart LR
  SSD["NVMe SSD (GPT)"] --> ESP["ESP /boot (2G vfat)"]
  SSD --> VG["LVM: btrfs_vg"]
  VG --> RootLV["root (512G plain Btrfs)"]
  VG --> DataLV["data (LUKS2, 100%FREE)"]
  RootLV --> System["/nix & /persist/system"]
  RootLV --> Plain["/persist/userplain"]
  DataLV --> Data["/persist/userdata & usercache"]
```

A 1 MB BIOS boot partition (`EF02`) and an unused 16 GB swap partition from the original layout remain in the GPT table; the swap partition is never activated.

## How persistence tiers work

Modules declare state that must survive reboots using `persistence.*` options (see [the domain glossary](../CONTEXT.md) for tier definitions). Each tier maps to a directory tree under `/persist`, and encrypted trees stay unmounted until lock-screen unlock:

| Option | Backing path | Mounted | Typical contents |
| :--- | :--- | :--- | :--- |
| `persistence.data.*` | `/persist/userdata` | At unlock (LUKS2) | Home files, `~/.ssh`, browser profiles, Flatpak data, GNOME keyring, `.face` |
| `persistence.cache.*` | `/persist/usercache` | At unlock (LUKS2) | User caches, suspend `swapfile` |
| `persistence.plain.directories` | `/persist/userplain` | At boot (plain) | Pre-unlock look (yami, foot, btop themes, welcome state) |
| `persistence.directories` / `.files` | `/persist/system` | At boot (plain) | `/etc/nixos`, `/var/lib/nixos`, host SSH keys (`/var/log` only with `opsec.volatileLogs` off, `/etc/machine-id` only with `genericMachineId` off) |

> [!WARNING]
> `/persist/userplain`, `/persist/system`, and `/persist/passwd` live on the unencrypted `root` volume. Never store secrets in `persistence.plain` or `persistence.directories`.

Two paths cross the plain/encrypted boundary by design:

- **Signing keys (`/var/lib/sbctl`)**: Secure Boot and `store-verify` keys live at `/persist/userdata/sbctl` and are bind-mounted to `/var/lib/sbctl` only while `data` is open.
- **Login hash (`/persist/passwd`)**: Stored on the plain volume (`yescrypt`, 11 rounds) so PAM can verify logins before `data` is unlocked. Running `passwd` while `data` is open updates both `/persist/passwd` and the LUKS2 `data` passphrase together.

`/persist/userplain/home/user` is locked to mode `0700` so the guest account (`uid 1001`) cannot read the primary user's shell config or lock-screen wallpaper copy.

## What survives a reboot

| Location | Survives reboot | Readable from removed SSD | Notes |
| :--- | :--- | :--- | :--- |
| `/persist/userdata`, `/persist/usercache` | Yes | No (LUKS2 ciphertext) | Opened with login password; closed on logout |
| `/persist/userplain`, `/persist/system`, `/persist/passwd` | Yes | Yes (plain Btrfs) | Keep secrets out of plain tiers |
| `/nix`, `/boot` | Yes | Yes (plain Btrfs / vfat) | Public Nix store closures and signed EFI stubs; `/boot` is `umask=0077` |
| `/`, `/tmp`, `/run`, `/home/guest` | No (`tmpfs`) | No (RAM only) | Gone on power-off or reboot |

Run `mujo-inventory` to audit `/persist/userdata`, `/persist/usercache`, `/persist/system`, core dumps, and active swap devices for unexpected plaintext secrets.

## Swap, core dumps, and hibernation

Active swap is compressed RAM (`zram`), which vanishes on power loss. To keep user memory off plaintext disk during suspend, mujō creates `/persist/usercache/swapfile` inside the LUKS2 `data` volume, sized to RAM or half of the volume's free space.

Before sleep, mujō swaps off `zram`, freezes user applications, reclaims their pages into that swapfile, and wipes the volume key from RAM with `cryptsetup luksSuspend`. On wake, entering your password at the lock screen resumes the volume, thaws the programs, turns `zram` back on, and swaps off the swapfile. See [physical security](physical-security.md) for the full sleep and wake sequence.

Build-time assertions prevent plain swap or hibernation from being reintroduced:

- Every entry in `config.swapDevices` must set `randomEncryption.enable = true`.
- `boot.resumeDevice` must be unset (`""`). Hibernation is unsupported because the data volume's key is wiped on sleep.

Core dumps to disk are disabled (`Storage = "none"` and `ProcessSizeMax = 0` in `systemd-coredump`, backed by a hard PAM `core` limit of `0`).

## Btrfs snapshot discipline

Btrfs snapshots retain deleted file contents in older subvolume trees. Do not enable snapshots on the plain `root` volume unless `mujo-inventory` reports clean. Snapshots taken inside `btrfs_vg/data` inherit its LUKS2 encryption.

## Reference

| Item | Details | Source |
| :--- | :--- | :--- |
| Disk & LVM layout | `tmpfs` `/` (`size=25%`), `btrfs_vg/root` (512G), `btrfs_vg/data` (LUKS2, `100%FREE`) | `nixos/hosts/main/disko.nix` |
| Persistence options | `persistence.{data,cache,plain}` and system `persistence.{directories,files}` | `nixos/core/base.nix`, `nixos/core/impermanence.nix` |
| Unlock & `0700` guard | Defers `userdata`/`usercache`/`sbctl` mounts until unlock; sets `0700` on `userplain` | `nixos/security/data-lock.nix` |
| Suspend swap & wipe | Freezes app cgroups, swaps to `/persist/usercache/swapfile`, runs `luksSuspend` | `nixos/security/data-sleep.nix` |
| Swap, coredump, audit | `security.mujo.storage.encryptedSwap`, coredump limits, `mujo-inventory` | `nixos/security/storage.nix` |
| `zram` sysctls | `vm.swappiness = 150`, `vm.page-cluster = 0` | `nixos/hosts/main/_boot.nix` |
