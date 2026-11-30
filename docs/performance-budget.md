# Performance budget and tunings

This document records the performance-oriented choices in mujō and clarifies which limits are enforced in code versus what is left to manual measurement.

## At a glance

- **No heavy runtime overhead:** Continuous background file scanners and debug kernel allocators (`slab_debug`, `page_poison`) are disabled so allocations and I/O stay fast.
- **Compressed RAM swap:** Half of RAM is allocated to zram with high swappiness, keeping directory and page caches warm instead of evicting them prematurely.
- **RDNA4 GPU guardrails:** The `amdgpu` freed-page TTM pool is capped at 1 GiB, and build-time assertions block kernel or Mesa pins older than Linux 6.12 and Mesa 25.0.
- **Fast boot:** Bootloader menu delay, `network-online` waits, and `jitterentropy` pre-start stalls are removed.

## Design approach

mujō avoids continuous background file scanners and heavy kernel allocator debugging paths that penalize every allocation or I/O path. Instead, it pairs namespace isolation for Flatpaks and session VMs with targeted sysctl hardening.

## Tunings and assertions

- **Kernel heap and page init:** `slab_debug=FZ` is disabled (saving roughly 1 GB of unreclaimable slab at idle and avoiding slow-path checks on every allocation) while keeping `slab_nomerge` and `init_on_free=1`. `page_poison=1` is omitted because it disables `init_on_alloc`/`init_on_free` and adds an extra scan of every allocated page, including `amdgpu` TTM/GTT pages.
- **IOMMU:** `intel_iommu=off` stays the default for boot and GPU stability. If you enable `security.mujo.devices.dmaProtection`, `iommuPassthrough` (`iommu=pt`) is available if I/O measurements require it.
- **Memory and zram:** Half of RAM is configured as zram swap with high swappiness and zero page-cluster read-ahead, preferring compressed anonymous pages in zram over dropping inode, directory, and page caches.
- **Boot page cache:** `warm-page-cache.service` pre-warms desktop binaries and libraries into the page cache at boot.
- **GPU:** `amdgpu`'s freed-page TTM pool is capped at 1 GiB (down from half of RAM), and build-time assertions require Linux 6.12 or newer and Mesa 25.0 or newer for RDNA4 support.
- **Storage and Nix:** `/nix` and `/persist` mount with `noatime,compress=zstd:1`, `/` is a 25% tmpfs, and Nix skips per-build `auto-optimise-store` hardlink hashing in favor of a scheduled `nix.optimise` timer.
- **Boot wait:** Disabling `systemd.network.wait-online` removes ~5.3 s of boot stall, `boot.loader.timeout = 0` skips menu delay, and clearing `jitterentropy`'s `ExecStartPre` removes a ~1 s startup delay.
- **btrfs checksum module (initrd):** the first btrfs mount `request_module()`s `crc32c` (`crc32c_cryptoapi`), and that modprobe waited ~1.3 s on `ftrace_lock`, held by amdgpu's load (`ftrace_module_enable` → `test_for_valid_rec` → one linear `find_kallsyms_symbol` scan of ~70k symbols per traced function). `crc32c_cryptoapi` is now in `boot.initrd.kernelModules`, so it is loaded before amdgpu takes the lock. VM: "first mount" → "using crc32c" 1.35 s → <1 ms (3/3 boots). Host (before): `/sysroot/nix` mounted 1.29 s late, store verify ended at 5.14 s, amdgpu at 4.80 s, so expect the initrd to end ~0.3 s earlier; amdgpu's own ~1.3 s of ftrace symbol scans then bound it (upstream, unfixed in 7.4-rc5).
- **amdgpu module load:** `ftrace_module_enable` checked each of amdgpu's ~15k ftrace records with `test_for_valid_rec` → `find_kallsyms_symbol`, a linear scan of its ~61k symbols, all under `ftrace_lock` in the initrd. A kernel patch builds one sorted copy of the module's symbol values and binary-searches it (same filters, same memory-region bound, same offset check). VM: `modprobe amdgpu` 1.71 s → 0.26 s (median of 6, spread ±15 ms); the amdgpu entries in `available_filter_functions` are identical (14947 entries, same sha256). On `main` amdgpu bounded the initrd (inserted at 4.80 s, after store verify once `/nix` mounts on time), so expect up to ~1 s off the initrd. The patch is local: if a kernel update stops it applying, the build fails; drop the entry.
- **dm_crypt off sysinit:** `dm_crypt` was in `boot.kernelModules`, so stage-2 `systemd-modules-load` (which `sysinit.target`, the firewall and so greetd wait for) loaded it; it depends on `trusted`/`encrypted-keys`, and its insert finished 0.20–0.30 s after every other module on `main` (6 boots of journal timestamps). `mujo-dm-crypt-load.service` (wanted by `multi-user.target`) now loads it in parallel with greetd; the unlock would autoload it anyway. VM: `gui-data-lock.sh` 51/51 ok (unlock, suspend/wake, sentry). Expect up to ~0.28 s off greetd's start on `main`.

## What is measured and what is not

`nix flake check` enforces the Linux 6.12+ and Mesa 25.0+ assertions, and `tests/hardware/test-gpu.sh` checks the running host's `amdgpu` driver, firmware, ReBAR, and GPU hangs or resets.

There are no automated overhead percentage limits, boot-time assertions, or `glxgears`/`vkmark`/`fio` benchmark harnesses in `tests/`. To check changes manually, use `systemd-analyze` or `systemd-analyze blame` for boot time, and `nix flake check` wall-clock time for evaluation and build cost.

## Reference

| Area | Setting / Assertion | Source |
|---|---|---|
| Kernel heap | `settings.kernel.slab-debug = false` | `nixos/security/mineral.nix` |
| Page init | `page_poison=1` omitted; `init_on_alloc=1`, `init_on_free=1` | `nixos/security/kernel.nix` |
| IOMMU | `dmaProtection = false`, `iommuPassthrough = false` | `nixos/security/devices.nix` |
| Memory and zram | `zramSwap.memoryPercent = 50`, `vm.swappiness = 150`, `vm.page-cluster = 0`, `vm.vfs_cache_pressure = 50`, `vm.dirty_background_ratio = 5`, `vm.dirty_ratio = 10`, `vm.watermark_boost_factor = 0` | `nixos/core/system-preferences.nix`, `nixos/hosts/main/_boot.nix` |
| Boot cache | `warm-page-cache.service` | `nixos/desktop/desktop.nix` |
| GPU | `ttm.page_pool_size=262144` (1 GiB); Linux ≥ 6.12 and Mesa ≥ 25.0 | `nixos/hosts/main/_gpu.nix` |
| Storage and Nix | `noatime,compress=zstd:1` on `/nix` and `/persist`; `/` tmpfs `size=25%`; `auto-optimise-store = false`, `nix.optimise.automatic = true` | `nixos/hosts/main/disko.nix`, `nixos/core/system-preferences.nix`, `nixos/core/nix.nix` |
| Boot wait | `systemd.network.wait-online.enable = false`, `boot.loader.timeout = 0`, `jitterentropy` `ExecStartPre` cleared | `nixos/hosts/main/_hardware-and-services.nix`, `nixos/hosts/main/_boot.nix`, `nixos/security/mineral.nix` |
| btrfs checksum module | `boot.initrd.kernelModules = ["crc32c_cryptoapi"]` | `nixos/hosts/main/_boot.nix` |
| amdgpu module load | `boot.kernelPatches` `ftrace-module-kallsyms` (`nixos/hosts/main/_ftrace-module-kallsyms.patch`) | `nixos/hosts/main/_boot.nix` |
| dm_crypt off sysinit | `mujo-dm-crypt-load.service` instead of `boot.kernelModules = ["dm_crypt"]` | `nixos/security/data-lock.nix` |
