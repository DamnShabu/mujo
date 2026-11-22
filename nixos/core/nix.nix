{...}: {
  flake.nixosModules.nix = {
    config,
    pkgs,
    ...
  }: {
    nix.settings = {
      experimental-features = ["nix-command" "flakes"];
      # auto-optimise-store is set from the Settings JSON in
      # nixos/core/system-preferences.nix (off). Setting it here as well
      # silently overrode that toggle.
      # max-jobs/cores are left at their defaults on purpose: they resolve to
      # "auto", which already scales down to a weak machine's core count.
    };

    nix.optimise.automatic = true;

    programs.direnv = {
      enable = true;
      silent = false;
      loadInNixShell = true;
      direnvrcExtra = "";
      nix-direnv = {
        enable = true;
      };
    };

    # nh clean in place of nix.gc (nixpkgs warns if both run): it also drops
    # stale gcroots, and --keep 5 matches GRUB's configurationLimit. Needs the
    # persisted timer stamps (_hardware-and-services.nix) to ever catch up.
    programs.nh = {
      enable = true;
      flake = "${config.preferences.user.home}/nixconf";
      clean = {
        enable = true;
        extraArgs = "--keep-since 14d --keep 5";
      };
    };

    programs.nix-ld.enable = true;
    nixpkgs.config.allowUnfree = true;

    environment.systemPackages = with pkgs; [
      # Nix tooling
      nil
      nixd
      statix
      alejandra
      mcp-nixos
      diffutils
      git

      python3
    ];
  };
}
