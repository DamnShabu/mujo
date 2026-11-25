{
  lib,
  inputs,
  ...
}: {
  flake.wrappers.niri = {
    wlib,
    pkgs,
    config,
    ...
  }: {
    imports = [wlib.wrapperModules.niri];

    options.terminal = lib.mkOption {
      type = lib.types.str;
      default = "foot";
    };

    config = let
      # Display + input settings — the single source of truth for these, folded
      # in below. Seeded to the current values, so a rebuild is a no-op until
      # something is changed. See niri-settings.json.
      ns =
        if builtins.pathExists ./niri-settings.json
        then builtins.fromJSON (builtins.readFile ./niri-settings.json)
        else {
          outputs = {};
          input = {};
        };
      nin = ns.input or {};
    in {
      # yami-niri (github:Trendorin/yami-niri): niri v26.04 plus yami's
      # series (tearing for games, realtime main thread, show-only-in /
      # hide-from layer rules) and two smithay patches (async flips, binds
      # in non-Latin layouts), applied to the vendored smithay. Their 0001
      # is left out: it only adds a target-cpu=native LTO profile and points
      # smithay at a local checkout, which the vendored patching replaces.
      # The version string says "yami": the shell detects the fork by it.
      package = let
        yn = inputs.yami-niri;
        series = dir: map (f: "${yn}/patches/${dir}/${f}") (lib.attrNames (builtins.readDir "${yn}/patches/${dir}"));
        version = lib.head (builtins.match ''.*VERSION="([^"]+)".*'' (builtins.readFile "${yn}/yami-niri.sh"));
      in
        pkgs.niri.overrideAttrs (old: {
          cargoDeps = pkgs.runCommand "${old.cargoDeps.name}-yami" {nativeBuildInputs = [pkgs.patch];} ''
            cp -r --no-preserve=mode ${old.cargoDeps} $out
            for p in ${lib.concatStringsSep " " (series "smithay")}; do
              patch -p1 -d $out/source-git-0/smithay-0.7.0 < $p
            done
          '';
          env = (old.env or {}) // {NIRI_BUILD_VERSION_STRING = "${version} (yami-niri)";};
          patches =
            (old.patches or [])
            ++ lib.drop 1 (series "niri")
            ++ [
              # ./niri-fullscreen-capture-cursor.patch
              # A second seat, `agent`, for Marea's hands: her own pointer (a
              # mint cursor) and keyboard, driven only by virtual devices made
              # for it, so yours stay yours. `niri msg agent-seat` tells which
              # windows hear it, and tiled windows now report where they are on
              # screen. NIRI_AGENT_SEAT=0 leaves it out. See src/agent_seat.rs
              # in the patch for what it does and does not do.
              ./niri-agent-seat.patch
            ];
        });

      settings = {
        prefer-no-csd = _: {};

        hotkey-overlay = {
          skip-at-startup = _: {};
        };

        # No theme: niri's default, "default", is ~/.local/share/icons/default,
        # which yami points at its cursor (yami's cursor.kdl names it outright).
        cursor = {
          xcursor-size = 24;
        };

        input = {
          focus-follows-mouse = _: {};

          keyboard = {
            xkb = {
              layout = nin.keyboard_layout or "us";
              options = "grp:alt_shift_toggle,caps:escape";
            };
            repeat-rate = nin.repeat_rate or 40;
            repeat-delay = nin.repeat_delay or 250;
          };

          workspace-auto-back-and-forth = _: {};

          touchpad =
            {}
            // (lib.optionalAttrs (nin.touchpad_natural_scroll or true) {natural-scroll = _: {};})
            // (lib.optionalAttrs (nin.touchpad_tap or true) {tap = _: {};})
            // (lib.optionalAttrs (nin.touchpad_dwt or false) {dwt = _: {};});

          mouse =
            {
              accel-profile = nin.mouse_accel_profile or "flat";
              accel-speed = nin.mouse_accel_speed or 0.0;
            }
            // (lib.optionalAttrs (nin.mouse_natural_scroll or false) {natural-scroll = _: {};})
            // (lib.optionalAttrs (nin.mouse_middle_emulation or false) {middle-emulation = _: {};});
        };

        binds = {
          "Mod+Tab".toggle-overview = _: {};

          "Mod+Return".spawn = config.terminal;

          "Mod+Q".close-window = _: {};
          # Tap-Super -> KEY_F13 via keyd (nixos/desktop/keyd.nix). xkb maps that
          # keycode to the XF86Tools keysym, not to F13, and niri matches binds
          # by keysym -- a bind named "F13" here never fires. This is the
          # launcher trigger that actually fires.
          "XF86Tools".spawn = ["yami-shell" "msg" "launcher"];
          "Mod+Space".spawn = ["yami-shell" "msg" "launcher"];
          "Mod+Ctrl+L".spawn = ["swaylock" "-f" "-c" "000000"];

          "Mod+F".maximize-column = _: {};
          "Mod+G".fullscreen-window = _: {};
          "Mod+Shift+F".toggle-window-floating = _: {};
          "Mod+Shift+G".toggle-windowed-fullscreen = _: {};
          "Mod+C".center-column = _: {};
          "Mod+W".toggle-column-tabbed-display = _: {};
          "Mod+Shift+W".spawn = ["yami-shell" "msg" "walls"];
          "Mod+E".spawn = "yami-files";
          # Flatpak exports binaries under the full app ID, not a short name
          # (e.g. /var/lib/flatpak/exports/bin/dev.zed.Zed), so these
          # go through `flatpak run` rather than a bare spawn.
          "Mod+A".spawn = ["foot" "claude"];
          # new herdr workspace in ~ (nixos/apps/herdr.nix)
          "Mod+Shift+A".spawn = "herdr-new";
          "Mod+B".spawn = "brave-origin";
          "Mod+T".spawn = ["flatpak" "run" "dev.zed.Zed"];

          # cross-boundary navigation (wraps across monitors/workspaces)
          "Mod+H"."focus-column-or-monitor-left" = _: {};
          "Mod+L"."focus-column-or-monitor-right" = _: {};
          "Mod+K"."focus-window-or-workspace-up" = _: {};
          "Mod+J"."focus-window-or-workspace-down" = _: {};

          "Mod+Left".focus-column-left = _: {};
          "Mod+Right".focus-column-right = _: {};
          "Mod+Up"."focus-window-up-or-bottom" = _: {};
          "Mod+Down"."focus-window-down-or-top" = _: {};

          "Mod+Home"."focus-column-first" = _: {};
          "Mod+End"."focus-column-last" = _: {};
          "Mod+BackSpace".focus-window-previous = _: {};

          # move windows/columns across boundaries
          "Mod+Shift+H"."move-column-left-or-to-monitor-left" = _: {};
          "Mod+Shift+L"."move-column-right-or-to-monitor-right" = _: {};
          "Mod+Shift+K"."move-window-up-or-to-workspace-up" = _: {};
          "Mod+Shift+J"."move-window-down-or-to-workspace-down" = _: {};

          "Mod+Shift+Home"."move-column-to-first" = _: {};
          "Mod+Shift+End"."move-column-to-last" = _: {};

          # swap windows within a column
          "Mod+Ctrl+K".swap-window-left = _: {};
          "Mod+Ctrl+J".swap-window-right = _: {};

          # consume/expel windows between columns
          "Mod+BraceLeft"."consume-or-expel-window-left" = _: {};
          "Mod+BraceRight"."consume-or-expel-window-right" = _: {};

          # opacity toggle
          "Mod+O".toggle-window-rule-opacity = _: {};

          # resize with brackets (replaces Ctrl+HJKL)
          "Mod+Ctrl+BraceLeft".set-column-width = "-5%";
          "Mod+Ctrl+BraceRight".set-column-width = "+5%";
          "Mod+Ctrl+Minus".set-window-height = "-5%";
          "Mod+Ctrl+Equal".set-window-height = "+5%";

          "Mod+1".focus-workspace = 1;
          "Mod+2".focus-workspace = 2;
          "Mod+3".focus-workspace = 3;
          "Mod+4".focus-workspace = 4;

          "Mod+Shift+1".move-column-to-workspace = 1;
          "Mod+Shift+2".move-column-to-workspace = 2;
          "Mod+Shift+3".move-column-to-workspace = 3;
          "Mod+Shift+4".move-column-to-workspace = 4;

          # mouse/touchpad
          "Mod+WheelScrollUp" = _: {
            props.cooldown-ms = 150;
            content.focus-workspace-up = _: {};
          };
          "Mod+WheelScrollDown" = _: {
            props.cooldown-ms = 150;
            content.focus-workspace-down = _: {};
          };
          "Mod+Ctrl+WheelScrollUp" = _: {
            props.cooldown-ms = 150;
            content.move-column-to-workspace-up = _: {};
          };
          "Mod+Ctrl+WheelScrollDown" = _: {
            props.cooldown-ms = 150;
            content.move-column-to-workspace-down = _: {};
          };
          "Mod+Shift+WheelScrollDown".focus-column-right = _: {};
          "Mod+Shift+WheelScrollUp".focus-column-left = _: {};
          "Mod+WheelScrollRight".focus-column-right = _: {};
          "Mod+WheelScrollLeft".focus-column-left = _: {};

          # audio
          "Mod+V".spawn-sh = "${pkgs.wireplumber}/bin/wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
          "XF86AudioRaiseVolume".spawn-sh = "wpctl set-volume -l 1.4 @DEFAULT_AUDIO_SINK@ 5%+";
          "XF86AudioLowerVolume".spawn-sh = "wpctl set-volume -l 1.4 @DEFAULT_AUDIO_SINK@ 5%-";
          "XF86AudioMute".spawn-sh = "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
          "XF86AudioMicMute".spawn-sh = "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";

          # brightness
          "XF86MonBrightnessUp".spawn-sh = "${pkgs.brightnessctl}/bin/brightnessctl s 5%+";
          "XF86MonBrightnessDown".spawn-sh = "${pkgs.brightnessctl}/bin/brightnessctl s 5%-";

          # screenshots: yami-shot's area selection
          "Mod+Shift+S".spawn = ["yami-shell" "msg" "screenshot" "area"];
          "Mod+Ctrl+S".screenshot-window = _: {};
          "Mod+Ctrl+Shift+S".screenshot-screen = _: {};

          # display / session
          "Mod+Shift+P"."power-off-monitors" = _: {};
          "Mod+Shift+R".spawn-sh = "${lib.getExe config.package} msg action reload-config";
          "Mod+Shift+Slash"."show-hotkey-overlay" = _: {};
        };

        layout = {
          # gaps + struts is how far a window sits from the edge of the usable
          # area.
          gaps = 10;
          background-color = "transparent";

          struts = {
            left = 10;
            right = 10;
            top = 10;
            bottom = 10;
          };

          focus-ring = {
            off = _: {};
          };

          shadow = {
            softness = 1;
            spread = 0;
            offset = _: {
              props = {
                x = 0;
                y = 0;
              };
            };
            color = "#E6E1CFAA";
            inactive-color = "#E6E1CF55";
          };
        };

        window-rules = [
          {
            geometry-corner-radius = 4;
            clip-to-geometry = true;
          }
          {
            # mujō Settings — maximized like a regular window, just rounded.
            matches = [{title = "^mujō.*";}];
            open-maximized = true;
            geometry-corner-radius = 14;
            clip-to-geometry = true;
          }
          {
            # Steam games (Proton and native) and gamescope: VRR on, see outputs.
            matches = [{app-id = "^steam_app_";} {app-id = "^gamescope$";}];
            variable-refresh-rate = true;
          }
          {
            matches = [{app-id = "^foot$";}];
            open-maximized = true;
          }
          {
            matches = [{app-id = "(?i)brave";}];
            open-maximized = true;
          }
          {
            matches = [{app-id = "^yami-files$";}];
            open-maximized = true;
          }
          {
            matches = [{app-id = "(?i)steam";}];
            open-maximized = true;
          }
          {
            matches = [{app-id = "(?i)vesktop";}];
            open-maximized = true;
          }
          {
            # The Mullvad app (from its tray icon or the yami widget) drops
            # down under the bar's right side, where the tray is, like the
            # app's tray popup on other systems.
            # ponytail: fixed offset from yami's bar (top, floating, 95 %
            # wide, tray leftmost on the right); retune x/y if the bar moves.
            # Its app-id is mullvad-vpn, not the desktop file's StartupWMClass.
            matches = [{app-id = "^mullvad-vpn$";}];
            open-floating = true;
            default-floating-position = _: {
              props = {
                # y counts from below the bar (its exclusive zone), x from
                # the screen's right edge.
                x = 90;
                y = 6;
                relative-to = "top-right";
              };
            };
          }
          {
            matches = [
              {
                app-id = "(?i)steam";
                title = "^notificationtoasts_\\d+_desktop$";
              }
            ];
            default-floating-position = _: {
              props = {
                x = 10;
                y = 10;
                relative-to = "bottom-right";
              };
            };
            open-floating = true;
            open-focused = false;
          }
        ];

        workspaces = let
          enabledOutputs = lib.filterAttrs (_name: o: o.enabled or true) (ns.outputs or {});
          outputNames = builtins.attrNames enabledOutputs;
          mkWorkspace = output: idx: {
            # Number first: yami labels a workspace with its name's first character.
            name = "${toString idx}-${output}";
            value = {
              open-on-output = output;
              layout.gaps = 5;
            };
          };
          fallbackWorkspaces = lib.listToAttrs (
            map (i: {
              name = "w${toString i}";
              value = {layout.gaps = 5;};
            }) (lib.range 1 4)
          );
          outputWorkspaces = lib.listToAttrs (
            lib.concatMap (
              out: map (idx: mkWorkspace out idx) (lib.range 1 4)
            )
            outputNames
          );
        in
          if outputNames == []
          then fallbackWorkspaces
          else outputWorkspaces;

        # Built from niri-settings.json (the single source of truth). Each output:
        #   { mode; x; y; scale; transform?; enabled? }
        outputs = lib.mapAttrs (
          _name: o:
            {
              mode = o.mode;
              position = _: {
                props = {
                  x = o.x;
                  y = o.y;
                };
              };
              scale = o.scale;
              # Both panels support VRR. on-demand: only windows that ask for
              # it (the game rule in window-rules) get it, so the desktop never
              # flickers at the panel's VRR floor.
              variable-refresh-rate = _: {props.on-demand = true;};
            }
            // (lib.optionalAttrs ((o.transform or "normal") != "normal") {transform = o.transform;})
            // (lib.optionalAttrs (! (o.enabled or true)) {off = _: {};})
        ) (ns.outputs or {});

        # Satellite only mirrors the first wl_seat. Given the agent seat too,
        # Xwayland would put the X cursor and the clipboard on it, so X11 apps
        # had no cursor under your pointer and no clipboard.
        xwayland-satellite.path = lib.getExe (pkgs.xwayland-satellite.overrideAttrs (old: {
          patches = (old.patches or []) ++ [./xwayland-satellite-first-seat.patch];
        }));

        spawn-sh-at-startup = [
          "sleep 1 && ${pkgs.mpv}/bin/mpv --no-video --no-terminal --volume=50 --ao=pipewire ${../../sounds/startup.mp3}"
        ];
      };

      # yami's niri part (look, keys, window rules, colours, screens), which
      # yami-shell writes on every start. niri runs this store config, not
      # ~/.config/niri/config.kdl, so it is included here, after the settings
      # above, so yami wins. The shell itself is yami-shell.service
      # (nixos/desktop/yami.nix), which quits the one this file also spawns.
      extraSettings = [{include = [{optional = true;} "~/.config/yami/niri/yami.kdl"];}];
    };
  };
}
