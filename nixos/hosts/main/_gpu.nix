# AMD Radeon RX 9060 XT (16 GB) — Navi 44, RDNA4 (gfx1200), PCI id 1002:7590.
#
# Everything this card needs from the system, in one place:
#
#   kernel    6.12 is the first kernel whose amdgpu has Navi 44's IP blocks
#             (GFX 12.0.0, PSP/SMU 14.0.2, DCN 4.0.1); 6.6 and older fail to
#             initialise the card. The default linuxPackages (the 6.18 LTS
#             series here) is well past that; the assertion below catches a
#             kernel pin that is not.
#   firmware  linux-firmware, via hardware.enableRedistributableFirmware in
#             nixos/desktop/desktop.nix. Because amdgpu loads in stage 1, the
#             initrd builder copies every blob the module declares into the
#             initrd with it — all ~660 amdgpu blobs (36 MB), of which Navi 44
#             uses 15 (gc_12_0_0, psp_14_0_2, smu_14_0_2, dcn_4_0_1, sdma_7_0_0,
#             vcn_5_0_0, ...) — so no firmware has to come from the root
#             filesystem.
#   userspace Mesa (radeonsi for GL, RADV for Vulkan, 64-bit only) via
#             hardware.graphics in desktop.nix. Mesa 25.0 is the first release
#             with complete gfx12 support in both drivers.
#             Flatpak apps — Steam and every Proton game included — do not use
#             this Mesa: they render with their runtime's GL extension, which is
#             why nixos/apps/flatpak/flatpak.nix keeps Flathub updated on a timer.
{
  config,
  lib,
  pkgs,
  ...
}: {
  # Build Mesa without LLVM (-520 MiB closure): no llvmpipe/lavapipe/rusticl.
  hardware.graphics.package =
    (pkgs.mesa.override {
      galliumDrivers = [
        "radeonsi"
        "virgl"
        "zink"
        "softpipe"
      ];
      vulkanDrivers = [
        "amd"
        "virtio"
      ];
    }).overrideAttrs (old: {
      preConfigure = "";
      mesonFlags =
        (builtins.filter (
            f:
              !(lib.hasPrefix "-Dclang-libdir=" f
                || lib.hasPrefix "-Dgallium-rusticl=" f
                || lib.hasPrefix "-Dgallium-rusticl-enable-drivers=" f
                || lib.hasPrefix "-Dinstall-mesa-clc=" f
                || lib.hasPrefix "-Dinstall-precomp-compiler=" f
                || lib.hasPrefix "-Dtools=" f)
          )
          old.mesonFlags)
        ++ [
          (lib.mesonEnable "llvm" false)
          (lib.mesonBool "amd-use-llvm" false)
          (lib.mesonBool "gallium-rusticl" false)
        ];
      buildInputs =
        builtins.filter (
          p:
            !builtins.elem p [
              pkgs.mesa.llvmPackages.clang
              pkgs.mesa.llvmPackages.clang-unwrapped
              pkgs.mesa.llvmPackages.libllvm
              pkgs.mesa-libclc
              pkgs.spirv-llvm-translator
            ]
        )
        old.buildInputs;
      postInstall =
        (builtins.replaceStrings [
            ''
              mkdir -p $opencl/etc/OpenCL/vendors/
              echo $opencl/lib/libRusticlOpenCL.so > $opencl/etc/OpenCL/vendors/rusticl.icd''
          ] [
            "mkdir -p $opencl"
          ]
          old.postInstall)
        + "\nmkdir -p $cross_tools\n";
      postFixup =
        builtins.replaceStrings [
          "$opencl/lib/libRusticlOpenCL.so"
        ] [
          ""
        ]
        old.postFixup;
    });

  # Early KMS: amdgpu binds in the initrd, so Plymouth and the console come up
  # at the panel's native mode instead of on the firmware framebuffer.
  hardware.amdgpu.initrd.enable = true;
  services.xserver.videoDrivers = ["amdgpu"];

  # TTM keeps freed GPU (write-combined/uncached) pages in a pool for reuse,
  # capped by default at half of RAM (~31 GB here). Those pages show up in
  # no meminfo or cgroup counter -- just "used" -- and after a few days of
  # gaming the pool held ~2.7 GB at idle. 262144 pages = 1 GB is plenty to
  # absorb allocation churn; past it, freed pages go back to the system.
  boot.kernelParams = ["ttm.page_pool_size=262144"];

  # LACT: clocks, temperatures, fan speed, power draw and VRAM use, with a GUI
  # (`lact gui`) on top of a small root daemon -- the first place to look when
  # a game stutters or the card throttles. Without overdrive it reads all of
  # that and can set the power cap, but on this card that is all it can set:
  # amdgpu only creates gpu_od/ (custom fan curves, clocks, voltage offsets)
  # when the overdrive bit is in amdgpu.ppfeaturemask, and that bit taints the
  # kernel ("Overdrive is enabled, please disable it before reporting any
  # bugs"). Until then the card's own firmware fan curve runs. The switch is
  # hardware.amdgpu.overdrive.enable; LACT's GUI button for it refuses on
  # NixOS and says so.
  #
  # Who can drive it: the daemon's socket is /run/lactd.sock, mode 0660, group
  # wheel -- so any unsandboxed process running as the user can change fan and
  # power limits. Sandboxed ones cannot: native-sandbox mounts a fresh tmpfs on
  # /run and Flatpak never shows it, and the guest is not wheel.
  # ponytail: accepted, the GUI needs it; fan/power limits from a user
  # process are a hardware nuisance, not root. An empty admin group in
  # /etc/lact/config.yaml if that matters.
  services.lact.enable = true;
  # The daemon rewrites /etc/lact/config.yaml when settings change in the GUI.
  # Persist the directory, not the file: a bind-mounted single file breaks the
  # moment the writer replaces it instead of editing it in place.
  persistence.directories = ["/etc/lact"];

  # A GPU driver oops is the textbook case of a "harmless oops from a bad
  # driver". With panic_on_oops, it panics the whole machine —
  # before journald can flush the trace that would explain it — instead of
  # leaving a GPU reset or a dead display to recover from. Kernel-hardening
  # guides recommend turning it on (oops=panic); this host keeps it off, at a
  # priority above mkForce, so no hardening module can win by accident.
  boot.kernel.sysctl."kernel.panic_on_oops" = lib.mkOverride 40 0;

  assertions = [
    {
      assertion = lib.versionAtLeast config.boot.kernelPackages.kernel.version "6.12";
      message = ''
        The RX 9060 XT (RDNA4) needs Linux 6.12 or newer, but
        boot.kernelPackages is ${config.boot.kernelPackages.kernel.version}.
        Older amdgpu has no GFX 12 support and fails to initialise the card,
        leaving the desktop without GPU acceleration.
      '';
    }
    {
      assertion = lib.versionAtLeast config.hardware.graphics.package.version "25.0";
      message = ''
        The RX 9060 XT (RDNA4) needs Mesa 25.0 or newer for radeonsi and RADV,
        but hardware.graphics.package is ${config.hardware.graphics.package.version}.
        Older Mesa lacks complete gfx12 support.
      '';
    }
  ];
}
