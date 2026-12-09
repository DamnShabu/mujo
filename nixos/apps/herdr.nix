# herdr: terminal multiplexer for coding agents. pi's subagents split herdr
# panes when pi runs inside one (patch in pi.nix), and pi reports its
# working/idle state to herdr's sidebar (herdr's own pi integration, also in
# pi.nix). `herdr-new` (Mod+Shift+A, modules/wrappers/niri/niri.nix) opens a new
# herdr workspace in ~ with a plain shell.
{self, ...}: {
  flake.nixosModules.herdr = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # Read-only and outside ~/.config/herdr, which is bound only once the data
    # volume opens. Colours follow the terminal's, which yami themes.
    # Settings changed in herdr's own UI therefore do not persist.
    herdrConfig = (pkgs.formats.toml {}).generate "herdr-config.toml" {
      onboarding = false;
      # Named colours are ANSI slots, so they follow yami too. The defaults
      # paint the active row bright0 and the tab blue: solid slabs on glass.
      theme = {
        name = "terminal";
        custom = {
          accent = "cyan";
          active_row_bg = "black";
          selection_bg = "black";
        };
      };
      ui = {
        sidebar_width = 22;
        sidebar_min_width = 16;
        # One tab is the norm here; the row only showed a blue "1" and "+".
        hide_tab_bar_when_single_tab = true;
        sidebar = {
          # One line per agent: "fix-wifi · pi". pi names its own pane after
          # its task (pi-herdr-name.ts); until then the row is just "pi".
          agents.rows = [
            [
              "state_icon"
              "pane"
              {
                token = "agent";
                dim = true;
              }
            ]
          ];
          spaces.rows = [
            ["state_icon" "workspace"]
            [
              {
                token = "branch";
                dim = true;
              }
              "git_status"
            ]
          ];
        };
      };
      # Nix pins the binary; no calls home to herdr.dev.
      update = {
        version_check = false;
        manifest_check = false;
      };
    };

    herdr = pkgs.symlinkJoin {
      name = "herdr";
      paths = [pkgs.herdr];
      nativeBuildInputs = [pkgs.makeWrapper];
      postBuild = ''
        wrapProgram $out/bin/herdr --set-default HERDR_CONFIG_PATH ${herdrConfig}
      '';
    };

    herdr-new = pkgs.writeShellApplication {
      name = "herdr-new";
      # The wrapped foot (modules/wrappers/foot.nix): yami's font, padding and
      # glass. pkgs.foot here also came first on the PATH of everything
      # started inside herdr, so pi's `foot` was the bare one too.
      runtimeInputs = [herdr self.packages.${pkgs.stdenv.hostPlatform.system}.terminal pkgs.util-linux];
      text = ''
        # Start the server detached, so closing the window only detaches.
        if ! herdr workspace list >/dev/null 2>&1; then
          setsid -f herdr server >/dev/null 2>&1 </dev/null
          for _ in $(seq 50); do
            herdr workspace list >/dev/null 2>&1 && break
            sleep 0.1
          done
        fi

        herdr workspace create --cwd "$HOME" --focus >/dev/null
        cd "$HOME"
        exec foot herdr
      '';
    };
  in {
    config = lib.mkIf config.mujo.features.agents.enable {
      environment.systemPackages = [herdr herdr-new];

      # Session layouts, per-session sockets and logs.
      persistence.data.directories = [".config/herdr"];
    };
  };
}
