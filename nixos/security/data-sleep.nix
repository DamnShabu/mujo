{...}: {
  # Suspend with the data key out of RAM. Before the machine sleeps, the
  # user's programs are frozen and their memory pushed to a swapfile on the
  # encrypted data volume, the page cache is dropped, and the volume is
  # luksSuspend-ed: dm-crypt wipes its key. On wake the lock screen's
  # password goes to mujo-data-unlock (data-lock.nix) as at boot, which
  # luksResume-s and starts mujo-data-wake (thaw, swap back).
  #
  # What stays in RAM: the kernel, system services, and the session's own
  # lock screen (niri, yami, the user's dbus; gvfs, whose FUSE mount in
  # /run/user hung anything that looked at it): they must run before the
  # password, so nothing of theirs may wait on the suspended volume. Their
  # memory.swap.max is 0 for the duration, so none of it lands on that swap.
  # Also GPU buffers amdgpu copies to RAM for S3 (window contents).
  #
  # zram is the only other swap (disko.nix: the disk swap partition is
  # unused) and lives in RAM: it is emptied for the duration.
  flake.nixosModules.security-data-sleep = {
    config,
    lib,
    pkgs,
    ...
  }: let
    user = config.persistence.user;
    uid = toString config.users.users.${user}.uid;
    swapfile = "/persist/usercache/swapfile";
    state = "/run/mujo-priv/sleep";
    ucg = "/sys/fs/cgroup/user.slice/user-${uid}.slice";
    # The lock screen and what it needs before the password.
    exempt = "/(init\\.scope|session-[0-9]+\\.scope|niri\\.service|yami-shell\\.service|dbus-broker\\.service|dbus\\.service|gvfs-daemon\\.service)$";
    home = config.preferences.user.home;
    tools = [pkgs.coreutils pkgs.findutils pkgs.gnugrep pkgs.procps pkgs.util-linux pkgs.cryptsetup pkgs.lvm2 pkgs.systemd pkgs.jq];

    wake = pkgs.writeShellScript "mujo-data-wake" ''
      PATH=${lib.makeBinPath tools}
      if [ -e ${state} ]; then
        while read -r what cg val; do
          case $what in
            freeze) echo 0 > "$cg/cgroup.freeze" ;;
            swapmax) echo "$val" > "$cg/memory.swap.max" ;;
          esac 2>/dev/null || true
        done < ${state}
        rm -f ${state}
      fi
      systemctl unmask --runtime --quiet dev-zram0.swap
      systemctl start dev-zram0.swap || true
      # Back into RAM: a later sleep must not find system pages on it.
      if grep -q "^${swapfile} " /proc/swaps; then swapoff ${swapfile}; fi
    '';

    sleep = pkgs.writeShellScript "mujo-data-sleep" ''
      PATH=${lib.makeBinPath tools}
      [ -e /dev/mapper/data ] || exit 0
      dmsetup info data | grep -q SUSPENDED && exit 0
      # Without the lock screen up nobody could type the password on wake,
      # and the frozen programs would stay frozen: sleep with the key then.
      if [ ! -e /run/user/${uid}/yami-locked ]; then
        echo "screen not locked: suspending with the data key in RAM" >&2
        exit 0
      fi
      [ -e ${swapfile} ] || { echo "no ${swapfile}: suspending with the data key in RAM" >&2; exit 0; }
      install -d -m 700 /run/mujo-priv
      # The unlock helper's lock, held to the end: a password typed while
      # this runs (it can take seconds) waits, then resumes the volume. And
      # the flag up now, so the lock screen sends it there and not to PAM:
      # a PAM unlock meanwhile left the screen open on frozen programs.
      exec 9>/run/mujo-priv/lock
      flock 9
      mkdir -p /run/mujo
      touch /run/mujo/data-locked
      : > ${state}
      fail() { echo "$1: waking the session, data key stays in RAM" >&2; rm -f /run/mujo/data-locked; ${wake}; exit 0; }

      # Nothing outside the user's programs may swap from here on.
      leaves=$(find ${ucg} -mindepth 1 -type d -links 2)
      for cg in $(find /sys/fs/cgroup -mindepth 1 -maxdepth 1 -type d ! -name user.slice) \
                $(find /sys/fs/cgroup/user.slice -mindepth 1 -maxdepth 1 -type d ! -name user-${uid}.slice) \
                $(printf '%s\n' "$leaves" | grep -E '${exempt}'); do
        [ -e "$cg/memory.swap.max" ] || continue
        echo "swapmax $cg $(cat "$cg/memory.swap.max")" >> ${state}
        echo 0 > "$cg/memory.swap.max"
      done
      swapon -p 32767 ${swapfile} 2>/dev/null || grep -q "^${swapfile} " /proc/swaps || fail "swapon"
      # swapoff, not a stop of zram-setup: its reset makes udev set it up again
      # masked: systemd activated it again by itself seconds later
      systemctl mask --runtime --quiet dev-zram0.swap
      if grep -q "^/dev/zram0 " /proc/swaps; then swapoff /dev/zram0 || fail "zram off"; fi

      apps=$(printf '%s\n' "$leaves" | grep -Ev '${exempt}' || true)
      for cg in $apps; do
        echo "freeze $cg" >> ${state}
        echo 1 > "$cg/cgroup.freeze" || true
      done
      for cg in $apps; do
        echo "$(cat "$cg/memory.current")" > "$cg/memory.reclaim" 2>/dev/null || true
      done
      # Out and closed: a global reclaim that wrote to the swapfile while
      # the volume is suspended would hang whatever needed the memory.
      for cg in $apps; do
        echo "swapmax $cg $(cat "$cg/memory.swap.max")" >> ${state}
        echo 0 > "$cg/memory.swap.max"
      done
      # mlock-ed secrets cannot swap: the keyring comes back at the unlock.
      pkill -KILL -u ${user} -x gnome-keyring-d || true
      pkill -KILL -u ${user} -x gcr-ssh-agent || true
      left=0
      for cg in $apps; do left=$((left + $(cat "$cg/memory.current" 2>/dev/null || echo 0))); done
      echo "left in RAM from the frozen programs: $((left / 1048576)) MiB" >&2

      sync
      echo 3 > /proc/sys/vm/drop_caches
      # What the lock screen reads after a wake, back in RAM: yami reloads its
      # wallpaper when a monitor comes back (the GPU resets on resume), and a
      # read from the suspended volume left that monitor's lock red. Not
      # secrets: the wallpaper has a plain copy already. Regular files only
      # (shell.json is the user's to write: no FIFO to hang on).
      wall=$(jq -r '.wallpaper // empty' ${home}/.config/yami/shell.json 2>/dev/null || true)
      for f in "$wall" ${home}/.face ${home}/.face.icon; do
        [ -f "$f" ] && timeout 10 cat -- "$f" > /dev/null
      done
      # unlocked before the flag went up: nobody would be asked for the password
      [ -e /run/user/${uid}/yami-locked ] || fail "screen unlocked meanwhile"
      cryptsetup luksSuspend data || fail "luksSuspend"
      echo "data key wiped" >&2
    '';
  in {
    systemd.services.mujo-data-sleep = {
      description = "push the user's memory to the data volume and wipe its key";
      wantedBy = ["sleep.target"];
      before = ["sleep.target"];
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = sleep;
        TimeoutStartSec = 300;
      };
    };
    # A logout while suspended: the session's own programs (niri too) block
    # on the volume as soon as they need a page from it, so it is released
    # first: its I/O fails, the programs thaw and can be ended. Nothing is
    # lost: it was synced before the suspend, and they are being ended anyway.
    # Run by the lock screen's "guest" (data-lock.nix) before it logs out,
    # and as user@ stops.
    systemd.services.mujo-data-drop = {
      description = "release a suspended data volume for the logout";
      unitConfig.DefaultDependencies = false;
      path = tools;
      serviceConfig.Type = "oneshot";
      script = ''
        dmsetup info data 2>/dev/null | grep -q SUSPENDED || exit 0
        dmsetup wipe_table data
        ${wake}
      '';
    };
    systemd.services.mujo-data-wake = {
      description = "thaw the user's programs after the data volume is back";
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = wake;
        TimeoutStartSec = 600;
      };
    };
  };
}
