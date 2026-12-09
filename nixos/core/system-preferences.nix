{lib, ...}: {
  flake.nixosModules.system-preferences = {
    config,
    pkgs,
    ...
  }: {
    networking.hostName = lib.mkDefault "main";
    time.timeZone = lib.mkDefault config.preferences.locale.timeZone;
    i18n.defaultLocale = lib.mkDefault config.preferences.locale.default;

    networking.firewall = {
      enable = lib.mkDefault true;
    };

    services.openssh = {
      enable = lib.mkDefault false;
      settings = {
        PermitRootLogin = lib.mkDefault "no";
        PasswordAuthentication = lib.mkDefault false;
        KbdInteractiveAuthentication = lib.mkDefault false;
        X11Forwarding = lib.mkDefault false;
      };
      # Enabling sshd must not also expose it; open the port deliberately.
      openFirewall = lib.mkDefault false;
    };

    # Off by default: it hashes and hardlinks every path on the critical path
    # of every build, and nix.optimise.automatic (nixos/core/nix.nix) gets the
    # same disk saving on a schedule.
    nix.settings.auto-optimise-store = lib.mkDefault false;

    # Quick shutdown: a unit that ignores SIGTERM gets SIGKILL after 10 s, not
    # 90 s. Units that must finish (data close, guest wipe, minecraft) set their own.
    systemd.settings.Manager.DefaultTimeoutStopSec = "10s";
    systemd.user.settings.Manager.DefaultTimeoutStopSec = "10s";

    zramSwap = {
      enable = lib.mkDefault true;
      memoryPercent = lib.mkDefault 50;
    };
    # Setup fails (EBUSY on comp_algorithm) on a device still sized from an earlier
    # run, which suspend's swapoff (data-sleep.nix) leaves behind: reset it first.
    # Ignored while it is in use as swap (EBUSY); it holds nothing otherwise.
    systemd.services."systemd-zram-setup@".serviceConfig.ExecStartPre = "-${pkgs.zram-generator}/lib/systemd/system-generators/zram-generator --reset-device %i";

    security.mujo = {
      boot.secureBoot = lib.mkDefault false;
      storage = {
        encryptedSwap = lib.mkDefault true;
        coredumpDisabled = lib.mkDefault true;
      };
    };
  };
}
