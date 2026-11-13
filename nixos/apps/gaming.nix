{...}: {
  flake.nixosModules.gaming = {pkgs, ...}: let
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
  in {
    programs = {
      gamescope.enable = true;
    };

    environment.systemPackages = with pkgs; [
      mangohud
      wfhelper
    ];

    # WFHelper's login session, overlay settings and stats history.
    persistence.data.directories = [
      ".config/WFHelper"
    ];

    persistence.cache.directories = [
      "Games"
    ];
  };
}
