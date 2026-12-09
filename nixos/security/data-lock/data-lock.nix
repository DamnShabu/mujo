{...}: {
  # The user's data (persistence.data and .cache) lives on its own LUKS2
  # volume (disko.nix: btrfs_vg/data), which boot never opens. The session
  # starts anyway, with autologin, behind yami's lock screen; its password
  # opens the volume (yami-data-unlock.patch hands it to mujo-data-unlock,
  # at a fixed root-owned path).
  # "guest" on that screen logs out and straight into the guest account
  # (below): its own uid, no password, no data, nothing kept.
  #
  #   boot ── mujo-data-locked: /run/mujo/data-locked
  #   login ─ niri with no key bindings until the unlock (niri.service below)
  #         ─ mujo-lock-at-start: yami starts locked, wallpaper in place
  #   unlock ─ client ─▶ /run/mujo-unlock.sock (root): cryptsetup open,
  #            mujo-data.target (mounts, then the home binds) ─▶ "ok"
  #          ─ client: keyring, services that started on the empty home,
  #            niri's full config
  #
  # Nothing of this user's may run before the unlock but what the session
  # starts itself: such a process owns the lock screen (it can restart the
  # shell under its own environment, or put up a lock screen of its own) and
  # so the password. Hence no key bindings until then: autologin shows the
  # desktop for the moment before yami's lock is up (0.3 s here, seconds in
  # the VM), and a keyboard plugged in before boot got a terminal there.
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
    # The Secure Boot signing keys (security/boot.nix) come and go with the
    # data, like the home binds: off the plain disk, where a copy signs any
    # kernel.
    sbctl = config.boot.lanzaboote.enable;
    homeUnits = bindUnits ++ fileUnits ++ lib.optional sbctl "var-lib-sbctl.mount";

    # A login's password to the unlock helper, while the data is locked.
    # Optional: it never decides the login.
    pamDataUnlock = order: {
      inherit order;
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
            ${pkgs.gnugrep}/bin/grep -q '^ok'
        ''))
      ];
    };

    # niri until the unlock: the session's config without its key bindings
    # or yami's include (which brings yami's own). Everything else (screens,
    # input, look) as usual.
    niri = config.programs.niri.package;
    niriLocked =
      (niri.extendModules {
        modules = [
          {
            settings.binds = lib.mkForce {};
            extraSettings = lib.mkForce [];
          }
        ];
      }).config.wrapper;

    # Runs as the user, from the lock screen: the password on stdin, exit 0
    # once the data is open. yami runs it from /run/current-system/sw/bin,
    # never from its environment: one `systemctl --user set-environment`
    # pointed that at a script that kept a copy of the password.
    client = pkgs.writers.writePython3Bin "mujo-data-unlock" {flakeIgnore = ["E501"];} ''
      import os
      import socket
      import subprocess
      import sys

      pw = sys.stdin.buffer.read(4096)
      s = socket.socket(socket.AF_UNIX)
      s.settimeout(120)
      s.connect("/run/mujo-unlock.sock")
      s.sendall(pw)
      s.shutdown(socket.SHUT_WR)
      r = s.makefile("rb").read().split()
      if not r or r[0] != b"ok":
          sys.exit(1)
      resumed = r[1:] == [b"resumed"]

      # The login keyring has the same password. Its daemon started on the
      # empty keyrings dir (PAM, at login): replace it with one that reads them.
      subprocess.run(
          ["${pkgs.systemd}/bin/systemd-run", "--user", "--scope", "--collect", "--quiet",
           "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon", "--replace", "--unlock", "--components=pkcs11,secrets"],
          input=pw, stdout=subprocess.DEVNULL)
      # After a suspend (data-sleep.nix) the rest is already in place.
      if resumed:
          sys.exit(0)
      # What already read the empty home at login.
      subprocess.run(
          ["${pkgs.systemd}/bin/systemctl", "--user", "try-restart",
           "wireplumber.service", "xdg-permission-store.service", "xdg-desktop-portal.service",
           "dconf.service", "gvfs-metadata.service", "tryx-panel.service"])

      # The wallpaper's unencrypted copy, now that the data is readable.
      subprocess.run(["${pkgs.systemd}/bin/systemctl", "--user", "start", "mujo-lock-wallpaper.service"])

      # niri's key bindings, once the lock screen is gone (a clipboard
      # watcher started under it exits at once, and the reload did not take).
      if os.path.exists(os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/nonexistent"), "mujo-niri-locked")):
          subprocess.run(["${pkgs.systemd}/bin/systemd-run", "--user", "--collect", "--quiet",
                          "--unit=mujo-niri-unlocked", "${niriUnlocked}"])
    '';
    # niri's full config, and what yami.kdl starts with niri, which the
    # locked config left out (the shell itself is yami-shell.service).
    # ponytail: yami.kdl's clipboard lines copied here; follow them if yami changes them.
    niriUnlocked = pkgs.writeShellScript "mujo-niri-unlocked" ''
      while [ -e "$XDG_RUNTIME_DIR/yami-locked" ]; do sleep 0.2; done
      ${lib.getExe niri} msg action load-config-file --path ${niri}/niri-config.kdl || exit 1
      rm -f "$XDG_RUNTIME_DIR/mujo-niri-locked"
      for t in text image; do
        ${lib.getExe niri} msg action spawn-sh -- "wl-paste --type $t --watch cliphist store"
      done
    '';
    # The root halves of the unlock and the close: cryptsetup and systemctl
    # only. Mounts are pid 1's (mujo-data.target), so the home stays out of
    # reach; no network; only the capabilities dm-crypt needs.
    # Not PrivateIPC/PrivateDevices: libdevmapper's udev sync uses SysV
    # semaphores, and cryptsetup needs /dev/mapper and the LV.
    helperSandbox = {
      CapabilityBoundingSet = ["CAP_SYS_ADMIN" "CAP_DAC_OVERRIDE" "CAP_IPC_LOCK" "CAP_SYS_RESOURCE" "CAP_MKNOD" "CAP_CHOWN" "CAP_FOWNER"];
      NoNewPrivileges = true;
      # Not read-only: that remounts /home's binds, and hangs while the
      # volume under them is suspended (data-sleep.nix).
      ProtectHome = true;
      PrivateTmp = true;
      IPAddressDeny = "any";
      RestrictAddressFamilies = ["AF_UNIX" "AF_NETLINK"];
      ProtectKernelTunables = true;
      ProtectKernelLogs = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      SystemCallArchitectures = "native";
    };
  in {
    imports = [./_guest.nix ./_passwd.nix ./_lock-wallpaper.nix];

    environment.systemPackages = [client];

    # Until the unlock, niri runs the config with no key bindings. The
    # marker tells the unlock (and yami-shell's take-over) that it did.
    systemd.user.services.niri = {
      overrideStrategy = "asDropin";
      # the journal's name for it, not the start script's
      serviceConfig.SyslogIdentifier = "niri";
      # niri's xwayland-satellite logs every X property change at debug, hardcoded
      # (~40k lines/h); it filled the 200M journal and evicted each boot's start.
      serviceConfig.LogLevelMax = "info";
      serviceConfig.ExecStart = [
        ""
        (pkgs.writeShellScript "niri-session-start" ''
          marker=$XDG_RUNTIME_DIR/mujo-niri-locked
          if [ "$USER" = ${lib.escapeShellArg user} ] && [ -e /run/mujo/data-locked ]; then
            : > "$marker"
            exec ${lib.getExe niri} --session --config ${niriLocked}/niri-config.kdl
          fi
          rm -f "$marker"
          exec ${lib.getExe niri} --session
        '')
      ];
    };
    # The volume, closed or open, is not a drive for the desktop: yami's
    # automount offered "encrypted drive, enter the password" to a guest,
    # which would have opened it through udisks, around everything here.
    services.udev.extraRules = ''
      ENV{DM_NAME}=="btrfs_vg-data", ENV{UDISKS_IGNORE}="1"
      ENV{DM_NAME}=="data", ENV{UDISKS_IGNORE}="1"
    '';
    # Loaded beside greetd, not in systemd-modules-load: dm_crypt pulls in
    # trusted/encrypted-keys (TPM probe), ~0.28 s that all of sysinit waited for.
    # The unlock would also autoload it (dm's request_module).
    systemd.services.mujo-dm-crypt-load = {
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.kmod}/bin/modprobe dm_crypt";
      };
    };

    # The volume's two subvolumes, where impermanence looks for them. Not in
    # fileSystems: nothing at boot may wait for them.
    systemd.mounts =
      map (s: {
        what = "/dev/mapper/data";
        where = "/persist/${s}";
        type = "btrfs";
        options = "subvol=${s},noatime,compress=zstd:1";
      })
      stores
      ++ lib.optional sbctl {
        what = "/persist/userdata/sbctl";
        where = "/var/lib/sbctl";
        options = "bind";
        requires = ["persist-userdata.mount" "mujo-data-dirs.service"];
        after = ["persist-userdata.mount" "mujo-data-dirs.service"];
      };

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
      before = homeUnits ++ ["shutdown.target"];
      conflicts = ["shutdown.target"];
      # Not after sysinit.target: the binds it precedes are (implicitly)
      # before local-fs.target, which sysinit waits for: a cycle a switch
      # that adds a data directory trips over.
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [pkgs.btrfs-progs];
      script =
        lib.optionalString sbctl "install -d -m 700 /persist/userdata/sbctl\n"
        # data-sleep.nix: room for all of RAM, on the encrypted volume (at
        # most half its free space: a small disk, the VM's, still gets one)
        + ''
          if [ ! -e /persist/usercache/swapfile ]; then
            mem=$(sed -n 's/^MemTotal: *\([0-9]*\).*/\1/p' /proc/meminfo)
            free=$(($(df --output=avail -k /persist/usercache | tail -1) / 2))
            btrfs filesystem mkswapfile --size "$((mem < free ? mem : free))k" /persist/usercache/swapfile
          fi
        ''
        + lib.concatMapStrings (s: ''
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
      path = [pkgs.cryptsetup pkgs.util-linux pkgs.lvm2];
      serviceConfig =
        {
          # MaxConnections=1: a client that never closes its end held the
          # only slot, and the real unlock waited forever. The client gives up
          # at 120 s.
          RuntimeMaxSec = 150;
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
        }
        // helperSandbox;
      script = ''
        pw=$(head -c 4096)
        # after a logout's close (mujo-data-close), never during it
        # Root's own dir: a lock file anyone can open, anyone can flock,
        # and hold a logout's close off forever.
        install -d -m 700 /run/mujo-priv
        exec 9>/run/mujo-priv/lock
        flock 9
        if [ -e /dev/mapper/data ] && dmsetup info data | grep -q SUSPENDED; then
          # Suspended with its key wiped (data-sleep.nix): the password brings it back.
          printf %s "$pw" | cryptsetup luksResume --disable-keyring --key-file=- data
          rm -f /run/mujo/data-locked
          systemctl start --no-block mujo-data-wake.service
          echo ok resumed
          exit 0
        elif [ -e /dev/mapper/data ]; then
          # Already open (an earlier try whose mounts failed, or a lock
          # state out of step): the password is still checked. "ok" without
          # it unlocked the screen for any password.
          printf %s "$pw" | cryptsetup open --test-passphrase --key-file=- ${device}
        else
          # --disable-keyring: the key in the dm table, where passwd's
          # rule below finds it (root only, like the keyring)
          printf %s "$pw" | cryptsetup open --allow-discards --disable-keyring --key-file=- ${device} data
        fi
        mountpoint -q /persist/userdata || systemctl start mujo-data.target
        rm -f /run/mujo/data-locked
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
      # A switch stops changed units: that ran ExecStop, which killed the
      # session and closed the data mid-rebuild. The new unit file still
      # takes over (daemon-reload), so the next logout runs the new script.
      restartIfChanged = false;
      path = [pkgs.cryptsetup pkgs.procps pkgs.util-linux pkgs.systemd pkgs.lvm2];
      serviceConfig =
        helperSandbox
        // {
          Type = "oneshot";
          RemainAfterExit = true;
          # swapoff and the close must not be cut by the 10 s default (system-preferences.nix)
          TimeoutStopSec = "90s";
          ExecStart = "${pkgs.coreutils}/bin/true";
          # pkill of the user's leftovers
          CapabilityBoundingSet = helperSandbox.CapabilityBoundingSet ++ ["CAP_KILL"];
          ExecStop = pkgs.writeShellScript "mujo-data-close" ''
            mkdir -p /run/mujo
            install -d -m 700 /run/mujo-priv
            exec 9>/run/mujo-priv/lock
            flock 9
            touch /run/mujo/data-locked
            [ -e /dev/mapper/data ] || exit 0
            # The slice, not just the uid: rootless containers run under
            # mapped subuids that pkill -u misses.
            systemctl kill -s KILL user-${toString uid}.slice 2>/dev/null || true
            pkill -KILL -u ${user} || true
            for _ in $(seq 50); do pgrep -u ${user} >/dev/null || break; sleep 0.1; done
            # the swapfile off before the unmount, once its pages' owners are gone (data-sleep.nix)
            systemctl start mujo-data-wake.service || true
            # Shutdown: the mounts' stop jobs are queued after this unit, so
            # waiting on them deadlocked until the 90 s timeout. systemd
            # unmounts them next and systemd-shutdown detaches the dm device.
            [ "$(systemctl is-system-running)" = stopping ] && exit 0
            if systemctl stop mujo-data.target ${lib.escapeShellArgs (homeUnits ++ storeMounts)} &&
              { cryptsetup close data || dmsetup remove data; }; then
              exit 0
            fi
            # Released while suspended (data-sleep.nix: mujo-data-drop): no key,
            # all its I/O fails, but the swapfile pins it until the restart
            # the guest's logout ends in (swapoff needs the fs it made read-only).
            if dmsetup table data 2>/dev/null | grep -q ' error'; then
              echo "data released without its key; it stays mounted until the next boot" >&2
              exit 0
            fi
            # Still open: no guest on top of it.
            echo "data could not be closed; it stays open" >&2
            rm -f /run/mujo/data-locked
            exit 1
          '';
        };
    };

    # A logout while the data is suspended with its key wiped
    # (data-sleep.nix): user@ waited forever for programs frozen with their
    # memory on the volume. This stops before user@ does and releases it.
    systemd.services.mujo-data-unwedge = {
      description = "let a suspended session's programs end at logout";
      wantedBy = ["user@${toString uid}.service"];
      partOf = ["user@${toString uid}.service"];
      after = ["user@${toString uid}.service"];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStopSec = "90s";
        ExecStart = "${pkgs.coreutils}/bin/true";
        ExecStop = "${pkgs.systemd}/bin/systemctl start mujo-data-drop.service";
      };
    };

    # The login screen after a logout (yami-greet) takes the same password:
    # the data is locked again then (a logout closes it), so it opens it
    # through the same socket, so the new session starts with the data in
    # place instead of behind the lock screen again. After greetd's "substack
    # login": the password is checked by then (a substack's "sufficient"
    # ends only the substack), and pam_exec reads the one it set. Optional:
    # it never decides the login. Not for autologin: no password there.
    security.pam.services.greetd.rules.auth.mujo-data = pamDataUnlock (config.security.pam.services.greetd.rules.auth.login.order + 100);
    # The text console too: after a suspend (data-sleep.nix) a login there
    # hung in the shell's start on the locked home. Its password now opens the
    # data first. After unix-early (which reads the password), before unix
    # (sufficient: it ends the stack); the helper checks the password itself.
    security.pam.services.login.rules.auth.mujo-data = pamDataUnlock (config.security.pam.services.login.rules.auth.unix.order - 50);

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
