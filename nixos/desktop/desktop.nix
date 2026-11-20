{
  inputs,
  self,
  ...
}: {
  flake.nixosModules.desktop = {
    pkgs,
    config,
    ...
  }: let
    selfpkgs = self.packages."${pkgs.stdenv.hostPlatform.system}";
  in {
    imports = [
      self.nixosModules.gtk
      self.nixosModules.pipewire
      inputs.thyx.nixosModules.default
    ];

    # ── niri Wayland compositor ───────────────────────────────────────────────
    # This wires:
    #   - niri into services.displayManager.sessionPackages (so the greeter can
    #     discover and launch it),
    #   - xdg-desktop-portal + recommended portals,
    #   - services.graphical-desktop.enable → graphical-session.target in the
    #     user systemd instance (so user services can declare their dependencies).
    # ── display manager : SDDM ─────────────────────────────────────────────────
    services.xserver.enable = true;

    services.displayManager.sddm = {
      enable = true;
      thyx.enable = true;
    };

    services.displayManager.autoLogin = {
      enable = true;
      user = config.preferences.user.name;
    };
    services.displayManager.defaultSession = "niri";

    # A running niri keeps the config path it was started with (NIRI_CONFIG,
    # a store path), so a switch never reaches it. niri.service's ExecReload
    # loads the new generation's config, but NixOS's switch doesn't reload
    # user units: do it here. Never restart: that ends the session.
    system.userActivationScripts.niriReload = ''
      if ${pkgs.systemd}/bin/systemctl --user is-active -q niri.service; then
        ${pkgs.systemd}/bin/systemctl --user reload niri.service || true
      fi
    '';

    systemd.services.display-manager.environment.QML_IMPORT_PATH = "${pkgs.qt6.qt5compat}/lib/qt-6/qml";

    services.displayManager.enable = true;

    # ── GUI session environment ────────────────────────────────────────────────
    environment.sessionVariables = {
      NIXOS_OZONE_WL = "1";
      QT_QPA_PLATFORM = "wayland;xcb";
      DEFAULT_BROWSER = "xdg-open";
      BROWSER = "xdg-open";

      XDG_CURRENT_DESKTOP = "niri:GNOME";
    };

    # ── prompts ───────────────────────────────────────────────────────────────
    # soteria answers polkit (pkexec); gpg-agent asks through gcr's dialog.
    security.soteria.enable = true;
    # wantedBy alone does not restart it when a switch happens mid-session.
    systemd.user.targets.graphical-session.upholds = ["polkit-soteria.service"];
    programs.gnupg.agent = {
      enable = true;
      pinentryPackage = pkgs.pinentry-gnome3;
    };

    # ── packages ──────────────────────────────────────────────────────────────
    environment.systemPackages = [
      selfpkgs.terminal
      pkgs.wl-clipboard
      pkgs.cliphist
      pkgs.xdg-utils
      pkgs.nautilus
    ];

    services.gvfs.enable = true;

    # NixOS turns speech-dispatcher on by default; nothing here uses TTS, and it
    # drags in espeak-ng -> mbrola-voices (645 MB) plus a resident user daemon.
    services.speechd.enable = false;

    # ── fonts ─────────────────────────────────────────────────────────────────
    fonts.packages = with pkgs; [
      selfpkgs.monocraft-nerd
      fira-code
      nerd-fonts.jetbrains-mono
      ubuntu-sans
      cm_unicode
      corefonts
      unifont
      material-symbols
    ];

    fonts.fontconfig = {
      enable = true;
      antialias = true;
      hinting = {
        enable = true;
        style = "slight";
      };
      subpixel = {
        rgba = "rgb";
        lcdfilter = "default";
      };
      defaultFonts = {
        serif = ["Monocraft"];
        sansSerif = ["Monocraft"];
        monospace = ["Monocraft"];
      };
    };

    # Desktop file associations (xdg.mime) are in dms.nix: DMS's app picker
    # opens every file type.

    # ── polkit ────────────────────────────────────────────────────────────────
    # Nix store binaries cannot carry setuid bits, so pkexec from polkit is
    # not executable as root out of the store. security.wrappers handles
    # this the standard way (built into the polkit module itself).
    security.polkit = {
      enable = true;
      enablePkexecWrapper = true;
    };
    services.udisks2.enable = true;

    # ── hardware ──────────────────────────────────────────────────────────────
    hardware = {
      # enableAllFirmware pulls the full 770 MB linux-firmware tree. This host is
      # AMD-only (services.xserver.videoDrivers = ["amdgpu"]), and
      # enableRedistributableFirmware — already true — covers it.
      enableRedistributableFirmware = true;
      bluetooth.enable = false;
      graphics = {
        enable = true;
        enable32Bit = true;
      };
    };
  };
}
