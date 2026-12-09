# The guest account: login-screen-only, no persistence, wiped (and the machine rebooted) at logout.
# Imported by data-lock.nix.
{
  config,
  pkgs,
  ...
}: let
  user = config.persistence.user;
  inherit (config.users.users.${user}) group;
  home = config.preferences.user.home;
in {
  # The guest: its own account, never this user's. It has no password and
  # can only come in through the login screen (greetd's PAM below; su,
  # sudo and the ttys still ask for the locked one). Not wheel, its own
  # group (this user's umask leaves files readable by "users"), no
  # persistence: the home is on the tmpfs root and wiped at every logout.
  users.groups.guest = {};
  users.users.guest = {
    isNormalUser = true;
    uid = 1001;
    group = "guest";
    description = "Guest";
    hashedPassword = "!";
    inherit (config.users.users.${user}) shell;
    # No subuids: a process under one (unshare, rootless podman) is not
    # "guest" to pkill -u or find -user, and outlived the wipe.
    autoSubUidGidRange = false;
  };
  security.pam.services.greetd.rules.auth.mujo-guest = {
    order = config.security.pam.services.greetd.rules.auth.login.order - 100;
    control = "sufficient";
    modulePath = "${config.security.pam.package}/lib/security/pam_succeed_if.so";
    args = ["quiet" "user" "=" "guest"];
  };
  # One click from the lock screen: its "guest" (yami-data-unlock.patch)
  # asks here, then logs this user out; the login screen
  # (yami-greet-guest.patch) finds the note and starts the guest at once.
  # Only this user can ask; the note is root's, honoured only under a
  # minute old, and the guest's start removes it (mujo-guest-wipe).
  systemd.sockets.mujo-guest-next = {
    wantedBy = ["sockets.target"];
    socketConfig = {
      ListenStream = "/run/mujo-guest-next.sock";
      SocketUser = user;
      SocketMode = "0600";
      Accept = true;
      MaxConnections = 1;
    };
  };
  systemd.services."mujo-guest-next@" = {
    description = "have the login screen start the guest account";
    serviceConfig = {
      StandardInput = "socket";
      StandardOutput = "socket";
      StandardError = "journal";
      RuntimeMaxSec = 10;
      ProtectSystem = "strict";
      ReadWritePaths = ["/run"];
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = ["@system-service" "~@privileged @resources"];
    };
    script = ''
      # a suspended volume first, or the logout hangs on it (data-sleep.nix)
      ${pkgs.systemd}/bin/systemctl start mujo-data-drop.service || true
      mkdir -p /run/mujo
      touch /run/mujo/guest-next
      echo ok
    '';
  };
  # Logout (user@1001 stops once its last session is gone) leaves nothing:
  # what still runs, the home, its files in the shared temp dirs.
  systemd.services.mujo-guest-wipe = {
    description = "wipe the guest account when it logs out";
    wantedBy = ["user@1001.service"];
    partOf = ["user@1001.service"];
    # stops after it: units stop in reverse order
    before = ["user@1001.service"];
    # as mujo-data-close: a switch must not run ExecStop
    restartIfChanged = false;
    path = [pkgs.coreutils pkgs.findutils pkgs.procps];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # the wipe must finish, not be cut by the 10 s default
      TimeoutStopSec = "90s";
      # the lock screen's request, used up
      ExecStart = "${pkgs.coreutils}/bin/rm -f /run/mujo/guest-next";
      ExecStop = pkgs.writeShellScript "mujo-guest-wipe" ''
        systemctl kill -s KILL user-1001.slice 2>/dev/null || true
        pkill -KILL -u guest || true
        for _ in $(seq 50); do pgrep -u guest >/dev/null || break; sleep 0.1; done
        rm -rf --one-file-system /home/guest
        install -d -o guest -g guest -m 700 /home/guest
        find /tmp /var/tmp /dev/shm -xdev -user guest -delete 2>/dev/null || true
        # A fresh boot before the owner types the password: whatever the
        # guest left in RAM (a root exploit included) is gone with the tmpfs
        # root, and the boot chain is measured again. Not when the machine
        # is already going down (this stops then too).
        [ "$(systemctl is-system-running)" = stopping ] || systemctl reboot --no-block
      '';
    };
  };
  # impermanence makes the plain store of this user's home 0755, and the
  # guest could read it there: the thumbnails and wallpaper copy of the
  # encrypted data, yami's settings.
  systemd.tmpfiles.rules = ["z /persist/userplain${home} 0700 ${user} ${group} -"];
}
