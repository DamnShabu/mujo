# Mujo Storage & Persistence Model

This document specifies the storage layout, persistence classification, swap leakage prevention, and snapshot discipline in Mujo.

---

## 1. Storage Architecture & Partition Layout

Mujo runs on a partitioned layout managed by Disko. Only swap is encrypted; `/persist` and `/nix` are plain btrfs:

```
GPT Disk Partition Table
├── ESP (/boot)        ── 2 GB FAT32 (EFI System Partition, signed kernels)
├── Swap Partition     ── 16 GB (Ephemeral / Encrypted Swap)
└── LVM Physical Vol   ── btrfs_vg
     └── Btrfs Subvolumes:
          ├── /root    ── (Unmounted / wiped; root is tmpfs)
          ├── /persist ── Persistent host data (zstd:1, noatime)
          │    └── secure/   ── 0700 root (polkit PIN hash)
          └── /nix     ── Nix Store (zstd:1, noatime)
```

### Secrets at rest

There is no encrypted container. An earlier LUKS2 vault (`/persist/secure/mujo-vault.luks`) and the credential broker that read from it were removed as unused; a container file left behind on an existing install is no longer managed and can be deleted with `sudo rm` once it is known to be empty.

Anything written under a persisted path is therefore plaintext on disk to someone holding the SSD. Secrets belong in the login keyring (gnome-keyring, encrypted with the login password), and `mujo-inventory` reports the ones it finds on `/persist`.

---

## 2. Sensitive Data Classification & Inventory

Every path across the system falls into one of three classifications:

| Category | Storage Location | Examples | Protection Strategy |
|---|---|---|---|
| **Persistent + Secret** | login keyring (`~/.local/share/keyrings`, under `/persist`) | API tokens, app passwords | Encrypted by gnome-keyring with the login password |
| **Persistent + Non-Sensitive** | `/persist/` (Btrfs subvolume) | `/etc/nixos/`, system preferences, network connection names, package configurations | Standard POSIX DAC + user permissions |
| **Ephemeral** | `tmpfs` (RAM) | `/`, `/tmp`, `/run`, coredumps, application scratch caches | Destroyed on shutdown/reboot |

### Prohibited Leakage Paths
The following locations must never store persistent plaintext secrets:
- `/persist/` outside the login keyring
- `/var/log/` and `journald`
- Unencrypted swap partitions
- Crash dump / core dump files
- Btrfs metadata and snapshot logs

---

## 3. Swap & Hibernation Protection

1. **Ephemeral / Encrypted Swap**:
   - Swap space is configured to prevent sensitive memory pages from surviving a reboot.
   - Swap partitions are encrypted with a fresh random key at every boot (`dm-crypt` random key, set via `randomEncryption` on the disko swap entry). This is enforced, not merely recommended: `security.mujo.storage.encryptedSwap` asserts at build time that every entry in `config.swapDevices` is encrypted and that `boot.resumeDevice` is unset, so a future edit that reintroduces plain swap fails the build.
   - Hibernation is therefore unsupported. A suspend-to-disk image cannot be read back under a key that no longer exists.
   - Core dumps are the other route from RAM to disk. `systemd.coredump.settings.Coredump.Storage = "none"` stops new ones, and `/var/lib/systemd/coredump` was removed from the impermanence persistence list — while it was on that list, 94 compressed RAM images (browser, Steam, Discord, IDE) had accumulated on unencrypted storage.
   - Primary memory compression uses in-RAM `zram` (`vm.page-cluster = 0`).

2. **Hibernation Invariant**:
   - Unencrypted hibernation is strictly disabled.
   - Resume devices without full container encryption are rejected to prevent cold-boot disk extraction of decrypted memory dumps.

---

## 4. Btrfs Snapshot Discipline

Snapshots of `/persist` (snapper, btrbk) capture whatever plaintext the subvolume holds, and keep it after the live file is deleted. Before turning snapshots on, run `mujo-inventory` and move what it finds into the keyring; a secret deleted later survives in every snapshot taken while it existed.
