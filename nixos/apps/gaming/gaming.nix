{
  flake.nixosModules.gaming = {
    lib,
    config,
    pkgs,
    ...
  }: let
    # WFHelper reads the login token out of Warframe's memory. appimage-run
    # puts it in a bubblewrap user namespace and Flatpak Steam puts the game
    # in another; a sibling namespace has no CAP_SYS_PTRACE over the game, so
    # the read is EPERM at any ptrace_scope. Run from the host namespace, the
    # user owns Flatpak's namespace, which Yama's scope 1 accepts -- so this
    # runs the extracted AppImage directly (nix-ld) instead of loosening
    # ptrace_scope. The AppImage self-updates in place; a new hash re-extracts.
    wfhelper = let
      fhs = pkgs.appimageTools.defaultFhsEnvArgs;
    in
      pkgs.writeShellApplication {
        name = "wfhelper";
        runtimeInputs = with pkgs; [coreutils gawk binutils squashfsTools];
        text = ''
          src="''${WFHELPER_APPIMAGE:-$HOME/Documents/AppImages/wfhelper.appimage}"
          dir="''${XDG_CACHE_HOME:-$HOME/.cache}/wfhelper/$(sha256sum "$src" | cut -c1-64)"
          if [ ! -x "$dir/wfhelper" ]; then
            rm -rf "$(dirname "$dir")"
            mkdir -p "$(dirname "$dir")"
            offset=$(LC_ALL=C readelf -h "$src" | awk 'NR==13{o=$5} NR==18{s=$5} NR==19{n=$5} END{print o+s*n}')
            unsquashfs -q -d "$dir" -o "$offset" "$src"
          fi
          export APPIMAGE="$src" APPDIR="$dir"
          export LD_LIBRARY_PATH="$dir:${pkgs.lib.makeLibraryPath (fhs.targetPkgs pkgs ++ fhs.multiPkgs pkgs)}"
          # Without an ozone flag it re-execs itself through $APPIMAGE to join
          # XWayland, and binfmt sends that straight back into appimage-run.
          exec "$dir/wfhelper" --no-sandbox --ozone-platform=x11 "$@"
        '';
      };

    # YGO Omega isn't packaged anywhere: upstream only publishes under a moving
    # "Latest" tag (no versioned tags) and updates itself in place, so the
    # install dir must be writable. First launch downloads it into a persisted
    # dir and checks the zip's sha256; after that the game's updater keeps it current.
    # Runs on nix-ld with the AppImage FHS libraries, like wfhelper.
    ygo-omega = let
      fhs = pkgs.appimageTools.defaultFhsEnvArgs;
      omegaSha256 = "93d4069d4d4f326e5819c172f514744dd85ef663d7769d7c02f4c9a7b6bb535e";
    in
      pkgs.writeShellApplication {
        name = "ygo-omega";
        runtimeInputs = with pkgs; [coreutils curl unzip libnotify];
        text = ''
          dir="''${XDG_DATA_HOME:-$HOME/.local/share}/ygo-omega"
          bin="$dir/YGO Omega.x86_64"
          if [ ! -f "$bin" ]; then
            notify-send -a "YGO Omega" "YGO Omega" "Downloading the game (~160 MB)..." || true
            mkdir -p "$dir"
            tmp=$(mktemp -d)
            trap 'rm -rf "$tmp"' EXIT
            curl -fL -o "$tmp/omega.zip" \
              https://github.com/duelists-unite/omega-releases/releases/download/Latest/linux-x64.zip
            echo "${omegaSha256}  $tmp/omega.zip" | sha256sum -c -
            unzip -q -o "$tmp/omega.zip" -d "$dir"
          fi
          # The zip ships GameAssembly.so 0666 and dirs 0777: any local
          # account could swap the code this user runs.
          chmod -R go-w "$dir"
          chmod +x "$bin"
          icon="$dir/YGO Omega_Data/Resources/UnityPlayer.png"
          if [ -f "$icon" ]; then
            mkdir -p "$HOME/.local/share/icons"
            cp -f "$icon" "$HOME/.local/share/icons/ygo-omega.png"
          fi
          cd "$dir"
          export LD_LIBRARY_PATH="$dir:${pkgs.lib.makeLibraryPath (fhs.targetPkgs pkgs ++ fhs.multiPkgs pkgs ++ [pkgs.sqlite])}"
          exec "$bin" "$@"
        '';
      };
    ygo-omega-desktop = pkgs.makeDesktopItem {
      name = "ygo-omega";
      desktopName = "YGO Omega";
      comment = "The Ultimate Yu-Gi-Oh! Simulator";
      exec = "ygo-omega %u";
      icon = "ygo-omega";
      categories = ["Game" "CardGame"];
      startupWMClass = "YGOOmega";
    };
  in {
    config = lib.mkIf config.mujo.features.gaming.enable {
      programs = {
        gamescope.enable = true;
        # Renice while a game runs. The yami shell registers the focused game
        # itself (settings → games → GameMode) and switches power-profiles-daemon
        # to performance and back (→ "performance" profile), so gamemode carries
        # no ppd hooks: they flipped the profile on every focus change and
        # fought the shell's. ppd owns EPP and the governor; gamemode's own
        # governor switch would fight it.
        gamemode = {
          enable = true;
          # no 32-bit libgamemode in gamemoderun's path (73 MiB of i686 libs): Steam is a Flatpak
          package = pkgs.gamemode.override {pkgsi686Linux.gamemode.lib = null;};
          settings.general = {
            renice = 10;
            desiredgov = "powersave";
            defaultgov = "powersave";
          };
        };
      };
      # Kernel NT sync objects for Proton 11 / GE: better frame pacing in
      # CPU-bound games. Built as a module, never autoloaded; /dev/ntsync is
      # 0666 by the driver itself.
      boot.kernelModules = ["ntsync"];

      # renice needs this group.
      users.users.${config.preferences.user.name}.extraGroups = ["gamemode"];

      environment.systemPackages = with pkgs; [
        wfhelper
        ygo-omega
        ygo-omega-desktop
      ];

      persistence.data.directories = [
        # WFHelper's login session, overlay settings and stats history.
        ".config/WFHelper"
        # YGO Omega itself (self-updating), with its decks, replays and login.
        ".local/share/ygo-omega"
        # Unity keeps settings under the company/product name.
        ".config/unity3d/Duelists Unite"
        # Moonlight: paired hosts and their client certificate.
        ".config/Moonlight Game Streaming Project"
      ];

      persistence.cache.directories = [
        "Games"
      ];
    };
  };
}
