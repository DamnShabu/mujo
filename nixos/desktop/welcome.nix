{self, ...}: {
  # First-boot wizard (welcome/welcome.py): username, profile picture, apps to
  # install (nixos/apps/flatpak/catalog.json -> picked.json; picks become the defaults).
  # Starts with the session until it writes ~/.local/state/welcome/done;
  # delete that file (or run `welcome`) to see it again.
  flake.nixosModules.welcome = {pkgs, ...}: let
    welcome = pkgs.stdenv.mkDerivation {
      pname = "welcome";
      version = "1";
      src = ./welcome;
      nativeBuildInputs = with pkgs; [wrapGAppsHook4 gobject-introspection];
      buildInputs = with pkgs; [gtk4 libadwaita];
      installPhase = ''
        install -Dm755 welcome.py $out/bin/welcome
        sed -i '1i #!${pkgs.python3.withPackages (p: [p.pygobject3])}/bin/python3' $out/bin/welcome
      '';
    };
  in {
    environment.systemPackages = [welcome];

    systemd.user.services.welcome = {
      description = "First-boot welcome wizard";
      wantedBy = ["graphical-session.target"];
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      unitConfig.ConditionPathExists = "!%h/.local/state/welcome/done";
      # sudo is the setuid wrapper; git commits the rename.
      path = [self.packages.${pkgs.stdenv.hostPlatform.system}.git "/run/wrappers" "/run/current-system/sw"];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${welcome}/bin/welcome";
      };
    };

    # plain: the "done" mark must be there before the data is unlocked, or
    # the welcome opens on every boot.
    persistence.plain.directories = [".local/state/welcome"];
  };
}
