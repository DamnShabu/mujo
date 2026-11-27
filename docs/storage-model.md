# Mujo Storage & Persistence Model

This document specifies the storage layout, persistence classification, swap leakage prevention, and snapshot discipline in Mujo.

---

## 1. Storage Architecture & Partition Layout

Managed by Disko (`nixos/hosts/main/disko.nix`). The system is plain; the user's data is LUKS2; swap is zram plus a swapfile on the data volume:

```
GPT Disk Partition Table
├── BIOS boot          ── 1 MB (EF02)
├── ESP (/boot)        ── 2 GB FAT32 (signed lanzaboote stubs)
├── (unused)           ── 16 GB, formerly random-keyed swap
└── LVM PV ── btrfs_vg
     ├── root (512 GB, plain btrfs)
     │    ├── /root     ── unused; / is tmpfs (size=25%)
     │    ├── /persist  ── system state (/persist/system) and
     │    │               persistence.plain (/persist/userplain)
     │    └── /nix      ── Nix store
     └── data (rest, LUKS2 "data", never opened at boot)
          ├── /userdata  ── persistence.data  → /persist/userdata
          └── /usercache ── persistence.cache → /persist/usercache
```

### Secrets at rest

`persistence.data` and `persistence.cache` (the home: `~/.ssh`, browser profiles, Flatpak data, the login keyring) and `/var/lib/sbctl` (Secure Boot and store-verify signing keys, bound from `/persist/userdata/sbctl`) live on the LUKS2 volume. Boot never opens it: autologin brings the session up behind yami's lock screen, and the password typed there opens the volume, mounts both subvolumes, binds `/var/lib/sbctl`, and unlocks the login keyring (`nixos/security/data-lock.nix`). Logout closes it again.

What stays readable from a removed SSD is the system: the store, `/var/lib/flatpak`, `/persist/system`, and `/persist/userplain` (`persistence.plain`: only what the session needs before the unlock — yami's look, the welcome mark). Keep secrets out of `persistence.plain` and `persistence.directories`; `mujo-inventory` reports what it finds.

The volume's passphrase is the login password. `passwd` changes both while the data is open; otherwise run `cryptsetup luksChangeKey /dev/btrfs_vg/data` as well.

---

## 2. Sensitive Data Classification

| Category | Storage Location | Examples | Protection |
|---|---|---|---|
| **User data** | LUKS2 `data` (`/persist/userdata`, `/persist/usercache`) | home directories, keyring, SSH keys, browser and Flatpak data, Secure Boot keys, suspend swapfile | Encrypted with the login password; closed until the lock screen opens it |
| **System state** | `/persist/system`, `/persist/userplain`, `/persist/passwd` (plain btrfs) | `/etc/nixos`, `/var/log`, machine-id, password hash, shell look | POSIX DAC only |
| **Ephemeral** | `tmpfs` (RAM) | `/`, `/tmp`, `/run`, application scratch | Destroyed on shutdown/reboot |

### Prohibited Leakage Paths
These must never hold persistent plaintext secrets:
- `/persist/system` and `/persist/userplain`
- `/var/log/` and `journald`
- Swap (zram and LUKS2 swapfile only) and crash dumps (disabled)
- Btrfs snapshots of the plain volume

---

## 3. Swap & Hibernation Protection

- Active swap while running is zram (`zramSwap.memoryPercent = 50`, `vm.swappiness = 150`, `vm.page-cluster = 0`); the 16 GB disk swap partition is unused.
- `/persist/usercache/swapfile` on the LUKS data volume is created on unlock (`nixos/security/data-lock.nix`) and activated only on suspend (`nixos/security/data-sleep.nix`): zram is swapped off, user programs are frozen and pushed to the swapfile, and dm-crypt wipes the volume's key (`luksSuspend`). On wake, the lock screen password resumes the volume and `mujo-data-wake` restores zram and swaps the file off.
- `security.mujo.storage.encryptedSwap` asserts at build time that every entry in `config.swapDevices` has `randomEncryption.enable` and `boot.resumeDevice` is unset, so reintroducing plain swap or hibernation fails the build.
- Hibernation is unsupported: `boot.resumeDevice` is unset and the data volume's key is wiped on suspend.
- Core dumps: `systemd.coredump.settings.Coredump.Storage = "none"` (plus hard `core` limit `0`), and `/var/lib/systemd/coredump` is not persisted.

---

## 4. Btrfs Snapshot Discipline

Snapshots keep whatever a subvolume held, after the live file is deleted. Snapshots of the plain volume must not be turned on until `mujo-inventory` is clean; snapshots inside the LUKS2 volume inherit its encryption.
