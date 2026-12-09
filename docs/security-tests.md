# Security test suite

mujō verifies its security boundaries at three levels: fast offline self-checks, a live suite that probes the running host, and throwaway QEMU VMs that test full-disk installs and lock-screen attacks. This guide explains what each suite covers, how to run them, and how to read the results.

## At a glance

- Offline self-checks validate `mujo-sentry` scoring and `mujo-store-verify` without a booted host.
- The live suite (`tests/run-all-tests.sh`) probes the **running system**, not the flake source.
- Throwaway VM tests boot `nixosConfigurations.main` on fresh disko-formatted qcow2 disks in QEMU.
- Red-team tests invert polarity: a blocked attack is a `PASS`, and a succeeding attack is a `FAIL`.

```mermaid
flowchart LR
  Offline["Offline self-checks"] --> Live["Live host suite"]
  Live --> VM["Throwaway QEMU VM suite"]
```

## 1. Security test matrix

> [!NOTE]
> Live-system tests probe the running host, never the flake configuration. If you edit a module and have not rebuilt yet, the corresponding check fails until you apply the change.

| ID | Category | What is tested | Expected result |
| :--- | :--- | :--- | :--- |
| `SEC-001` | Kernel hardening | Unprivileged `ptrace` attach, `kptr_restrict`, `dmesg_restrict` | Denied (`yama.ptrace_scope`, sysctls) |
| `SEC-002` | Kernel BPF | Unprivileged eBPF load and JIT hardening | Denied (`unprivileged_bpf_disabled = 1`) |
| `SEC-006` | Swap leakage | Active swap devices and `boot.resumeDevice` | Only `zram`, `dm-crypt`, or `data-sleep.nix` swapfile; no hibernation |
| `SEC-007` | Crash dumps | `systemd-coredump` config and `/persist` scan | `Storage=none`; no core files on disk |
| `SEC-008` | Network & firewall | `nixos-fw` rules, Mullvad killswitch, DNS leaks, anti-spoofing sysctls | Spoofed packets dropped; allowlist enforced |
| `SEC-009` | Physical extraction | `/tmp` on `tmpfs`, `/run/mujo-store-verify`, deep persist scan | No canary or tampered store paths |
| `SEC-011` | Recovery lockout | `sulogin`, no `SYSTEMD_SULOGIN_FORCE`, Secure Boot enforcement | Password prompt enforced; unsigned boot rejected |
| `HW-001` | GPU stack | Driver, firmware, Resizable BAR, IOMMU policy, boot hangs/resets | Active `amdgpu` with zero hangs/resets |
| — | Red-team boundaries | Kernel boundary attacks, uid 1000/1001 privileges, VM escape | Every attack denied |

## Running the tests and reading results

1. Run the full live-system suite against the booted host:
   ```bash
   bash tests/run-all-tests.sh
   ```
   Every script under `tests/` (except `tests/vm/`) runs and reports `PASS`, `FAIL`, or `SKIP`.
2. To run a single check, invoke its script directly:
   ```bash
   bash tests/hardware/test-gpu.sh
   ```
3. To include the full `/persist` sweep in the physical extraction test, set `MUJO_DEEP_SCAN=1`:
   ```bash
   MUJO_DEEP_SCAN=1 bash tests/physical/test-physical-extraction.sh
   ```

How to interpret each status:

- **PASS**: The invariant was directly observed on the running system.
- **FAIL**: The boundary failed, a sysctl or mount did not match, or a red-team attack succeeded. Rebuild and re-run if you just changed config.
- **SKIP**: A prerequisite could not be observed (for example, an unreadable `/proc/sys` key when run unprivileged, or no running session VM for `test-vm-escape.sh`).

### Red-team polarity

In `tests/redteam/` and `tests/vm/gui-attack.sh`, checks run attacks from an unprivileged or external position, so polarity is inverted: a command that succeeds is a `FAIL`, a blocked attack is a `PASS`, and an untestable boundary reports `SKIP`.

## 3. Suite layout

### Live-system suite

| Path | ID | What it checks |
| :--- | :--- | :--- |
| `tests/security/test-kernel-hardening.sh` | SEC-001/002 | `ptrace` scope, BPF restrictions, kernel sysctls, heap auto-init, no `SYSTEMD_SULOGIN_FORCE` |
| `tests/security/test-vulnerability-scan.sh` | — | `vulnix` finds no unhandled CVEs in the system closure |
| `tests/storage/test-swap-leakage.sh` | SEC-006/007 | Active swap (`zram`, `/persist/usercache/swapfile`, or `dm-crypt`), `resume=` unset, `Storage=none`, no core dumps on `/persist` |
| `tests/network/test-firewall-rules.sh` | SEC-008 | `nixos-fw` allowlist, Mullvad killswitch/status, DNS leak check, anti-spoofing sysctls |
| `tests/physical/test-physical-extraction.sh` | SEC-009 | `/tmp` is `tmpfs`, `/run/mujo-store-verify` status, opt-in deep sweep (`MUJO_DEEP_SCAN=1`) |
| `tests/recovery/test-recovery-bypass.sh` | SEC-011 | Authenticated recovery (`sulogin`), boot tampering, hibernation disabled, Secure Boot enforcement |
| `tests/redteam/test-boundary-violations.sh` | — | Kernel boundary attacks (`kexec_load_disabled`, unprivileged `dmesg`) |
| `tests/redteam/test-privilege.sh` | — | Local privilege boundaries: uid 1000/1001 groups, setuid/setgid inventory, `sudo -n`, `polkit`, Mullvad socket |
| `tests/redteam/test-vm-escape.sh` | — | Session VM containment: QEMU/virgl seccomp, namespaces, caps, `/dev` and `$HOME` limits, no TCP console or host loopback access |
| `tests/hardware/test-gpu.sh` | HW-001 | GPU stack: driver, firmware, Resizable BAR, slot width, IOMMU policy, no hangs or resets |

### Throwaway VM suite

| Path | What it tests |
| :--- | :--- |
| `tests/vm/run.sh` | Boots a freshly formatted host install with serial root autologin |
| `tests/vm/gui.sh` | Boots the disko VM with off-screen `virtio-gpu` (`qmp`, `serial`, and `vnc` sockets in `DIR`) |
| `tests/vm/gui-data-lock.sh` | Lock-screen unlock, guest isolation and reboot wipe, suspend/wake, `mujo-sentry` hotplug wipe, and logout close |
| `tests/vm/gui-attack.sh` | Red-team attacks over VNC, QMP USB hotplug, and the guest account against a locked VM |
| `tests/vm/passwd-sync.sh` | `passwd` re-keying `/persist/passwd` and LUKS2 `data` only while open, preserving token slots |
| `tests/vm/redteam.sh` | Boots `gui.sh` with a random unknown password and no serial autologin |
| `tests/vm/install.sh` | End-to-end `mujo-install` TUI installer test in QEMU (UEFI by default, `BIOS=1` for legacy BIOS) |

### Offline self-checks

| Path | Command | What it checks |
| :--- | :--- | :--- |
| `nixos/security/sentry/check.py` | `python3 nixos/security/sentry/check.py` | `mujo-sentry` scorer: normal typing/mouse pass; injectors, jigglers, wrong passwords, and new input devices trip |
| `nixos/security/store-verify/store-verify-check.sh` | `bash nixos/security/store-verify/store-verify-check.sh` | Signs `nixosConfigurations.main` and runs `mujo-store-verify` in a `bwrap` initrd against clean and tampered copies |

## Reference

- Shared test assertion and reporting helpers live in `tests/lib.sh`.
- Session VM containment rules tested by `test-vm-escape.sh` are defined in `nixos/apps/virt.nix`; GPU configuration is in `nixos/hosts/main/_gpu.nix`.
- Related guides: [storage model](storage-model.md) and [physical security](physical-security.md).
