{self, ...}: {
  flake.nixosModules.general = {
    pkgs,
    config,
    ...
  }: {
    imports = [
      self.nixosModules.hjem
      self.nixosModules.nix
    ];

    users.users.${config.preferences.user.name} = {
      isNormalUser = true;
      # The account's identity. The name above is interchangeable; uid and
      # home are not, so a rename keeps every file, permission and password.
      uid = 1000;
      inherit (config.preferences.user) home;
      description = "${config.preferences.user.name}'s account";
      # Not "input": it opens every /dev/input/event* (keyboards included) to
      # anything running as this user, Flatpaks with devices=all among them --
      # a keylogger for the unlock password. Gamepads come through logind's
      # uaccess ACLs without it.
      extraGroups = ["wheel" "systemd-journal"];
      shell = self.packages.${pkgs.stdenv.hostPlatform.system}.environment;

      hashedPasswordFile = "/persist/passwd";
    };

    # No passwordless sudo rule: nixos-rebuild is root-equivalent, so a
    # NOPASSWD rebuild handed root to anything running as this user (a
    # Flatpak that escaped, say). `nh os switch` asks.

    environment.shells = [
      self.packages.${pkgs.stdenv.hostPlatform.system}.environment
    ];

    # The NixOS + Nix HTML manuals are ~50 MB and are rebuilt on every switch;
    # man pages stay, since those are what actually gets read at the terminal.
    documentation.info.enable = false;
    documentation.nixos.enable = false;
    documentation.doc.enable = false;

    persistence.data.directories = [
      "nixconf"

      "Pictures"
      "Videos"
      "Documents"
      "Downloads"
      "Projects"
      "Desktop"

      ".ssh"

      ".config/gh"
      ".cache/gh"

      ".local/share/applications"
      ".config/quickshell"
      ".local/state/quickshell"
      ".agents"
      # Every Flatpak's data. Per-app entries under it only stack a second
      # bind mount of the same directory; a cache dir sent to usercache is fine.
      ".var/app"

      ".config/dconf"
      ".config/gtk-3.0"
      ".config/gtk-4.0"
      ".config/qt6ct"
      ".config/autostart"
      ".local/share/pki"
      ".local/share/keyrings"
    ];

    system.activationScripts."create-initial-face" = {
      deps = ["createPersistentStorageDirs"];
      text = ''
        targetDir="/persist/userdata${config.preferences.user.home}"
        mkdir -p "$targetDir"
        chown "${config.preferences.user.name}" "$targetDir"
        if [ -f "$targetDir/.face" ] && [ ! -e "$targetDir/.face.icon" ]; then
          ln -sf "$targetDir/.face" "$targetDir/.face.icon"
        elif [ -f "$targetDir/.face.icon" ] && [ ! -e "$targetDir/.face" ]; then
          ln -sf "$targetDir/.face.icon" "$targetDir/.face"
        fi
      '';
    };

    persistence.cache.directories = [
      ".local/share/zoxide"
      ".local/share/direnv"
      ".local/share/fish"
    ];
  };
}
