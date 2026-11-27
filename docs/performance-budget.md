# Mujo Performance Budget & Engineering Standards

Security must not degrade the system to the point of user frustration or workflow friction. This document specifies the hard performance limits, optimization strategies, and benchmarking criteria for Mujo.

---

## 1. Mujo Performance Budget Matrix

All security subsystems must operate within the following performance envelope compared to a non-hardened baseline:

```
                  MUJO PERFORMANCE BUDGET ENVELOPE

Workload Domain          Allowed Overhead       Acceptance Threshold
──────────────────────────────────────────────────────────────────
Normal Desktop UI            < 5%              PASS (Imperceptible)
Native Applications          < 5%              PASS (Instant response)
Gaming Workloads             < 5%              PASS (Native FPS target)
GPU Workloads                < 5%              PASS (Hardware accelerated)
Storage / NVMe I/O           < 10%             PASS (High throughput)
Build / Nix Compiles         < 15%             PASS (Bounded build cost)
──────────────────────────────────────────────────────────────────
HARD LIMIT: Workload regression > 15% across any domain = FAIL
```

---

## 2. Architectural Optimizations

To achieve strong security without exceeding the budget, Mujo employs specific architectural optimizations:

### 2.1 Host & Kernel Efficiency
- **No Heavy Continuous Scanners**: Avoid signature-based real-time file scanners; enforce security through capability boundaries and isolated namespaces instead.
- **Selective Sysctl Hardening**: Mitigations are targeted to high-risk attack surfaces (BPF, ptrace, unused protocol/fs module autoloading) without penalizing regular syscall paths; `slab_debug=FZ` is off (`nixos/security/mineral.nix`) and `page_poison=1` is omitted (`nixos/security/kernel.nix`).
- **ZRAM + High Efficiency Cache**: Directory/inode caches kept over page cache with `vm.vfs_cache_pressure = 50` (62 GiB RAM), zram swap (`50%` RAM; `vm.swappiness = 150`, `vm.page-cluster = 0`), and boot-time page-cache warming (`warm-page-cache.service` in `nixos/desktop/desktop.nix`).
- **GPU, Storage & Boot Budgets**: `amdgpu` TTM pool capped at 1 GiB (`ttm.page_pool_size=262144` in `nixos/hosts/main/_gpu.nix`), IOMMU off by default (`security.mujo.devices.dmaProtection = false`; `iommuPassthrough` available in `nixos/security/devices.nix`), scheduled `nix.optimise` instead of `auto-optimise-store`, `systemd.network.wait-online.enable = false`, and `/nix` and `/persist` mounted with `noatime,compress=zstd:1`.

---

## 3. Benchmarking & Regression Verification

Before introducing new security policies or kernel mitigations, automated benchmarks must be recorded:
1. **Boot Time**: Measured via `systemd-analyze` and `systemd-analyze blame` (target: < 6s to desktop).
2. **App Launch Latency**: Measured for cold/warm launches of Brave Origin, the terminal (foot), and the shell (yami).
3. **Graphics & Compute**: Measured via `glxgears` / `vkmark` / compute benchmarks.
4. **I/O Throughput**: Measured via `fio` random read/write tests on `/persist` and `/run`.
