{
  inputs,
  self,
  ...
}: {
  # yami (github:Trendorin/yami), a pixel-art shell for niri. Its NixOS module is the system half; the home half (its Home
  # Manager module) is the include of ~/.config/yami/niri/yami.kdl in
  # modules/wrappers/niri/niri.nix: the shell writes that file itself on every
  # start, and it is what starts the shell from then on.
  flake.nixosModules.yami = {
    config,
    pkgs,
    lib,
    ...
  }: let
    shell = "${config.programs.yami.package}/bin/yami-shell";

    # A yami recolouring template (its docs/CONFIG.md, «templates»): the
    # fish prompt and syntax colours from the shell's palette, which the
    # prompt (modules/wrappers/fish.nix) re-reads when this file changes.
    # Written on every theme change and at every shell start (below).
    fishTemplate = pkgs.writeText "yami-template-fish" ''
      # yami-output: ~/.config/fish/yami-colors.fish
      # yami: written by yami recolor from nixos/desktop/yami/yami.nix, do not edit.
      set -g mujo_prompt_color_accent {{accent.strip}}
      set -g mujo_prompt_color_cwd {{bright.strip}}
      set -g mujo_prompt_color_bg {{surface.strip}}
      set -g mujo_prompt_color_text {{text.strip}}
      set -g mujo_prompt_color_error {{color9.strip}}
      set -g mujo_prompt_color_git {{color13.strip}}
      set -g mujo_prompt_color_nix {{color12.strip}}
      set -g fish_color_normal {{text.strip}}
      set -g fish_color_command {{bright.strip}}
      set -g fish_color_keyword {{accent.strip}}
      set -g fish_color_param {{text.strip}}
      set -g fish_color_option {{textDim.strip}}
      set -g fish_color_quote {{color10.strip}}
      set -g fish_color_redirection {{color14.strip}}
      set -g fish_color_end {{accent.strip}}
      set -g fish_color_operator {{accent.strip}}
      set -g fish_color_escape {{color14.strip}}
      set -g fish_color_comment {{textFaint.strip}}
      set -g fish_color_autosuggestion {{textFaint.strip}}
      set -g fish_color_error {{color9.strip}}
      set -g fish_color_valid_path --underline
      set -g fish_color_selection --background={{selection.strip}}
      set -g fish_color_search_match --background={{selection.strip}}
      set -g fish_pager_color_prefix {{bright.strip}} --bold
      set -g fish_pager_color_completion {{text.strip}}
      set -g fish_pager_color_description {{textDim.strip}}
      set -g fish_pager_color_progress {{onAccent.strip}} --background={{accent.strip}}
      set -g fish_pager_color_selected_background --background={{selection.strip}}
    '';
  in {
    imports = [inputs.yami.nixosModules.default];
    # fuzzel (cliphist's picker) draws SVG icons with librsvg, already in the closure, not resvg (-41 MiB)
    nixpkgs.overlays = [
      (_: prev: {
        fuzzel = prev.fuzzel.override {svgBackend = "librsvg";};
        # yami puts xwayland-satellite in PATH; patch it like niri's (modules/wrappers/niri/niri.nix) so it is one package, not two.
        xwayland-satellite = prev.xwayland-satellite.overrideAttrs (old: {
          patches = (old.patches or []) ++ [../../../modules/wrappers/niri/xwayland-satellite-first-seat.patch];
        });
      })
    ];

    programs.yami = {
      enable = true;
      # No qt6ct: no Nix-installed Qt GUI app is left (moonlight is a Flatpak,
      # openrgb runs headless); it kept ~300 MiB of Qt in the closure. adw-gtk3 is in gtk.nix.
      appTheme = false;
      # Its lock screen with a "data locked" mode (yami-data-unlock.patch):
      # while /run/mujo/data-locked exists, the password goes to
      # mujo-data-unlock, which opens the encrypted data, and "guest" logs
      # out straight into the guest account. Otherwise it is yami's lock as before.
      # The login screen's "guest" button logs in the separate guest account
      # (yami-greet-guest.patch; the account is in data-lock.nix).
      package = inputs.yami.packages.${pkgs.stdenv.hostPlatform.system}.yami.override {
        src = pkgs.applyPatches {
          name = "yami-source";
          src = inputs.yami;
          # The dock opened terminal apps in a hardcoded kitty; foot here.
          # yami-games-nix.patch: the shell sees the Nix-installed yami-niri as
          # the fork (it looked only for yami-niri.sh's ~/.local/bin link, so
          # it never wrote allow-tearing), and GameMode gets the game's pid,
          # not xwayland-satellite's (niri reports that one for X11 windows).
          # yami-lock-mods.patch: reset stale modifiers on keyboard enter and
          # log modifier state when lock-screen PAM/unlock check fails.
          # yami-mullvad.patch: native `mullvad` bar module and popup.
          patches = [./yami-data-unlock.patch ./yami-dock-foot.patch ./yami-games-nix.patch ./yami-lock-mods.patch ./yami-mullvad.patch];
        };
        modules =
          lib.getAttrs ["yami-files" "yami-view" "yami-play" "yami-shot"] inputs.yami.inputs
          // {
            yami-greet = pkgs.applyPatches {
              name = "yami-greet-source";
              src = inputs.yami.inputs.yami-greet;
              patches = [./yami-greet-guest.patch ./yami-greet-host.patch];
            };
          };
      };
      # The screen after a logout: greetd's default session, yami-greet in
      # its own niri, the lock screen's face. Boot still autologins
      # (initial_session, desktop.nix). Its look (palette, wallpaper,
      # language, screens) is what this user's shell publishes into
      # /var/lib/yami-greet/look.
      loginScreen = {
        enable = true;
        user = config.preferences.user.name;
      };
      # Its kitty would sit next to our wrapped foot (selfpkgs.terminal).
      apps = false;
    };
    # The login screen's niri gets the session's input and outputs (mouse
    # speed, repeat rate, screen modes and layout): its own config knows only
    # yami's outputs.kdl, which niri-settings.json makes unused here.
    # Included by yami-greet-host.patch.
    environment.etc."yami-greet/host.kdl".text = let
      s = self.packages.${pkgs.stdenv.hostPlatform.system}.niri.configuration.settings;
    in
      inputs.wrapper-modules.lib.toKdl (_: {
        version = 1;
        content =
          [{inherit (s) input;}]
          ++ lib.mapAttrsToList (n: v: {
            output = _: {
              props = [n];
              content = v;
            };
          })
          s.outputs;
      });

    # What `apps` brings that yami-files uses: video thumbnails, bsdtar.
    # Use the closure's ffmpeg instead of ffmpeg-headless.
    environment.systemPackages = [
      (pkgs.ffmpegthumbnailer.override {ffmpeg-headless = pkgs.ffmpeg;})
      pkgs.libarchive
    ];

    # The shell as a user service: upholds= starts it at login
    # and again on every switch if it is not running (a crash, `yami msg
    # quit`). yami.kdl's own spawn-at-startup loop can still start one at
    # login; it is quit first, so this unit owns the one shell there is.
    # `yami restart` execs in place, so it stays this unit's process.
    # Shells started at the same moment all run: yami's second-copy check
    # (ipc.rs serve) is check-then-bind. So the take-over first waits for
    # niri's copy to answer, then quits it (exit 0 ends niri's until-loop).
    systemd.user.services.yami-shell = {
      description = "yami shell";
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      # NixOS gives every unit a PATH of coreutils & co., which hides the
      # session's: no fc-match means no fonts (no text at all), and the apps
      # it launches get that PATH too. Keep the session's (niri imports it).
      environment = {
        PATH = lib.mkForce null;
        # yami's recolor sets GTK 4's look (fonts, cursor, accent, dark) with
        # `gsettings`, which knows no schema here and silently did nothing:
        # libadwaita and the portal kept the dconf defaults of gtk.nix.
        # Added to the schema search, not instead of it.
        GSETTINGS_SCHEMA_DIR = pkgs.glib.getSchemaPath pkgs.gsettings-desktop-schemas;
      };
      serviceConfig = {
        ExecStartPre = pkgs.writeShellScript "yami-shell-take-over" ''
          # niri on its locked config (data-lock.nix) starts no copy: the
          # lock screen goes up now, not after the wait below.
          [ -e "$XDG_RUNTIME_DIR/mujo-niri-locked" ] && exit 0
          # niri starts its copy only when it starts: older than 10 s, there is none to wait for.
          age=$(${pkgs.procps}/bin/ps -o etimes= -p "$(${pkgs.systemd}/bin/systemctl --user show -p MainPID --value niri.service)" 2>/dev/null)
          if [ "''${age:-0}" -lt 10 ] 2>/dev/null; then
            for _ in $(seq 50); do ${shell} msg ping >/dev/null 2>&1 && break; sleep 0.1; done
          fi
          ${shell} msg quit >/dev/null 2>&1 || exit 0
          for _ in $(seq 50); do ${shell} msg ping >/dev/null 2>&1 || exit 0; sleep 0.1; done
        '';
        ExecStart = "${shell} run";
        # The shell publishes the login screen's look only when a setting
        # changes; publish it at every start too, so it is never stale.
        # Templates (fishTemplate) write into ~/.config, which is tmpfs: a
        # theme change is rare, so write them at every start as well.
        ExecStartPost = ["-${shell} login sync" "-${shell} recolor --templates"];
        Restart = "on-failure";
        RestartSec = 1;
        # Apps the shell launches are its children, in this unit's cgroup.
        # The default (control-group) would kill them all on every restart,
        # which userActivationScripts.yamiShell below does after a switch.
        KillMode = "process";
      };
    };
    # The package's XDG autostart entry starts a third shell: yami reads
    # ~/.config/niri/config.kdl to see whether niri starts it, and niri
    # runs a store config here, so it never does.
    systemd.user.units."app-yami\\x2dshell@autostart.service".enable = false;
    systemd.user.targets.graphical-session.upholds = ["yami-shell.service" "yami-polkit-reregister.service"];
    # A switch doesn't restart user units: when the shell running is not
    # this generation's binary, restart it.
    system.userActivationScripts.yamiShell = ''
      pid=$(${pkgs.systemd}/bin/systemctl --user show -p MainPID --value yami-shell.service 2>/dev/null)
      if [ -n "$pid" ] && [ "$pid" != 0 ] && [ "$(readlink /proc/$pid/exe)" != "${shell}" ]; then
        ${pkgs.systemd}/bin/systemctl --user restart yami-shell.service || true
      fi
    '';

    # No restart of the shell after a wake: with the data suspended
    # (data-sleep.nix) the new shell blocked on the encrypted home and niri
    # was left with a dead lock nobody could type into. Stale input state
    # after a wake is handled in the lock field (yami-lock-mods.patch).

    # The shell is the polkit agent; only one agent can register.
    security.soteria.enable = lib.mkForce false;
    # The shell's yami-agents is that agent, but it registers with
    # polkitd only once, at start: when polkitd restarts (a switch that
    # touches it) pkexec has no agent to ask until the next login. Each new
    # owner of polkit's bus name gets the agent re-execed (--reload), which
    # registers it again. A user activation script can't do this: a switch
    # runs those before it restarts system units.
    systemd.user.services.yami-polkit-reregister = {
      description = "re-register yami's polkit agent when polkitd restarts";
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      # With no agent running, --reload starts one, which inherits this
      # unit's PATH: as with yami-shell, no fc-match means a password window
      # with no text. Keep the session's.
      environment.PATH = lib.mkForce null;
      serviceConfig = {
        ExecStart = pkgs.writeShellScript "yami-polkit-reregister" ''
          ${pkgs.glib}/bin/gdbus monitor --system --dest org.freedesktop.PolicyKit1 |
            while read -r line; do
              case $line in
                *" is owned by "*) ${config.programs.yami.package}/bin/yami-agents --reload || true ;;
              esac
            done
        '';
        Restart = "always";
        RestartSec = 5;
      };
    };

    # The login screen's look and its memory (last user). System state, as
    # the login screen runs before anyone's data is open.
    persistence.directories = ["/var/lib/yami-greet"];

    # foot refuses a config whose include is missing: empty until yami's
    # first recolor fills it.
    systemd.user.tmpfiles.rules = [
      "f %h/.config/foot/yami-colors.ini 0644 - - -"
      "d %h/.config/yami/templates 0755 - - -"
      "L+ %h/.config/yami/templates/fish - - - - ${fishTemplate}"
    ];

    # Unencrypted (persistence.plain): the lock screen that unlocks the data
    # is this shell, and it should look like itself before the unlock too.
    persistence.plain.directories = [
      ".config/yami"
      ".local/state/yami"
      ".local/share/yami"
      # yami's cursor theme, named in yami/niri/cursor.kdl. Lost at boot,
      # niri falls back, and yami writes it again under the same name,
      # which niri doesn't reload on.
      ".local/share/icons"
      # yami-colors.ini, which foot includes (modules/wrappers/foot.nix):
      # yami writes it only on a theme change, not at start.
      ".config/foot"
      # btop's yami theme and its color_theme line, also written only on a
      # theme change.
      ".config/btop"
      ".cache/yami"
    ];
  };
}
