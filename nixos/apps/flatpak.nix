{
  flake.nixosModules.flatpak = {...}: {
    services.flatpak = {
      remotes = [
        {
          name = "flathub";
          location = "https://dl.flathub.org/repo/flathub.flatpakrepo";
        }
      ];

      # Everything installed from Flathub on the host, so a fresh install comes
      # back with the same applications (Zed is bound to Mod+T). Apps with
      # their own module (Steam, Vesktop) are
      # declared there. io.yoyogames.GameMakerBeta is not here: it came from a
      # local .flatpak bundle, which has no URL to install from.
      packages = [
        "dev.zed.Zed"
        "org.prismlauncher.PrismLauncher"
        "org.videolan.VLC"
      ];

      # Every Flatpak renders with the Mesa in its runtime's GL extension
      # (org.freedesktop.Platform.GL.default), not the host's: Steam, every
      # Proton game and Prism draw through it. nix-flatpak
      # installs but never updates unless told to, so that driver only moved
      # when someone ran `flatpak update` by hand, and otherwise missed every
      # RADV/radeonsi fix since install day. This timer (weekly, nix-flatpak's default) keeps the apps,
      # runtimes and GL extension current; it is a timer rather than
      # update.onActivation so a rebuild stays offline-capable and does not
      # wait on Flathub.
      update.auto.enable = true;
      # Runtimes no app uses any more (old GNOME/KDE platforms, i386 GL)
      # otherwise pile up, ~4 GB here.
      uninstallUnused = true;

      overrides = {
        global.Context = {
          sockets = ["wayland" "x11"];
          talk-names = [
            "org.kde.klipper"
            "org.freedesktop.portal.Desktop"
            "org.freedesktop.portal.*"
          ];
        };
      };
    };

    persistence.directories = [
      "/var/lib/flatpak"
    ];

    # Per-user side: the portal permission store (db/), `flatpak
    # override --user` files and any user-scope installs. App data (~/.var/app)
    # is persisted in core/general.nix.
    persistence.data.directories = [
      ".local/share/flatpak"
    ];
  };
}
