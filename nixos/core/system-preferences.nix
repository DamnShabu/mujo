{lib, ...}: {
  flake.nixosModules.system-preferences = {config, ...}: {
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

    zramSwap = {
      enable = lib.mkDefault true;
      memoryPercent = lib.mkDefault 50;
    };

    security.mujo = {
      boot.secureBoot = lib.mkDefault false;
      storage = {
        encryptedSwap = lib.mkDefault true;
        coredumpDisabled = lib.mkDefault true;
      };
    };
  };
}
