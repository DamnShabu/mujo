{self, ...}: {
  # Minecraft servers in rootless podman, one container per folder under
  # ~/Documents/Servers, published through a playit.gg tunnel (players join
  # on playit's own address, so there is no DNS to run here).
  #
  #   mujo-mc                                          # gum TUI to manage servers & playit
  #   systemctl --user start minecraft@forge-1.20.1    # also starts playit
  #   journalctl --user -fu minecraft@forge-1.20.1     # console output
  #
  # Started by hand, never at login: the folders are on the encrypted data
  # volume (security/data-lock/data-lock.nix), closed until the lock screen opens it.
  # Each server listens on its own server-port (server.properties) in the
  # pod "mc", which it shares with playit; a playit tunnel points at
  # 127.0.0.1:<that port>, the pod's own loopback. Not --network host: a
  # modded server facing the internet then reached every 127.0.0.1 service
  # of the host (adb, OpenRGB). --no-map-gw: nor through
  # pasta's gateway address.
  flake.nixosModules.minecraft = {
    lib,
    config,
    pkgs,
    ...
  }: let
    podman = "${config.virtualisation.podman.package}/bin/podman";
    # ponytail: runs the first `java` line of the folder's run.sh with exec,
    # so podman's SIGTERM reaches the server (which saves the world) rather
    # than the shell. Fits Forge/NeoForge run.sh; a bare server.jar needs its
    # own line here.
    start = pkgs.writeText "minecraft-start" ''
      set -- nogui
      eval "exec $(grep -m1 '^java' run.sh)"
    '';
    # The ports LAN players use, published by the pod (pods publish, not
    # their containers). --userns keep-id on the pod: files stay the user's.
    ports = [25565 25566];
    pod = pkgs.writeShellScript "mc-pod" ''
      ${podman} pod exists mc || ${podman} pod create --name mc --userns keep-id \
        --network pasta:--no-map-gw ${toString (map (p: "-p ${toString p}:${toString p}") ports)}
    '';
    # Gone with its last container. Never `pod rm` a busy pod: it stops the
    # infra container anyway, and the survivors keep a dead netns (no ports).
    podDone = "-${pkgs.writeShellScript "mc-pod-done" ''
      ${podman} ps --filter pod=mc --format '{{.IsInfra}}' | grep -q false || ${podman} pod rm -f mc
    ''}";
    run = "${podman} run --rm --replace --pod mc --cap-drop=all --security-opt no-new-privileges";
    # Pinned by digest: a tag is whatever the registry serves today.
    # Update: podman pull <image>:<tag>, then podman images --digests.
    temurin = "docker.io/library/eclipse-temurin:17-jre@sha256:541b08fc7f494edf14e436ff6bfb55767e4a115c87bfc547b8c5de957b58737f";
    playit = "ghcr.io/playit-cloud/playit-agent:2.0@sha256:29862011f13e6e30c20829261eb52aa9b334598892f1cf2be0790680691b90fd";
    mujo-mc = pkgs.writeShellApplication {
      name = "mujo-mc";
      runtimeInputs = with pkgs; [
        gum
        mcrcon
        util-linux
        config.virtualisation.podman.package
        coreutils
        gnugrep
        gnused
        gawk
        systemd
        curl
        jq
        xdg-utils
      ];
      runtimeEnv = {
        MUJO_MC_PORTS = pkgs.lib.concatMapStringsSep " " toString ports;
        MUJO_BG = self.theme.base00;
        MUJO_MUTED = self.theme.base03;
        MUJO_FG = self.theme.base05;
        MUJO_RED = self.theme.base08;
        MUJO_YELLOW = self.theme.base0A;
        MUJO_GREEN = self.theme.base0B;
        MUJO_CYAN = self.theme.base0C;
        MUJO_ACCENT = self.theme.base0D;
      };
      meta.mainProgram = "mujo-mc";
      text = builtins.readFile ./mujo-mc.sh;
    };
  in {
    config = lib.mkIf config.mujo.features.minecraft.enable {
      environment.systemPackages = [mujo-mc];
      systemd.user.services."minecraft@" = {
        description = "Minecraft server %i";
        # newuidmap/newgidmap for rootless podman.
        path = ["/run/wrappers"];
        wants = ["playit.service"];
        after = ["playit.service"];
        unitConfig.ConditionPathExists = "%h/Documents/Servers/%i/run.sh";
        serviceConfig = {
          # Java 17 for Forge 1.20.1.
          ExecStartPre = pod;
          ExecStart = "${run} --name mc-%i -v %h/Documents/Servers/%i:/srv -v ${start}:/start.sh:ro -w /srv ${temurin} bash /start.sh";
          ExecStop = "${podman} stop -t 90 mc-%i";
          ExecStopPost = podDone;
          # The first start pulls the image.
          TimeoutStartSec = "5min";
          TimeoutStopSec = "2min";
          Restart = "on-failure";
          RestartSec = 10;
        };
      };

      # The agent's secret key (playit.gg → Agents → add a Docker agent) goes
      # in ~/.config/playit/secret.
      systemd.user.services.playit = {
        description = "playit.gg tunnel agent";
        path = ["/run/wrappers"];
        unitConfig.ConditionPathExists = "%h/.config/playit/secret";
        serviceConfig = {
          ExecStartPre = pod;
          ExecStart = "${run} --name playit -e SECRET_KEY_FILE=/secret -v %h/.config/playit/secret:/secret:ro ${playit} --socket-path /tmp/playitd.sock";
          # ^ playitd 2.x defaults its IPC socket to a root-owned dir; keep-id runs it as the user.
          ExecStop = "${podman} stop playit";
          ExecStopPost = podDone;
          TimeoutStartSec = "5min";
          Restart = "on-failure";
          RestartSec = 10;
        };
      };

      persistence.data.directories = [".config/playit"];

      # LAN players join directly. Wired LAN only.
      networking.firewall.interfaces.eno1.allowedTCPPorts = ports;
    };
  };
}
