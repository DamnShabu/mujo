# mujō Documentation

Index and reading guide for the mujō NixOS flake repository.

mujō is a personal NixOS desktop (Niri + the [yami](https://github.com/Trendorin/yami) shell) built for impermanence and local physical security. The root filesystem is a `tmpfs` wiped on every boot, with only declared state surviving under `/persist`. User data lives on a separate LUKS2 volume (`btrfs_vg/data`) that stays closed at boot and is unlocked by your password at the lock screen, while lanzaboote signs the boot chain.

## System Overview

```mermaid
flowchart TD
    HW["UEFI / Hardware"] --> LB["lanzaboote (signed EFI stub + initrd)"]
    LB --> SV["mujo-store-verify (optional store hash check)"]
    SV --> ROOT["tmpfs / + /persist/system + /persist/userplain"]
    ROOT --> AUTO["Autologin to niri (keybinds disabled) + yami lock screen"]
    AUTO -->|"User password"| UNLOCK["mujo-data-unlock (/run/mujo-unlock.sock)"]
    AUTO -->|"guest"| GUEST["guest session (uid 1001, home wiped on logout)"]
    UNLOCK --> DATA["LUKS2 open btrfs_vg/data (/persist/userdata, /persist/usercache)"]
    DATA --> SESS["Unlocked session (home bind mounts, keyring, full niri)"]
```

## Documentation Map

| Document | Summary |
| :--- | :--- |
| [repo-guide.md](repo-guide.md) | Flake structure, `importTree` module discovery, hosts, theming, `hjem`, wrappers, and persistence options. |
| [development.md](development.md) | Rebuilding, the three correctness layers, offline self-checks, VM tests, installer, caching, issues, and agents. |
| [threat-model.md](threat-model.md) | Adversary classes (casual physical, remote, local untrusted), security invariants, and accepted gaps. |
| [security-architecture.md](security-architecture.md) | How the security modules (`nixos/security/*`) enforce kernel, boot, network, user, and device controls. |
| [storage-model.md](storage-model.md) | Partitioning, LUKS2 data volume, `tmpfs` root, impermanence stores, suspend key-wipe, and sensitive-data inventory. |
| [physical-security.md](physical-security.md) | Secure Boot (`lanzaboote`), firmware hardening (§2a), root encryption notes (§2b), and store tamper verification (§2c). |
| [privacy-model.md](privacy-model.md) | Minimizing unique entropy, network privacy (`mullvad`), browser/telemetry defaults, and metadata hygiene. |
| [security-tests.md](security-tests.md) | Layout and scope of the live-system acceptance suite (`tests/run-all-tests.sh`) and red-team matrix. |
| [performance-budget.md](performance-budget.md) | Boot, I/O, and runtime performance targets and trade-offs (e.g. IOMMU/DMA settings, GPU memory pool). |
| [CONTEXT.md](../CONTEXT.md) | Glossary of repository-specific terms (`data volume`, `plain persistence`, `hostCommon`, `yami`, etc.). |

## Suggested Reading Order

1. **New to the repository:** start with [repo-guide.md](repo-guide.md) to see how modules are discovered and wired, then [development.md](development.md) for how to build, check, and test changes.
2. **Understanding the security model:** read [threat-model.md](threat-model.md) first, followed by [storage-model.md](storage-model.md), [physical-security.md](physical-security.md), and [security-architecture.md](security-architecture.md).
3. **Auditing or adding controls:** review [privacy-model.md](privacy-model.md), [performance-budget.md](performance-budget.md), and [security-tests.md](security-tests.md).
