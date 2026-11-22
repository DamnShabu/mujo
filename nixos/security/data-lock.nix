{
  # The user's data (persistence.data and .cache) lives on its own LUKS2
  # volume (disko.nix: btrfs_vg/data), which boot never opens. The session
  # starts anyway, with autologin, behind yami's lock screen; its password
  # opens the volume (yami-data-unlock.patch hands it to $YAMI_DATA_UNLOCK).
  # "guest" on that screen goes on without it: the home is the tmpfs one,
  # with the programs, the shell and its look (persistence.plain), no data.
  #
  #   boot ── mujo-data-locked: /run/mujo/data-locked
  #   login ─ mujo-lock-at-start: yami starts locked, wallpaper in place
  #   unlock ─ client ─▶ /run/mujo-unlock.sock (root): cryptsetup open,
  #            mujo-data.target (mounts, then the home binds) ─▶ "ok"
  #          ─ client: keyring, services that started on the empty home
  #
  # The binds are impermanence's own units, kept off local-fs.target.
  flake.nixosModules.security-data-lock = {
    config,
    lib,
    pkgs,
    utils,
    ...
  }: let
    cfg = config.persistence;
    user = cfg.user;
    uid = config.users.users.${user}.uid;
    group = config.users.users.${user}.group;
    home = config.preferences.user.home;
    device = "/dev/btrfs_vg/data";
    stores = ["userdata" "usercache"];
    storeMounts = map (s: "persist-${s}.mount") stores;

    path = e:
      if builtins.isString e
      then e
      else e.directory or e.file;
    dirs = {
      userdata = map path cfg.data.directories;
      usercache = map path cfg.cache.directories;
    };
    # impermanence.nix adds .face and .face.icon to the data files
    files = {
      userdata = map path cfg.data.files ++ [".face" ".face.icon"];
      usercache = map path cfg.cache.files;
    };
    bindUnits = map (d: "${utils.escapeSystemdPath "${home}/${d}"}.mount") (dirs.userdata ++ dirs.usercache);
    fileUnits = lib.concatMap (s: map (f: "persist-${utils.escapeSystemdPath "/persist/${s}${home}/${f}"}.service") files.${s}) stores;
    homeUnits = bindUnits ++ fileUnits;

    # Runs as the user, from the lock screen: the password on stdin, exit 0
    # once the data is open.
    client = pkgs.writers.writePython3 "mujo-data-unlock" {flakeIgnore = ["E501"];} ''
      import json
      import os
      import shutil
      import socket
      import subprocess
      import sys

      pw = sys.stdin.buffer.read(4096)
      s = socket.socket(socket.AF_UNIX)
      s.settimeout(120)
      s.connect("/run/mujo-unlock.sock")
      s.sendall(pw)
      s.shutdown(socket.SHUT_WR)
      if s.makefile("rb").read().strip() != b"ok":
          sys.exit(1)

      # The login keyring has the same password. Its daemon started on the
      # empty keyrings dir (PAM, at login): replace it with one that reads them.
      subprocess.run(
          ["${pkgs.systemd}/bin/systemd-run", "--user", "--scope", "--collect", "--quiet",
           "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon", "--replace", "--unlock", "--components=pkcs11,secrets"],
          input=pw, stdout=subprocess.DEVNULL)
      # What already read the empty home at login.
      subprocess.run(
          ["${pkgs.systemd}/bin/systemctl", "--user", "try-restart",
           "wireplumber.service", "xdg-permission-store.service", "xdg-desktop-portal.service",
           "dconf.service", "gvfs-metadata.service", "tryx-panel.service",
           "app-org.kde.kdeconnect.daemon@autostart.service"])

      # The wallpaper is in the data, so the next boot's lock screen has
      # only this unencrypted copy of it (mujo-lock-at-start).
      try:
          with open(os.path.expanduser("~/.config/yami/shell.json")) as f:
              wall = json.load(f).get("wallpaper", "")
          if wall and os.path.isfile(wall):
              shutil.copyfile(wall, os.path.expanduser("~/.local/state/yami/lock-wallpaper"))
      except (OSError, ValueError):
          pass
    '';
  in {
    environment.sessionVariables.YAMI_DATA_UNLOCK = "${client}";
    # The volume, closed or open, is not a drive for the desktop: yami's
    # automount offered "encrypted drive, enter the password" to a guest,
    # which would have opened it through udisks, around everything here.
    services.udev.extraRules = ''
      ENV{DM_NAME}=="btrfs_vg-data", ENV{UDISKS_IGNORE}="1"
      ENV{DM_NAME}=="data", ENV{UDISKS_IGNORE}="1"
    '';
    boot.kernelModules = ["dm_crypt"];

    # The volume's two subvolumes, where impermanence looks for them. Not in
    # fileSystems: nothing at boot may wait for them.
    systemd.mounts =
      map (s: {
        what = "/dev/mapper/data";
        where = "/persist/${s}";
        type = "btrfs";
        options = "subvol=${s},noatime,compress=zstd:1";
      })
      stores;

    # impermanence puts the home binds and files on local-fs.target; here
    # they wait for the unlock. Each bind requires its source's mount.
    systemd.units = lib.genAttrs homeUnits (_: {wantedBy = lib.mkForce [];});

    systemd.targets.mujo-data = {
      description = "the encrypted user data, open and in place";
      wants = storeMounts ++ ["mujo-data-dirs.service"] ++ homeUnits;
      after = storeMounts ++ ["mujo-data-dirs.service"] ++ homeUnits;
    };

    # What impermanence's activation creates at boot, created on the volume
    # (a fresh one is empty; the boot-time copies land under its mountpoint).
    systemd.services.mujo-data-dirs = {
      description = "create the persisted home directories on the data volume";
      requires = storeMounts;
      after = storeMounts;
      before = homeUnits;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = lib.concatMapStrings (s: ''
        install -d -o ${user} -g ${group} -m 700 /persist/${s}${home}
        ${pkgs.util-linux}/bin/runuser -u ${user} -- mkdir -p -- ${lib.escapeShellArgs (map (d: "/persist/${s}${home}/${d}") dirs.${s})}
      '') (lib.filter (s: dirs.${s} != []) stores);
    };

    # The lock screen's cue. A service, not tmpfiles: a switch re-runs
    # tmpfiles and would raise it again after the unlock.
    systemd.services.mujo-data-locked = {
      description = "mark the user data as still encrypted";
      wantedBy = ["multi-user.target"];
      before = ["display-manager.service"];
      unitConfig.ConditionPathIsMountPoint = "!/persist/userdata";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = "mkdir -p /run/mujo && touch /run/mujo/data-locked";
    };

    # The opening half, as root. Only the user can connect.
    systemd.sockets.mujo-data-unlock = {
      wantedBy = ["sockets.target"];
      socketConfig = {
        ListenStream = "/run/mujo-unlock.sock";
        SocketUser = user;
        SocketMode = "0600";
        Accept = true;
        MaxConnections = 1;
      };
    };
    systemd.services."mujo-data-unlock@" = {
      description = "open the encrypted user data";
      path = [pkgs.cryptsetup pkgs.util-linux];
      serviceConfig = {
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
      };
      script = ''
        pw=$(head -c 4096)
        # after a logout's close (mujo-data-close), never during it
        mkdir -p /run/mujo
        exec 9>/run/mujo/lock
        flock 9
        if ! mountpoint -q /persist/userdata; then
          if [ -e /dev/mapper/data ]; then
            # Open from an earlier try whose mounts failed: the lock screen
            # still needs the password checked.
            printf %s "$pw" | cryptsetup open --test-passphrase --key-file=- ${device}
          else
            # --disable-keyring: the key in the dm table, where passwd's
            # rule below finds it (root only, like the keyring)
            printf %s "$pw" | cryptsetup open --allow-discards --disable-keyring --key-file=- ${device} data
          fi
          systemctl start mujo-data.target
        fi
        rm -f /run/mujo/data-locked /run/mujo/guest-session
        echo ok
      '';
    };

    # Logout closes the data again: the login screen is then where a boot
    # would be, password or guest. user@ stops once the last session is gone
    # (at once: UserStopDelaySec=0); this stops after it (ordered before it,
    # part of it), ends what the session left running, and closes the volume.
    # The flag goes up first: a login meanwhile waits on the lock above, and
    # comes in to the data reopened.
    services.logind.settings.Login.UserStopDelaySec = 0;
    systemd.services.mujo-data-close = {
      description = "close the encrypted user data when the user logs out";
      wantedBy = ["user@${toString uid}.service"];
      partOf = ["user@${toString uid}.service"];
      before = ["user@${toString uid}.service"];
      path = [pkgs.cryptsetup pkgs.procps pkgs.util-linux pkgs.systemd];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.coreutils}/bin/true";
        ExecStop = pkgs.writeShellScript "mujo-data-close" ''
          mkdir -p /run/mujo
          exec 9>/run/mujo/lock
          flock 9
          rm -f /run/mujo/guest-session
          touch /run/mujo/data-locked
          [ -e /dev/mapper/data ] || exit 0
          pkill -KILL -u ${user} || true
          for _ in $(seq 50); do pgrep -u ${user} >/dev/null || break; sleep 0.1; done
          if systemctl stop mujo-data.target ${lib.escapeShellArgs (homeUnits ++ storeMounts)} &&
            cryptsetup close data; then
            exit 0
          fi
          # Still open: no guest on top of it.
          echo "data could not be closed; it stays open" >&2
          rm -f /run/mujo/data-locked
          exit 1
        '';
      };
    };

    # Guest from the login screen: yami-greet (yami-greet-guest.patch) asks
    # here for a one-time pass, and greetd's PAM takes it in place
    # of a password. Only the greeter can ask, only while the data is closed,
    # and the pass is good for one login within a minute: the same as the
    # guest a boot's autologin gives.
    systemd.sockets.mujo-guest = {
      wantedBy = ["sockets.target"];
      socketConfig = {
        ListenStream = "/run/mujo-guest.sock";
        SocketGroup = "greeter";
        SocketMode = "0660";
        Accept = true;
        MaxConnections = 1;
      };
    };
    systemd.services."mujo-guest@" = {
      description = "hand the login screen a one-time guest pass";
      path = [pkgs.util-linux];
      serviceConfig = {
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
      };
      script = ''
        mkdir -p /run/mujo
        if [ -e /run/mujo/data-locked ] && ! mountpoint -q /persist/userdata; then
          touch /run/mujo/guest-pass
          echo ok
        fi
      '';
    };
    security.pam.services.greetd.rules.auth.mujo-guest = {
      order = config.security.pam.services.greetd.rules.auth.login.order - 100;
      control = "sufficient";
      modulePath = "${config.security.pam.package}/lib/security/pam_exec.so";
      args = [
        "quiet"
        (toString (pkgs.writeShellScript "mujo-guest-pam" ''
          # pam_exec gives no PATH
          PATH=${lib.makeBinPath [pkgs.coreutils pkgs.util-linux]}
          pass=/run/mujo/guest-pass
          [ "$PAM_USER" = ${user} ] && [ -e $pass ] || exit 1
          age=$(( $(date +%s) - $(stat -c %Y $pass) ))
          rm -f $pass
          [ "$age" -le 60 ] && [ -e /run/mujo/data-locked ] &&
            ! mountpoint -q /persist/userdata || exit 1
          # mujo-lock-at-start: this session starts unlocked
          touch /run/mujo/guest-session
        ''))
      ];
    };

    # The login screen after a logout (yami-greet) takes the same password:
    # when the data is still locked (the session was a guest's), it opens it
    # through the same socket, so the new session starts with the data in
    # place instead of behind the lock screen again. After greetd's "substack
    # login": the password is checked by then (a substack's "sufficient"
    # ends only the substack), and pam_exec reads the one it set. Optional:
    # it never decides the login. Not for autologin: no password there.
    security.pam.services.greetd.rules.auth.mujo-data = {
      order = config.security.pam.services.greetd.rules.auth.login.order + 100;
      control = "optional";
      modulePath = "${config.security.pam.package}/lib/security/pam_exec.so";
      args = [
        "quiet"
        "expose_authtok"
        (toString (pkgs.writeShellScript "mujo-data-unlock-pam" ''
          [ "$PAM_USER" = ${user} ] && [ -e /run/mujo/data-locked ] || exit 0
          # pam_exec ends the password with a NUL
          ${pkgs.coreutils}/bin/tr -d '\0' |
            ${pkgs.socat}/bin/socat -t 120 - UNIX-CONNECT:/run/mujo-unlock.sock |
            ${pkgs.gnugrep}/bin/grep -qx ok
        ''))
      ];
    };

    # The data's password is the login password, always: passwd changes
    # both, and /persist/passwd (hashedPasswordFile), which a boot reads
    # back into the tmpfs /etc/shadow. Only while the data is open: the new
    # key goes in with the volume key from the dm table, the old ones out.
    # unix is required instead of sufficient so the rule after it runs,
    # with the new password pam_unix set.
    security.pam.services.passwd = let
      pamExec = "${config.security.pam.package}/lib/security/pam_exec.so";
      unixOrder = config.security.pam.services.passwd.rules.password.unix.order;
    in {
      enableGnomeKeyring = true;
      rules.password.unix.control = lib.mkForce "required";
      rules.password.mujo-data-open = {
        order = unixOrder - 100;
        control = "requisite";
        modulePath = pamExec;
        # seteuid: as root, not the real uid (passwd is setuid, run by the user)
        args = [
          "stdout"
          "seteuid"
          (toString (pkgs.writeShellScript "mujo-passwd-check" ''
            [ "$PAM_USER" = ${user} ] || exit 0
            [ -e /dev/mapper/data ] && exit 0
            echo "the data is locked: unlock it first, its password changes too"
            exit 1
          ''))
        ];
      };
      rules.password.mujo-data-key = {
        order = unixOrder + 50;
        control = "required";
        modulePath = pamExec;
        args = [
          "stdout"
          "seteuid"
          "expose_authtok"
          (toString (pkgs.writeShellScript "mujo-passwd-sync" ''
            set -eu
            PATH=${lib.makeBinPath [pkgs.coreutils pkgs.cryptsetup pkgs.lvm2 pkgs.jq pkgs.mkpasswd]}
            [ "$PAM_USER" = ${user} ] || exit 0
            # pam_exec ends the password with a NUL
            pw=$(tr -d '\0')
            umask 077
            vk=$(mktemp /run/mujo-vk.XXXXXX)
            trap 'rm -f "$vk"' EXIT
            hex=$(dmsetup table --showkeys data | cut -d' ' -f5)
            case $hex in
              :*) echo "the data was opened with its key in the keyring: log out and in, then run passwd again"; exit 1 ;;
            esac
            printf %s "$hex" | tr a-f A-F | basenc --base16 -d > "$vk"
            old=$(cryptsetup luksDump --dump-json-metadata ${device} | jq -r '.keyslots | keys[]')
            printf %s "$pw" | cryptsetup luksAddKey -q --volume-key-file "$vk" ${device} /dev/stdin
            for k in $old; do cryptsetup luksKillSlot -q ${device} "$k"; done
            printf %s "$pw" | mkpasswd -m yescrypt -s > /persist/passwd.new
            chown 0:0 /persist/passwd.new
            mv /persist/passwd.new /persist/passwd
          ''))
        ];
      };
    };

    # Locked from the first frame: yami locks at start when this file is
    # there (its crash recovery). And its wallpaper, from the copy above, at
    # the path its config names, in the still-empty home.
    systemd.user.services.mujo-lock-at-start = {
      description = "start the shell locked while the data is encrypted";
      wantedBy = ["niri.service"];
      before = ["niri.service"];
      unitConfig = {
        ConditionUser = user;
        ConditionPathExists = "/run/mujo/data-locked";
      };
      path = [pkgs.jq];
      serviceConfig.Type = "oneshot";
      script = ''
        # a guest from the login screen chose already
        [ -e /run/mujo/guest-session ] || : > "$XDG_RUNTIME_DIR/yami-locked"
        wall=$(jq -r '.wallpaper // empty' ~/.config/yami/shell.json 2>/dev/null || true)
        copy=~/.local/state/yami/lock-wallpaper
        case $wall in
          "$HOME"/*)
            if [ -f "$copy" ] && [ ! -e "$wall" ]; then
              mkdir -p "$(dirname "$wall")"
              cp "$copy" "$wall"
            fi
            ;;
        esac
      '';
    };

    assertions = [
      {
        # The names above are derived the way impermanence names its units;
        # a change there would leave the binds on local-fs.target.
        assertion = lib.all (u: config.systemd.units.${u}.text or null != null) homeUnits;
        message = "data-lock.nix: a home bind/file unit is missing: ${toString (lib.filter (u: config.systemd.units.${u}.text or null == null) homeUnits)}";
      }
    ];
  };
}
