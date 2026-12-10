{
  inputs,
  self,
  ...
}: {
  flake.nixosConfigurations.main = inputs.nixpkgs.lib.nixosSystem {
    specialArgs = {
      inherit inputs self;
    };
    modules = [
      self.nixosModules.hostMain
    ];
  };

  flake.nixosModules.hostCommon = {
    config,
    lib,
    pkgs,
    ...
  }: {
    imports = [
      ./_boot.nix
      ./_networking.nix
      ./_hardware-and-services.nix
      ./_usbguard.nix

      self.nixosModules.base
      self.nixosModules.general
      self.nixosModules.desktop

      self.nixosModules.ui-overrides

      self.nixosModules.impermanence
      self.nixosModules.system-preferences

      self.nixosModules.flatpak

      self.nixosModules.pi
      self.nixosModules.vm-mcp
      self.nixosModules.herdr
      self.nixosModules.helium
      self.nixosModules.discord
      self.nixosModules.picked
      self.nixosModules.steam
      self.nixosModules.gaming
      self.nixosModules.user-config
      self.nixosModules.user
      self.nixosModules.mullvad
      self.nixosModules.minecraft
      self.nixosModules.searxng

      self.nixosModules.notifications
      self.nixosModules.yami
      self.nixosModules.welcome
      self.nixosModules.keyd
      self.nixosModules.nvidia

      # Mujo 2.0 Security Architecture Subsystems
      self.nixosModules.security-baseline
      self.nixosModules.security-kernel
      self.nixosModules.security-boot
      self.nixosModules.security-storage
      self.nixosModules.security-data-lock
      self.nixosModules.security-data-sleep
      self.nixosModules.security-sentry
      self.nixosModules.security-network
      self.nixosModules.security-users
      self.nixosModules.security-devices
      self.nixosModules.security-audit
      self.nixosModules.security-privacy
      self.nixosModules.security-mineral
      self.nixosModules.security-store-verify

      self.nixosModules.plymouth

      # disko
      inputs.disko.nixosModules.disko
      self.diskoConfigurations.hostMain

      # flatpak management
      inputs.nix-flatpak.nixosModules.nix-flatpak
    ];

    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    programs.appimage.enable = true;
    # No programs.appimage.binfmt: systemd-binfmt held sysinit.target (and greetd) ~0.9 s.
    # The same appimage-run handler is registered off the critical path instead, so
    # executing an .appimage (Gear Lever, file managers) works without fuse2 (gone from nixpkgs).
    systemd.services.appimage-binfmt = {
      description = "Register AppImage binfmt handler (appimage-run)";
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [pkgs.util-linux];
      script = ''
        d=/proc/sys/fs/binfmt_misc
        mountpoint -q $d || mount -t binfmt_misc binfmt_misc $d
        [ -e $d/appimage ] || echo ':appimage:M::\x7fELF....AI\x02:\xff\xff\xff\xff\x00\x00\x00\x00\xff\xff\xff:${lib.getExe config.programs.appimage.package}:' > $d/register
      '';
    };

    # Use the host's configured glibcLocales in FHS envs instead of the full 223 MiB all-locales package.
    nixpkgs.overlays = [
      (final: prev: {
        # zbarimg only (yami's QR from screenshots): no zbarcam GUIs (Qt5, GTK3), no ghostscript
        zbar = prev.zbar.override {
          enableVideo = false;
          withXorg = false;
          imagemagickBig = final.imagemagick;
        };
        # No GStreamer media backend (GtkVideo playback): drops gst-plugins-bad, flite, wildmidi (-134 MiB).
        # Rebuilds every gtk4 dependent (ffmpeg, sdl3, nautilus, gamescope, ...) locally.
        gtk4 = prev.gtk4.overrideAttrs (o: {
          buildInputs = builtins.filter (p: !builtins.elem p [prev.gst_all_1.gst-plugins-base prev.gst_all_1.gst-plugins-bad]) o.buildInputs;
          mesonFlags = o.mesonFlags ++ ["-Dmedia-gstreamer=disabled"];
        });
        # From unmodified nixpkgs (cache.nixos.org): with the gtk4 above its
        # qtwebengine missed the cache (ffmpeg -> sdl3 -> zenity -> gtk4) and
        # built for hours. Costs a second Qt/ffmpeg in the closure instead.
        amethyst-mod-manager = (import prev.path {inherit (prev.stdenv.hostPlatform) system;}).amethyst-mod-manager;
        buildFHSEnvBubblewrap = final.callPackage (final.path + "/pkgs/build-support/build-fhsenv-bubblewrap") {
          callPackage = pkg: args:
            final.callPackage pkg (
              args
              // {
                pkgs = final // {glibcLocales = config.i18n.glibcLocales;};
              }
            );
        };
      })
    ];

    system.stateVersion = "25.11";
  };

  flake.nixosModules.hostMain = {
    imports = [
      self.nixosModules.hostCommon
      ./_gpu.nix
      ./_main-hardware.nix
      self.nixosModules.tryx
      self.nixosModules.virt
    ];
  };
}
