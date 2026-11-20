{inputs, ...}: {
  # yami (github:Trendorin/yami), a pixel-art shell for niri, in place of DMS
  # for now. Its NixOS module is the system half; the home half (its Home
  # Manager module) is the include of ~/.config/yami/niri/yami.kdl in
  # modules/wrappers/niri.nix: the shell writes that file itself on every
  # start, and it is what starts the shell from then on.
  flake.nixosModules.yami = {
    config,
    pkgs,
    lib,
    ...
  }: let
    shell = "${config.programs.yami.package}/bin/yami-shell";
  in {
    imports = [inputs.yami.nixosModules.default];

    programs.yami = {
      enable = true;
      # SDDM (thyx) with autologin stays the display manager.
      loginScreen.enable = false;
      # Its kitty would collide with our wrapped one (selfpkgs.terminal).
      apps = false;
    };
    # What `apps` brings that yami-files uses: video thumbnails, bsdtar.
    environment.systemPackages = [pkgs.ffmpegthumbnailer pkgs.libarchive];

    # The shell as a user service, as DMS was: upholds= starts it at login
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
      environment.PATH = lib.mkForce null;
      serviceConfig = {
        ExecStartPre = pkgs.writeShellScript "yami-shell-take-over" ''
          # ponytail: fixed 5s wait for niri's copy, also paid on a restart
          # with no shell running (crash, `yami msg quit`).
          for _ in $(seq 50); do ${shell} msg ping >/dev/null 2>&1 && break; sleep 0.1; done
          ${shell} msg quit >/dev/null 2>&1 || exit 0
          for _ in $(seq 50); do ${shell} msg ping >/dev/null 2>&1 || exit 0; sleep 0.1; done
        '';
        ExecStart = "${shell} run";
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

    persistence.data.directories = [
      ".config/yami"
      ".local/state/yami"
      ".local/share/yami"
      # yami's cursor theme, named in yami/niri/cursor.kdl. Lost at boot,
      # niri falls back, and yami writes it again under the same name,
      # which niri doesn't reload on.
      ".local/share/icons"
      # yami-colors.conf, which kitty includes (modules/wrappers/kitty.nix):
      # yami writes it only on a theme change, not at start.
      ".config/kitty"
    ];
    persistence.cache.directories = [".cache/yami"];
  };
}
