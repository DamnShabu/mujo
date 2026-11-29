# Performance Budget & Tunings

This document records the performance-oriented choices in mujō and notes which limits are enforced or tested in code versus what is not automatically benchmarked.

## 1. Design Approach

Mujō avoids continuous background file scanners and heavy kernel allocator debugging paths that penalize every allocation or I/O path, preferring namespace isolation (`flatpak.nix`, `virt.nix`) and targeted sysctl hardening (`kernel.nix`).

## 2. Configured Tunings & Assertions

Only parameters and assertions present in the repository are listed below:

| Area | Setting / Assertion | Where | Why |
|---|---|---|---|
| **Kernel heap** | `settings.kernel.slab-debug = false` | `nixos/security/mineral.nix` | Disables `slab_debug=FZ` (~1 GB unreclaimable slab at idle and slow-path checks on every allocation) while keeping `slab_nomerge` and `init_on_free=1`. |
| **Page init** | `page_poison=1` omitted | `nixos/security/kernel.nix` | `page_poison=1` disables `init_on_alloc`/`init_on_free` and adds an extra scan of every allocated page (including `amdgpu` TTM/GTT pages). |
| **IOMMU** | `dmaProtection = false`, `iommuPassthrough = false` | `nixos/security/devices.nix` | Keeps `intel_iommu=off` by default for boot/GPU stability; `iommu=pt` is available if `dmaProtection` is enabled and I/O measurements require it. |
| **Memory & zram** | `zramSwap.memoryPercent = 50`, `vm.swappiness = 150`, `vm.page-cluster = 0`, `vm.vfs_cache_pressure = 50`, `vm.dirty_background_ratio = 5`, `vm.dirty_ratio = 10`, `vm.watermark_boost_factor = 0` | `nixos/core/system-preferences.nix`, `nixos/hosts/main/_boot.nix` | Prefers compressing anonymous pages into `zram` over dropping directory/inode and page caches. |
| **Boot cache** | `warm-page-cache.service` | `nixos/desktop/desktop.nix` | Pre-warms desktop binaries and libraries into page cache at boot. |
| **GPU** | `ttm.page_pool_size=262144` (1 GiB); asserts Linux ≥ 6.12 and Mesa ≥ 25.0 | `nixos/hosts/main/_gpu.nix` | Caps `amdgpu`'s freed-page TTM pool at 1 GiB (down from half of RAM) and catches kernel/Mesa pins that drop RDNA4 support at build time. |
| **Storage & Nix** | `noatime,compress=zstd:1` on `/nix` and `/persist`; `/` `tmpfs` `size=25%`; `auto-optimise-store = false` + `nix.optimise.automatic = true` | `nixos/hosts/main/disko.nix`, `nixos/core/system-preferences.nix`, `nixos/core/nix.nix` | Avoids access-time writes and per-build hardlink hashing while keeping store deduplication on a timer. |
| **Boot wait** | `systemd.network.wait-online.enable = false`, `boot.loader.timeout = 0`, `jitterentropy` `ExecStartPre` cleared | `nixos/hosts/main/_hardware-and-services.nix`, `nixos/hosts/main/_boot.nix`, `nixos/security/mineral.nix` | Removes `network-online` boot stalls (~5.3 s), bootloader menu delay, and `jitterentropy --status` delay (~1 s). |

## 3. What Is Measured (and What Is Not)

- **Measured / asserted in the repo:**
  - `nix flake check` enforces the Linux ≥ 6.12 and Mesa ≥ 25.0 assertions in `nixos/hosts/main/_gpu.nix`.
  - `tests/hardware/test-gpu.sh` checks the running host's `amdgpu` driver, firmware, ReBAR, and GPU hangs/resets.
- **Not automatically measured:** There are no automated overhead percentage limits, boot-time assertions, or `glxgears`/`vkmark`/`fio` benchmark harnesses in `tests/`. When checking changes manually, use `systemd-analyze` / `systemd-analyze blame` for boot time and `nix flake check` wall-clock time for evaluation and build cost.
