# mujō documentation

mujō is a personal NixOS desktop built around Niri and the [yami](https://github.com/Trendorin/yami) shell, designed for impermanence and local physical security. The root filesystem wipes itself on every reboot, keeping only declared state. Your personal data stays locked on a separate LUKS2 volume until you enter your password at the lock screen, while UEFI Secure Boot verifies the boot chain.

## At a glance

- **Impermanence:** Root is a volatile tmpfs wiped on every reboot; only declared directories persist.
- **Deferred unlock:** Boot starts into a locked Niri session; your password opens the LUKS2 data volume from the yami lock screen.
- **Guest mode:** Unprivileged throwaway sessions start from the lock screen without touching your data and wipe their home directory on logout.
- **Verified boot:** lanzaboote signs the kernel, initrd, and EFI stub with keys stored inside the encrypted data volume.

## Start here

- **New user installing mujō:** Follow the [quick start](../README.md) to boot the live installer and set up a machine.
- **Changing the configuration:** Read the [repository guide](repo-guide.md) to see how modules are wired, then the [development guide](development.md) to build and test changes.
- **Reviewing the security model:** Start with the [threat model](threat-model.md), then read the [storage model](storage-model.md) and [physical security](physical-security.md) guides.

## System overview

```mermaid
flowchart TD
    HW["UEFI firmware"] --> LB["Signed boot and store check"]
    LB --> ROOT["Volatile root and system persistence"]
    ROOT --> AUTO["Locked Niri and yami lock screen"]
    AUTO -->|"User password"| UNLOCK["Unlock LUKS2 data volume"]
    AUTO -->|"Guest login"| GUEST["Throwaway guest session"]
    UNLOCK --> DATA["Mount user data and cache"]
    DATA --> SESS["Full unlocked session"]
```

## Reference

| Document | Covers |
| :--- | :--- |
| [Repository guide](repo-guide.md) | Flake structure, module discovery, hosts, theming, hjem, wrappers, and persistence scopes. |
| [Development guide](development.md) | Rebuilding, three correctness layers, offline self-checks, VM tests, installer, cache, issues, and agents. |
| [Threat model](threat-model.md) | Adversary classes, security invariants, and accepted gaps. |
| [Security architecture](security-architecture.md) | How the security modules enforce kernel, boot, network, user, and device controls. |
| [Storage model](storage-model.md) | Partitioning, LUKS2 data volume, tmpfs root, impermanence stores, suspend key-wipe, and sensitive data. |
| [Physical security](physical-security.md) | Secure Boot with lanzaboote, firmware hardening (§2a), root encryption notes (§2b), and store verification (§2c). |
| [Privacy model](privacy-model.md) | Minimizing unique entropy, Mullvad VPN, browser and telemetry defaults, and metadata hygiene. |
| [OPSEC checklist](opsec.md) | Each tactic from the OPSEC iceberg, and whether mujō covers it, adds it, or leaves it to you. |
| [Security tests](security-tests.md) | Live-system acceptance suite and red-team matrix. |
| [Performance budget](performance-budget.md) | Boot, I/O, and runtime performance targets and trade-offs. |
| [Glossary](../CONTEXT.md) | Alphabetical definitions of repository-specific terms. |
