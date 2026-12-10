{
  # NVIDIA's own driver, on when a host (the installer's _machine.nix) sets
  # services.xserver.videoDrivers = ["nvidia"] and hardware.nvidia.open.
  # Without that the card runs on nouveau (Mesa NVK for Vulkan).
  # Secure Boot: the module is unsigned, which this kernel allows (no
  # MODULE_SIG_FORCE, and lsm= in kernel.nix leaves lockdown out).
  flake.nixosModules.nvidia = {
    config,
    lib,
    ...
  }: let
    prime = config.hardware.nvidia.prime;
    # The installer sets the bus ids on a laptop with a built-in GPU too.
    hybrid = prime.nvidiaBusId != "" && (prime.intelBusId != "" || prime.amdgpuBusId != "");
  in {
    config = lib.mkIf config.hardware.nvidia.enabled {
      hardware.nvidia = {
        # PRIME offload: the built-in GPU draws the desktop, the NVIDIA one
        # runs what `nvidia-offload <cmd>` starts (Vulkan games pick it
        # themselves). Idle, it powers off (RTD3, Turing and newer: the open
        # module); without that it drew power all the time.
        # upstream mkDefault-s it to reverseSync; one notch above that
        prime.offload.enable = lib.mkOverride 999 hybrid;
        prime.offload.enableOffloadCmd = lib.mkDefault hybrid;
        powerManagement.finegrained = lib.mkDefault (hybrid && config.hardware.nvidia.open);
        # The closed module is only picked for Maxwell to Volta, which the
        # current branch (595) dropped; 580 is their last.
        package = lib.mkIf (!config.hardware.nvidia.open) (lib.mkDefault config.boot.kernelPackages.nvidiaPackages.legacy_580);
        # VRAM is saved over a suspend (to /tmp, tmpfs: RAM, as amdgpu's S3
        # buffers are; data-sleep.nix). Without it niri and yami wake to
        # lost window buffers. Open + 595: the kernel's suspend hooks, no
        # systemd services.
        powerManagement.enable = lib.mkDefault true;
        # An X11 GUI (GTK3) with nothing to configure under niri.
        nvidiaSettings = lib.mkDefault false;
      };

      # niri wiki (Nvidia): the driver keeps freed buffers for reuse, and a
      # compositor's churn grew that pool to gigabytes of VRAM.
      environment.etc."nvidia/nvidia-application-profiles-rc.d/50-limit-free-buffer-pool-in-wayland-compositors.json".text = builtins.toJSON {
        rules = [
          {
            pattern = {
              feature = "procname";
              matches = "niri";
            };
            profile = "Limit Free Buffer Pool On Wayland Compositors";
          }
        ];
        profiles = [
          {
            name = "Limit Free Buffer Pool On Wayland Compositors";
            settings = [
              {
                key = "GLVidHeapReuseRatio";
                value = 0;
              }
            ];
          }
        ];
      };
    };
  };
}
