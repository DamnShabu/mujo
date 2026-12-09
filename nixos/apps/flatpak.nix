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
        "io.github.flattool.Warehouse"
        "org.prismlauncher.PrismLauncher"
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

      # No global override. It forced x11 onto every app (X11 clients can
      # read each other's keystrokes), and its talk-names never applied:
      # Flatpak reads bus names from "Session Bus Policy", not Context, and
      # portals are allowed by default anyway. Apps get their manifests'.
      #
      # Per app, the manifest grants that were sandbox escapes:
      # - org.freedesktop.Flatpak (`flatpak-spawn --host`): any command on
      #   the host, as this user;
      # - host/home: write ~/.config (fish, autostart, systemd --user),
      #   ~/nixconf (built as root by the next rebuild);
      # - org.freedesktop.secrets: the whole unlocked login keyring,
      #   Brave's Safe Storage key among it.
      # Each keeps only the folders it works in. Files elsewhere still open
      # through the portal's file chooser.
      # io.github.mujo.RobloxManager and io.github.flattool.Warehouse are left
      # as their manifests have them: both are built on flatpak-spawn --host
      # (Warehouse manages the Flatpaks through it).
      # devices=all (every raw device node, hidraw/i2c among them) only where
      # it is used: the GPU is enough for the editors (Vesktop: discord.nix).
      overrides = let
        noEscape = {"org.freedesktop.Flatpak" = "none";};
        noKeyring = {"org.freedesktop.secrets" = "none";};
      in {
        "com.obsproject.Studio" = {
          Context.filesystems = ["!host" "xdg-videos"];
          "Session Bus Policy" = noEscape;
        };
        "com.vscodium.codium" = {
          # its terminal is the sandbox's shell now, not the host's
          Context.filesystems = ["!host" "~/Projects"];
          Context.devices = ["!all" "dri"];
          "Session Bus Policy" = noEscape // noKeyring;
          Environment.USE_X11 = "false";
        };
        # As VSCodium: its terminal and language servers (downloaded, run
        # with its rights) stay in the sandbox, and it sees ~/Projects only,
        # not ~/nixconf (which root builds) or the keyring.
        "dev.zed.Zed" = {
          Context.sockets = ["wayland" "!x11" "!fallback-x11" "!ssh-auth" "!pulseaudio"];
          Context.filesystems = ["!home" "!host" "~/Projects"];
          Context.devices = ["!all" "dri"];
          "Session Bus Policy" = noEscape // noKeyring;
        };
        "md.obsidian.Obsidian" = {
          Context.sockets = ["wayland" "!x11" "!fallback-x11" "!ssh-auth"];
          # its vaults (obsidian.json)
          Context.filesystems = ["!home" "!/mnt" "!/media" "!xdg-run/gnupg" "~/Documents/obsidianVaults" "~/Projects/drawn-from-below" "~/nixconf/reports"];
          "Session Bus Policy" = noKeyring;
          Environment.USE_X11 = "false";
        };
        "io.yoyogames.GameMakerBeta".Context.filesystems = ["!home" "~/Projects" "~/GameMakerProjects:create"];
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
