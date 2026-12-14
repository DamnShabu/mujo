# nixos/security

Modular security subsystems for mujō: kernel/network/user hardening, encrypted user data lock/sleep, `mujo-sentry`, audit profiles, and store tamper verification.

## Contents

| File | What it does |
| :--- | :--- |
| `audit.nix` | Enables `auditd` PAM/sudoers rules and installs `vulnix-whitelist.toml` and `lynis-mujo.prf`. |
| `baseline.nix` | Defines `security.mujo.*` enable toggles for each security subsystem. |
| `boot.nix` | Provides `mujo-secureboot` CLI for UEFI Secure Boot (`sbctl`) and TPM 2.0 inspection. |
| `data-lock.nix` | Manages LUKS2 `btrfs_vg/data` unlock at `yami` lock screen and `guest` ephemeral account. |
| `data-sleep.nix` | Freezes user cgroups, swaps to `/persist/usercache/swapfile`, and `luksSuspend`s data on sleep. |
| `devices.nix` | Defines `security.mujo.devices.{dmaProtection,iommuPassthrough}` kernel parameter controls. |
| `kernel.nix` | Sets kernel hardening sysctls, parameters, and `deniedModules` modprobe blocks. |
| `lynis-mujo.prf` | Custom Lynis audit profile skipping FHS/NixOS-inapplicable checks. |
| `mineral.nix` | Integrates `nix-mineral` (`compatibility` preset) tuned for impermanence and desktop use. |
| `network.nix` | Sets firewall defaults (`allowPing = false`) and IPv4/IPv6 stack sysctls. |
| `opsec.nix` | RAM-only journal and `/var/log`; installs Tor Browser, `age`, `minisign` and `mujo-photo-anon` (see `docs/opsec.md`). |
| `privacy.nix` | Suppresses DHCP hostnames, enables IPv6 privacy addresses, and defines `privacy.dnsOverTls`. |
| [sentry/](sentry/README.md) | `mujo-sentry` input-anomaly daemon for locked sessions with the data key in RAM. |
| `storage.nix` | Disables coredumps, sets `storage.encryptedSwap`, and provides `mujo-inventory` leak auditor. |
| `store-verify-check.sh` | Offline `bwrap` self-check testing `mujo-store-sign` and `mujo-store-verify`. |
| `store-verify.nix` | Signs Nix store closures on `/boot` install and verifies them in initrd. |
| `store-verify.pub` | Ed25519 public key embedded in initrd for `store-verify.nix`. |
| `users.nix` | Hardens `sudo` (`execWheelOnly`, `timestamp_timeout=5`), removes unused setuid wrappers, sets `umask 027`. |
| `vulnix-whitelist.toml` | Curated false-positive and triage whitelist for `vulnix --system`. |

## See also

- [Security architecture](../../docs/security-architecture.md)
- [Threat model](../../docs/threat-model.md)
- [Physical & boot security](../../docs/physical-security.md)
