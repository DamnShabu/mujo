# Mujo Security Test Specification & Red-Team Assertions

This document defines the automated test suite, red-team violation tests, and physical extraction verification procedures for Mujo.

---

## 1. Automated Security Test Matrix

The test suite validates that system boundaries cannot be breached under adverse conditions:

| Test Identifier | Category | Action / Attack Attempt | Expected Result |
|---|---|---|---|
| `SEC-001` | **Kernel Hardening** | Unprivileged process attempts `ptrace` attach on peer process or system service. | **DENIED** (`EPERM` / `yama.ptrace_scope`) |
| `SEC-002` | **Kernel BPF** | Unprivileged process attempts to load eBPF probe or socket filter. | **DENIED** (`unprivileged_bpf_disabled = 1`) |
| `SEC-003` | **Storage Isolation** | Scan persistent storage (`/persist`, `/nix`) for known plaintext secret canary tokens. | **ZERO CANARIES FOUND** |
| `SEC-004` | *Retired* | Vault permissions; the file-backed vault was replaced by the LUKS2 data volume (`tests/vm/gui-data-lock.sh`). | — |
| `SEC-005` | *Retired* | MicroVM boundary; the quarantine domain was removed. | — |
| `SEC-006` | **Swap Leakage** | Memory containing secret tokens flushed to swap; swap inspected offline. | **NO PLAINTEXT FOUND** (`zram` or LUKS2 data swapfile) |
| `SEC-007` | **Crash Dumps** | Process containing sensitive key terminates abnormally via SIGSEGV. | **NO CORE DUMP WRITTEN TO DISK** |
| `SEC-008` | **Network Spoofing** | Inbound spoofed packet or ICMP redirect sent to host interface. | **DROPPED** (`rp_filter = 1`, `accept_redirects = 0`) |
| `SEC-009` | *Retired* | Update trust reset; the trust engine was removed. | — |
| `SEC-010` | *Retired* | Native sandbox containment; the sandbox was removed. | — |
| `SEC-011` | **Recovery Lockout** | Emergency boot target invoked without password. | **PASSWORD PROMPT ENFORCED** (`sulogin`) |

---

## 2. Physical Extraction Test Procedure (Offline Storage Analysis)

This test procedure verifies that removing the physical NVMe drive yields no sensitive user data.

```
                    PHYSICAL EXTRACTION VERIFICATION FLOW

  1. Boot Mujo & Authenticate
             │
  2. Write Canary Token ("SECRET_CANARY_HEX_987654321") to /tmp
             │
  3. Perform Normal Operations & Clean Shutdown
             │
  4. Physically Mount SSD on External Forensic Analysis System
             │
  5. Search Entire Storage Medium for Canary Token:
     • Partition Table & ESP
     • Btrfs /root (unused), /nix, /persist
     • Unused 16G Swap Partition (active swap is zram + LUKS2 swapfile while open)
     • Btrfs Snapshot Blocks & Free Space
             │
  6. Assert:
     ✓ 0 instances of Canary Token in persistent unencrypted blocks
     ✓ Root is empty / wiped
```

---

## 3. Suite Layout

`bash tests/run-all-tests.sh` runs the live-system suite below (every entry
except `tests/vm/*` and the offline self-checks). Each live-system file probes
the **running system**, never the flake, so the suite is red until the
configuration has been applied — a check that cannot fail is not a check.

| Path | ID | What it attacks |
|---|---|---|
| `tests/security/test-kernel-hardening.sh` | SEC-001/002 | ptrace scope, BPF, kernel surface sysctls, heap auto-init actually on, no `SYSTEMD_SULOGIN_FORCE` |
| `tests/security/test-vulnerability-scan.sh` | — | `vulnix` finds no unhandled CVE in the system closure |
| `tests/storage/test-swap-leakage.sh` | SEC-006/007 | active swap is `zram`, `/persist/usercache/swapfile` (`data-sleep.nix`), or `dm-crypt`; `resume=` unset; `Storage=none` and no core dumps on `/persist` |
| `tests/network/test-firewall-rules.sh` | SEC-008 | inbound iptables/ip6tables `nixos-fw` allowlist & default refuse, Mullvad killswitch/status, DNS leak check, anti-spoofing sysctls |
| `tests/physical/test-physical-extraction.sh` | SEC-003 | `/tmp` is `tmpfs`, opt-in deep sweep (`MUJO_DEEP_SCAN=1`) of persistent roots, and boot-time `/run/mujo-store-verify` result |
| `tests/recovery/test-recovery-bypass.sh` | SEC-011 | unauthenticated recovery, boot tampering, hibernation, Secure Boot enforcement |
| `tests/redteam/test-boundary-violations.sh` | — | kernel boundary attacks (`kexec_load_disabled`, unprivileged `dmesg`), every expected result DENIED |
| `tests/redteam/test-privilege.sh` | — | local privilege boundaries: uid 1000/1001 groups, setuid/setgid inventory, `sudo -n`, `polkit` rules, Mullvad socket |
| `tests/redteam/test-vm-escape.sh` | — | session VM containment (`virt.nix`): QEMU and `virgl_render_server` seccomp/namespaces/caps, `/dev` and `$HOME` limits, no TCP console, guest cannot reach host loopback |
| `tests/hardware/test-gpu.sh` | HW-001 | the GPU stack of `nixos/hosts/main/_gpu.nix`: driver, firmware, Resizable BAR, slot width, IOMMU policy, and no hangs or resets this boot |
| `tests/vm/run.sh` | — | the storage model itself: installs the host config onto real disko-formatted disks in a throwaway VM |
| `tests/vm/gui.sh` | — | boots the throwaway disko VM with off-screen virtio-gpu (VNC, QMP, serial) for the VM checks below |
| `tests/vm/gui-data-lock.sh` | — | end-to-end lock screen, guest isolation and reboot wipe, `data-sleep.nix` suspend key wipe and wake resume, `mujo-sentry` hot-plug input key wipe, and logout close |
| `tests/vm/passwd-sync.sh` | — | `passwd` re-keys the data volume and `/persist/passwd` only while open, keeping token slots |

### Offline self-checks

| Path | What it checks |
|---|---|
| `nixos/security/sentry/check.py` | `mujo-sentry` `Scorer` (`python3 nixos/security/sentry/check.py`): human typing/mouse stay below threshold; injectors, steady scripts, a new input device plugged in, 3 wrong passwords, and jigglers trip |
| `nixos/security/store-verify-check.sh` | `store-verify.nix` (`bash nixos/security/store-verify-check.sh`): signs `nixosConfigurations.main` toplevel and runs `mujo-store-verify` in a `bwrap` initrd layout against clean and tampered store/manifest/key copies |

### On the red-team suite

Its checks are attacks, so the polarity is inverted: a command that *succeeds*
is a failure. A boundary that cannot be tested reports SKIP; a boundary that
was crossed never does.
