{
  inputs,
  self,
  ...
}: {
  flake.nixosModules.skwd-wall = {
    pkgs,
    config,
    lib,
    ...
  }: let
    user = config.preferences.user.name;
    matugenDir = ./matugen;
    skwdPkg = inputs.skwd-wall.packages.${pkgs.stdenv.hostPlatform.system}.default;
    # skwd-wall-still's --blur radius for the overview backdrop; "slight".
    backdropBlur = 12;

    vkBackground = pkgs.writeShellScriptBin "skwd-wall-vk" ''
      SKWD_VK_LAYER=background exec ${skwdPkg}/bin/skwd-wall-vk "$@"
    '';

    themeHook = pkgs.writeShellScriptBin "skwd-wall-theme-hook" ''
            set -euo pipefail

            export PATH="${lib.makeBinPath (with pkgs; [
        coreutils
        findutils
        gnused
        gnugrep
        gawk
        jq
        procps
        dconf
        matugen
        util-linux
      ])}:$PATH"

            # Prevent concurrent runs
            LOCKDIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/skwd-wall"
            mkdir -p "$LOCKDIR"
            exec 200>"$LOCKDIR/theme-hook.lock"
            ${pkgs.util-linux}/bin/flock -w 10 200 || {
              echo "skwd-wall-theme-hook: Could not acquire lock, skipping" >&2
              exit 0
            }

            SRC="''${1:-}"
            THUMB="''${2:-}"

            # skwd-helm and walld report Wallpaper Engine walls by workshop ID
            # (optionally "we:"-prefixed) and videos by their file. matugen and
            # the backdrop need a still image: pass one through, map a
            # WE ID to its preview, else print the fallback $2.
            resolve_still() {
              local p="$1" f
              if [[ -f "$p" && ! "$p" =~ \.(mp4|mkv|webm|avi)$ ]]; then
                echo "$p"; return
              fi
              if [[ "$p" =~ ^(we:)?([0-9]+)$ ]]; then
                for f in "$HOME"/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/workshop/content/431960/"''${BASH_REMATCH[2]}"/preview.* \
                         "$HOME"/.local/share/Steam/steamapps/workshop/content/431960/"''${BASH_REMATCH[2]}"/preview.*; do
                  [[ -f "$f" ]] && { echo "$f"; return; }
                done
              fi
              echo "''${2:-}"
            }

            # 1. Resolve source image
            STILL=$(resolve_still "$SRC")
            if [[ -n "$STILL" ]]; then
              SRC="$STILL"
            else
              if [[ -n "$THUMB" && -f "$THUMB" ]]; then
                SRC="$THUMB"
              else
                # Try finding current wallpaper from skwd-helm outputs
                CURRENT=$(${skwdPkg}/bin/skwd-helm outputs 2>/dev/null | awk -F'\t' '{print $NF}' | head -n 1 || true)
                CURRENT=$(resolve_still "$CURRENT")
                if [[ -n "$CURRENT" ]]; then
                  SRC="$CURRENT"
                else
                  # Try latest thumbnail in skwd-wall-v2 cache
                  LATEST_THUMB=$(find "$HOME/.cache/skwd-wall-v2/thumbs" -name "*.webp" -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -f2- -d" " || true)
                  if [[ -n "$LATEST_THUMB" && -f "$LATEST_THUMB" ]]; then
                    SRC="$LATEST_THUMB"
                  fi
                fi
              fi
            fi

            if [[ -z "$SRC" || ! -f "$SRC" ]]; then
              echo "skwd-wall-theme-hook: No source image found" >&2
              exit 0
            fi

            echo "skwd-wall-theme-hook: Processing colors from $SRC"

            # 2. Record the still for the overview backdrop
            WALL_TARGET="$SRC"
            if [[ "$SRC" =~ \.cache/skwd-wall-v2/thumbs/ ]]; then
              FIRST_OUT=$(${skwdPkg}/bin/skwd-helm outputs 2>/dev/null | awk -F'\t' '{print $NF}' | head -n 1 || true)
              WALL_TARGET=$(resolve_still "$FIRST_OUT" "$SRC")
            fi
            mkdir -p "$HOME/.cache/mujo-wall"
            ${pkgs.jq}/bin/jq -n --arg wall "$WALL_TARGET" '{currentWall: $wall}' \
              > "$HOME/.cache/mujo-wall/wallpapers.json.tmp" \
              && mv "$HOME/.cache/mujo-wall/wallpapers.json.tmp" "$HOME/.cache/mujo-wall/wallpapers.json"
            # ...and restart the backdrop so it picks it up
            ${pkgs.systemd}/bin/systemctl --user restart --no-block skwd-backdrop.service || true

            # 3. matugen: colors.json plus the fish and btop themes (./matugen)
            (
              cd "${matugenDir}"
              ${pkgs.matugen}/bin/matugen image "$SRC" --source-color-index 0 -c config.toml
            )

            # Wait briefly for colors.json to settle
            sleep 0.15

            COLORS_JSON="$HOME/.cache/mujo-wall/colors.json"
            if [[ ! -f "$COLORS_JSON" ]]; then
              echo "skwd-wall-theme-hook: $COLORS_JSON was not generated" >&2
              exit 1
            fi

            # 4. matugen has written the fish and btop themes from the
            # templates in ./matugen. New shells source the fish one; running
            # shells only see universal variables, so replay it as those.
            BG=$(${pkgs.jq}/bin/jq -r '.background' "$COLORS_JSON")
            if command -v fish >/dev/null 2>&1; then
              sed 's/^set -g /set -U /' "$HOME/.config/quickshell/fish-theme.fish" | fish 2>/dev/null || true
            fi

            # 5. Synchronize Flatpak GTK themes
            if [[ -f "$HOME/.config/gtk-3.0/gtk.css" ]]; then
              for gdir in "$HOME/.var/app"/*/config/gtk-3.0; do
                if [[ -d "$gdir" ]]; then
                  cp -f "$HOME/.config/gtk-3.0/gtk.css" "$gdir/gtk.css"
                fi
              done
            fi
            if [[ -f "$HOME/.config/gtk-4.0/gtk.css" ]]; then
              for gdir in "$HOME/.var/app"/*/config/gtk-4.0; do
                if [[ -d "$gdir" ]]; then
                  cp -f "$HOME/.config/gtk-4.0/gtk.css" "$gdir/gtk.css"
                fi
              done
            fi

            # 6. Select the btop theme matugen wrote (./matugen/btop.theme)
            if [[ ! -f "$HOME/.config/btop/btop.conf" ]]; then
              cat > "$HOME/.config/btop/btop.conf" <<'BTOP_CONF_EOF'
      color_theme = "skwd"
      theme_background = False
      BTOP_CONF_EOF
            elif ! grep -q 'color_theme.*skwd' "$HOME/.config/btop/btop.conf"; then
              sed -i 's/^color_theme = .*/color_theme = "skwd"/' "$HOME/.config/btop/btop.conf" || true
            fi

            # 7. Synchronize GTK / GNOME dark mode preference via dconf
            if command -v dconf >/dev/null 2>&1; then
              HEX_CLEAN="''${BG#\#}"
              if [[ ''${#HEX_CLEAN} -eq 6 ]]; then
                R=$((16#''${HEX_CLEAN:0:2}))
                G=$((16#''${HEX_CLEAN:2:2}))
                B=$((16#''${HEX_CLEAN:4:2}))
                LUM=$(( (R * 299 + G * 587 + B * 114) / 1000 ))
                if (( LUM > 128 )); then
                  dconf write /org/gnome/desktop/interface/color-scheme "'prefer-light'" 2>/dev/null || true
                else
                  dconf write /org/gnome/desktop/interface/color-scheme "'prefer-dark'" 2>/dev/null || true
                fi
              fi
            fi

            echo "skwd-wall-theme-hook: Completed successfully"
    '';
  in {
    imports = [
      inputs.skwd-wall.nixosModules.default
    ];

    services.skwd-deck.enable = true;
    services.skwd-deck.extraPackages = lib.optional (pkgs.stdenv.hostPlatform.system == "x86_64-linux") self.packages.${pkgs.stdenv.hostPlatform.system}.skwd-deck-steamworks;

    # walld runs the configured post-processing command as `sh -c <command>`,
    # resolving both through its own PATH, which the upstream module limits to
    # skwd-paper and skwd-lens. With only the hook added it still logged
    # "post-processing spawn failed: No such file or directory" on every
    # apply: that was `sh`, not the hook. bash ships the `sh` it needs.
    #
    # vkBackground goes first: walld starts video and Wallpaper Engine walls
    # as `skwd-wall-vk` from PATH with SKWD_VK_LAYER=bottom hardcoded, and
    # niri's blur (xray, the default) and its overview backdrop only ever see
    # the *background* layer. On bottom, every blurred window, the pibble
    # menu and the overview showed black instead of the wallpaper.
    systemd.user.services.skwd-walld.path = lib.mkBefore [vkBackground themeHook pkgs.bash];

    # The overview backdrop: the current still, blurred, on its own surface
    # that niri moves into the backdrop (layer-rule in modules/wrappers/niri.nix).
    # The theme hook restarts it whenever the wallpaper changes.
    systemd.user.services.skwd-backdrop = {
      description = "Blurred wallpaper for the niri overview backdrop";
      after = ["skwd-walld.service" "graphical-session.target"];
      partOf = ["graphical-session.target"];
      wantedBy = ["graphical-session.target"];
      serviceConfig = {
        ExecStart = pkgs.writeShellScript "skwd-backdrop" ''
          WALL=$(${pkgs.jq}/bin/jq -r '.currentWall // empty' "$HOME/.cache/mujo-wall/wallpapers.json" 2>/dev/null)
          [[ -f "$WALL" ]] || exit 0
          exec ${skwdPkg}/bin/skwd-wall-still --namespace skwd-backdrop --blur ${toString backdropBlur} '*' "$WALL"
        '';
        Restart = "on-failure";
        RestartSec = 2;
      };
    };

    environment.systemPackages = [
      themeHook
      (pkgs.writeShellScriptBin "skwd-wall" ''
        exec skwd-wall-v2 "$@"
      '')
    ];

    systemd.user.services.skwd-wall-theme-listener = {
      description = "Skwd Wall Theme Event Listener";
      after = ["skwd-walld.service" "graphical-session.target"];
      partOf = ["graphical-session.target"];
      wantedBy = ["graphical-session.target"];
      path = with pkgs; [
        "/run/wrappers"
        "/run/current-system/sw"
        coreutils
        findutils
        gnused
        gnugrep
        gawk
        jq
        procps
        dconf
        matugen
        util-linux
        config.programs.fish.package
      ];
      serviceConfig = {
        ExecStart = pkgs.writeShellScript "skwd-wall-theme-listener-start" ''
          SOCKET="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/skwd-wall-v2/wall.sock"
          for i in {1..30}; do
            if [[ -S "$SOCKET" ]]; then
              break
            fi
            sleep 0.5
          done

          # Initial theme sync
          ${themeHook}/bin/skwd-wall-theme-hook || true

          # Event loop from skwd-helm watch. skwd.wall.applied is not handled
          # here: walld's own post-processing hook (configured below) runs the
          # theme hook for that event, and handling it here as well ran it twice.
          ${skwdPkg}/bin/skwd-helm watch 2>/dev/null | while read -r line; do
            EVENT=$(echo "$line" | ${pkgs.jq}/bin/jq -r '.event // empty' 2>/dev/null || true)
            if [[ "$EVENT" == "skwd.wall.theme_done" ]]; then
              SRC_VAL=$(echo "$line" | ${pkgs.jq}/bin/jq -r '.data.source // empty' 2>/dev/null || true)
              ${themeHook}/bin/skwd-wall-theme-hook "$SRC_VAL" || true
            fi
          done
        '';
        Restart = "always";
        RestartSec = 2;
      };
    };

    systemd.user.targets.graphical-session.upholds = ["skwd-wall-theme-listener.service"];

    # Edits the persisted copy: at boot, activation runs before ~/.config is
    # bind-mounted from /persist, so the home path is an empty tmpfs directory
    # and the old version never found config.json there -- the hook was only
    # ever configured by a runtime `switch`. A fresh install has no config.json
    # at all yet; start one with just these keys and walld fills in the rest.
    system.activationScripts.skwdWallInit = lib.stringAfter ["users" "createPersistentStorageDirs"] ''
      CONF_DIR="${
        if config.persistence.enable
        then "/persist/userdata${config.preferences.user.home}"
        else config.preferences.user.home
      }/.config/skwd-wall-v2"
      mkdir -p "$CONF_DIR"
      CONF_FILE="$CONF_DIR/config.json"
      [[ -s "$CONF_FILE" ]] || echo '{}' > "$CONF_FILE"
      # walld substitutes each %placeholder% already shell-quoted
      # ('/path/x.jpg'), so they must not be quoted again: "%path%" reached
      # the hook as a path with literal quotes in it, which no file matches.
      ${pkgs.jq}/bin/jq '.postProcessing = [{"command": "skwd-wall-theme-hook %path% %thumb% %type% %name%", "type": "all"}] | .system.postProcessOnRestore = true' "$CONF_FILE" > "$CONF_FILE.tmp" && mv "$CONF_FILE.tmp" "$CONF_FILE"
      chown -R ${user}:users "$CONF_DIR"
    '';

    persistence.data.directories = [
      ".config/skwd"
      ".local/share/skwd"
      ".local/state/skwd"
      ".config/skwd-wall-v2"
      ".local/share/skwd-wall-v2"
    ];

    persistence.cache.directories = [
      ".cache/skwd-wall-v2"
      # colors.json and the backdrop still
      ".cache/mujo-wall"
    ];
  };
}
