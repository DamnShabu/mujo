{...}: {
  # mujo-sentry (./sentry.py): while the screen is locked with the data key in
  # RAM, suspicious input scores hits (machine-speed typing, a mouse jiggler,
  # wrong passwords at the lock screen or a text console, a new input device plugged in); at the threshold the key is wiped
  # (data-sleep.nix), and after 10 minutes locked the machine suspends, which
  # wipes it too. Never a power-off: a new or broken keyboard costs at most
  # one password. Self-check: python3 nixos/security/sentry/check.py
  flake.nixosModules.security-sentry = {
    config,
    pkgs,
    ...
  }: let
    uid = toString config.users.users.${config.persistence.user}.uid;
    sentry = pkgs.writers.writePython3Bin "mujo-sentry" {
      libraries = [pkgs.python3Packages.evdev];
      flakeIgnore = ["E501"];
    } (builtins.readFile ./sentry.py);
  in {
    systemd.services.mujo-sentry = {
      description = "score hits against the locked session, wipe the data key at the threshold";
      wantedBy = ["multi-user.target"];
      path = [pkgs.systemd];
      serviceConfig = {
        ExecStart = "${sentry}/bin/mujo-sentry ${uid}";
        Restart = "always";
        RestartSec = 2;
        # reads input timing, starts units; nothing else
        DeviceAllow = ["char-input r"];
        DevicePolicy = "closed";
        PrivateNetwork = true;
        ProtectSystem = "strict";
        PrivateTmp = true;
        NoNewPrivileges = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        # into /run/user/<uid> (0700) for the lock flag
        CapabilityBoundingSet = ["CAP_DAC_READ_SEARCH"];
        AmbientCapabilities = ["CAP_DAC_READ_SEARCH"];
        SystemCallArchitectures = "native";
        # the journal it follows for wrong passwords
        SupplementaryGroups = ["systemd-journal"];
      };
    };
  };
}
