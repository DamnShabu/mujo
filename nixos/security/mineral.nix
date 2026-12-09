{inputs, ...}: {
  flake.nixosModules.security-mineral = {
    config,
    lib,
    ...
  }: let
    cfg = config.security.mujo.mineral;
  in {
    imports = [
      inputs.nix-mineral.nixosModules.nix-mineral
    ];

    options.security.mujo.mineral = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = config.security.mujo.enable;
        description = "Enable nix-mineral kernel, sysctl, and attack surface hardening with desktop compatibility";
      };
    };

    config = lib.mkIf cfg.enable {
      nix-mineral = {
        enable = true;
        preset = ["compatibility"];

        # Mujo manages root as an ephemeral tmpfs, /persist via btrfs subvolumes,
        # and persistence via impermanence bind mounts. Disable nix-mineral's Kicksecure-style
        # synthetic filesystem remounts so they do not conflict with impermanence.
        filesystems.enable = false;

        kernel-modules.enable = false; # Mujo manages driver and kernel module loading
        # The compatibility preset turns this off; only @wheel may use the nix daemon.
        settings.misc.nix-wheel = true;
        # Mujo sets kernel.sysrq = 4 (SAK only) in kernel.nix; mineral
        # mkForce'd it to 0 over that, silently, and the kernel test failed on it.
        settings.kernel.sysrq = "none";
        settings.system.proc-mem-force = "never";
        settings.network.random-mac = false; # per-boot random MACs break DHCP reservations; see privacy.nix
        # Keep efi_pstore: an oops that hangs the machine is otherwise lost
        # before journald flushes it (archived by systemd-pstore, see
        # hosts/main/_hardware-and-services.nix).
        settings.debug.efipstore = true;
        # slab_debug=FZ red-zones and sanity-checks every kernel heap object
        # and forces the slab slow path: ~1 GB of unreclaimable slab at idle
        # and CPU on every allocation. init_on_free, slab_nomerge (kernel.nix)
        # and hardened usercopy stay; mineral's performance preset drops this too.
        settings.kernel.slab-debug = false;
      };
      # The daemon stays; its ExecStartPre `--status` only prints a health
      # report, and it held sysinit.target ~1s on every boot.
      systemd.services.jitterentropy.serviceConfig.ExecStartPre = lib.mkForce [];
    };
  };
}
