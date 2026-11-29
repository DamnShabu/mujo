# Security Test Suite

This document describes mujō's live-system security tests, throwaway VM tests, offline self-checks, and how to run and interpret them.

```mermaid
flowchart LR
  Offline["Offline self-checks (no running host)"] --> Live["Live suite: tests/run-all-tests.sh (running host)"]
  Live --> VM["VM suite: tests/vm/ (fresh disko install in QEMU)"]
```

## 1. Security Test Matrix

Every live-system test probes the **running system**, never the flake configuration (`tests/lib.sh`). If you edit a module and have not rebuilt yet, the corresponding check fails until you apply the change.

| ID | Category | What Is Tested | Expected Result |
|---|---|---|---|
| `SEC-001` | **Kernel Hardening** | Unprivileged `ptrace` attach, `kptr_restrict`, `dmesg_restrict` | Denied (`yama.ptrace_scope`, sysctls) |
| `SEC-002` | **Kernel BPF** | Unprivileged eBPF load and JIT hardening | Denied (`unprivileged_bpf_disabled = 1`) |
| `SEC-006` | **Swap Leakage** | Active swap devices and `boot.resumeDevice` | Only `zram`, `dm-crypt`, or `data-sleep.nix` swapfile; no hibernation |
| `SEC-007` | **Crash Dumps** | `systemd-coredump` configuration and `/persist` scan | `Storage=none`; no core files on disk |
| `SEC-008` | **Network & Firewall** | `nixos-fw` rules, Mullvad killswitch, DNS leaks, anti-spoofing sysctls | Spoofed packets dropped; allowlist enforced |
| `SEC-009` | **Physical Extraction** | `/tmp` on `tmpfs`, `/run/mujo-store-verify`, deep persist scan | No canary or tampered store paths |
| `SEC-011` | **Recovery Lockout** | `sulogin`, no `SYSTEMD_SULOGIN_FORCE`, Secure Boot enforcement | Password prompt enforced; unsigned boot rejected |
| `HW-001` | **GPU Stack** | Driver, firmware, Resizable BAR, IOMMU policy, boot hangs/resets | Active `amdgpu` with zero hangs/resets |
| — | **Red-Team Boundaries** | Kernel boundary attacks, uid 1000/1001 privileges, VM escape | Every attack denied |

## 2. Running the Tests and Reading Results

Run the full live-system suite against the currently booted host:

```bash
bash tests/run-all-tests.sh
```

To run an individual script, invoke it directly (for example, `bash tests/hardware/test-gpu.sh`). `tests/physical/test-physical-extraction.sh` skips the full sweep of `/persist` unless you opt in with `MUJO_DEEP_SCAN=1`.

Results come from `tests/lib.sh`:

- **PASS**: The invariant was directly observed on the running system.
- **FAIL**: The boundary failed, a sysctl or mount did not match, or a red-team attack succeeded. Rebuild and re-run if you just changed the config.
- **SKIP**: A prerequisite for the check could not be observed (for example, an unreadable `/proc/sys` key when run unprivileged, or no running session VM for `test-vm-escape.sh`).

### Red-Team Polarity

In `tests/redteam/` and `tests/vm/gui-attack.sh`, checks execute attacks from an unprivileged or external position, so the polarity is inverted: a command that **succeeds** is a `FAIL`, a blocked attack is a `PASS`, and an untestable boundary reports `SKIP`.

## 3. Suite Layout

`bash tests/run-all-tests.sh` runs every live-system script below (all directories under `tests/` except `tests/vm/`).

| Path | ID | What It Checks |
|---|---|---|
| `tests/security/test-kernel-hardening.sh` | SEC-001/002 | `ptrace` scope, BPF restrictions, kernel sysctls, heap auto-init, no `SYSTEMD_SULOGIN_FORCE` |
| `tests/security/test-vulnerability-scan.sh` | — | `vulnix` finds no unhandled CVEs in the system closure |
| `tests/storage/test-swap-leakage.sh` | SEC-006/007 | Active swap is `zram`, `/persist/usercache/swapfile`, or `dm-crypt`; `resume=` unset; `Storage=none`; no core dumps on `/persist` |
| `tests/network/test-firewall-rules.sh` | SEC-008 | `nixos-fw` allowlist, Mullvad killswitch/status, DNS leak check, anti-spoofing sysctls |
| `tests/physical/test-physical-extraction.sh` | SEC-009 | `/tmp` is `tmpfs`, `/run/mujo-store-verify` status, opt-in deep sweep (`MUJO_DEEP_SCAN=1`) |
| `tests/recovery/test-recovery-bypass.sh` | SEC-011 | Authenticated recovery (`sulogin`), boot tampering, hibernation disabled, Secure Boot enforcement |
| `tests/redteam/test-boundary-violations.sh` | — | Kernel boundary attacks (`kexec_load_disabled`, unprivileged `dmesg`) |
| `tests/redteam/test-privilege.sh` | — | Local privilege boundaries: uid 1000/1001 groups, setuid/setgid inventory, `sudo -n`, `polkit`, Mullvad socket |
| `tests/redteam/test-vm-escape.sh` | — | Session VM containment (`nixos/apps/virt.nix`): QEMU/virgl seccomp, namespaces, caps, `/dev` and `$HOME` limits, no TCP console or host loopback access |
| `tests/hardware/test-gpu.sh` | HW-001 | GPU stack (`nixos/hosts/main/_gpu.nix`): driver, firmware, Resizable BAR, slot width, IOMMU policy, no hangs or resets |

### Throwaway VM Suite (`tests/vm/`)

These scripts build and boot `nixosConfigurations.main` on real disko-formatted temporary qcow2 disks in QEMU:

| Path | What It Tests |
|---|---|
| `tests/vm/run.sh` | Boots a freshly formatted host install with serial root autologin |
| `tests/vm/gui.sh` | Boots the disko VM with off-screen `virtio-gpu` (`qmp`, `serial`, and `vnc` sockets in `DIR`) |
| `tests/vm/gui-data-lock.sh` | End-to-end lock screen unlock, guest isolation and reboot wipe, `data-sleep.nix` suspend/wake, `mujo-sentry` hotplug wipe, and logout close |
| `tests/vm/gui-attack.sh` | Red-team attacks over VNC, QMP USB hotplug, and the guest account against a locked VM |
| `tests/vm/passwd-sync.sh` | `passwd` re-keying `/persist/passwd` and LUKS2 `data` only while open, preserving token slots |
| `tests/vm/redteam.sh` | Boots `gui.sh` with a random unknown password and no serial autologin |
| `tests/vm/install.sh` | End-to-end `mujo-install` TUI installer test in QEMU (UEFI by default, `BIOS=1` for legacy BIOS) |

### Offline Self-Checks

These run without a booted target host:

| Path | Command | What It Checks |
|---|---|---|
| `nixos/security/sentry/check.py` | `python3 nixos/security/sentry/check.py` | `mujo-sentry` scorer: normal typing/mouse pass; injectors, jigglers, wrong passwords, and new input devices trip |
| `nixos/security/store-verify-check.sh` | `bash nixos/security/store-verify-check.sh` | Signs `nixosConfigurations.main` and runs `mujo-store-verify` in a `bwrap` initrd against clean and tampered copies |
