# tests/

Security acceptance suite, hardware checks, and throwaway QEMU VM harnesses. Acceptance tests verify the **running** system (not static config) and fail if a guarantee is not active.

## Contents

| File | What it does |
| :--- | :--- |
| `lib.sh` | Shared `pass` / `fail` / `skip` helpers and `check_sysctl` for the acceptance suite. |
| `run-all-tests.sh` | Runs every acceptance category against the live host and exits non-zero on any failure. |
| `hardware/` | GPU driver, firmware, ReBAR, and boot-hang checks (`test-gpu.sh`). |
| `network/` | Network stack hardening sysctls and anti-spoofing checks (`test-firewall-rules.sh`). |
| `physical/` | Offline-extraction canary test ensuring secrets do not hit plain persistent storage (`test-physical-extraction.sh`). |
| `recovery/` | Boot-tampering and unauthenticated recovery-shell bypass checks (`test-recovery-bypass.sh`). |
| `redteam/` | Adversarial boundary, privilege-escalation, and VM-containment probes (`test-boundary-violations.sh`, `test-privilege.sh`, `test-vm-escape.sh`). |
| `security/` | Kernel hardening sysctls (`test-kernel-hardening.sh`) and Vulnix vulnerability scan (`test-vulnerability-scan.sh`). |
| `storage/` | Swap plaintext-leakage and crash-dump suppression checks (`test-swap-leakage.sh`). |
| [vm/](vm/README.md) | Throwaway QEMU/disko VM harnesses for install, data-lock, `passwd` sync, and GUI red-team testing. |

## Running

```bash
bash tests/run-all-tests.sh
```

## See also

- [Security tests](../docs/security-tests.md)
- [Development guide](../docs/development.md)
