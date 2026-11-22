{
  pkgs,
  self,
  lib,
  config,
  ...
}: {
  hardware.cpu.intel.updateMicrocode = true;
  # Only this CPU's microcode (CPUID 0xB0671, Raptor Lake B0: 13th/14th-gen
  # i9/i7 K) in the initrd: 242 KiB instead of every Intel CPU's, 16 MiB per
  # generation on /boot. A CPU with another signature gets no early update;
  # drop this override when swapping to one.
  hardware.cpu.intel.microcodePackage = pkgs.runCommand "microcode-intel-b0671" {} ''
    mkdir $out
    ${pkgs.iucode-tool}/bin/iucode_tool -tr -s 0xb0671 \
      --write-earlyfw=$out/intel-ucode.img ${pkgs.microcode-intel}/intel-ucode.img
  '';
  # The 14900K's two 6.0 GHz cores (cpu8-9, cpu10-11 with their hyperthreads)
  # have degraded: cpu8 miscomputes under stress-ng --verify within seconds
  # (SIGFPE, corrupt zlib data) while cpu2 passes 9 minutes. Cap them at the
  # 5.7 GHz the other P-cores run at. Drop this once the CPU is replaced.
  systemd.tmpfiles.rules = map (c: "w /sys/devices/system/cpu/cpu${toString c}/cpufreq/scaling_max_freq - - - - 5700000") [8 9 10 11];

  services = {
    flatpak.enable = true;
    udisks2.enable = true;
    printing.enable = false;
    upower.enable = true;
    power-profiles-daemon.enable = true;
  };

  # Daemonless container engine: 0 MB idle memory overhead, rootless by default,
  # crun + conmon C-based runtime, with transparent `docker` CLI compatibility.
  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
    defaultNetwork.settings.dns_enabled = true;
  };
  # Rootless API socket ($XDG_RUNTIME_DIR/podman/podman.sock), which Podman
  # Desktop and compose tools connect to.
  systemd.user.sockets.podman.wantedBy = ["sockets.target"];
  # Rootless podman images, containers and volumes.
  persistence.data.directories = [".local/share/containers"];

  # The journal had grown to 3.6 GB: the default cap is 10% of the filesystem,
  # and /var/log lives on a 3.7 TB volume.
  services.journald.settings.Journal.SystemMaxUse = "200M";

  # 5.3s of every boot, spent blocking network-online.target for a desktop that
  # has nothing ordered after it.
  systemd.network.wait-online.enable = false;

  # No location services.
  services.geoclue2.enable = false;

  # Monitor user session slices for runaway memory pressure and kill runaway
  # cgroups before the machine locks up or thrashes swap.
  systemd.oomd = {
    enable = true;
    enableUserSlices = true;
  };

  systemd.user.slices."app.slice" = {
    sliceConfig = {
      ManagedOOMMemoryPressure = "kill";
      ManagedOOMMemoryPressureLimit = "50%";
    };
  };

  # CoolerControl: fan and pump curves. Its root daemon serves the API and the
  # same web UI the Qt GUI wraps on http://localhost:11987 only; the first login
  # forces a change of the default password, so do that before anything else.
  # The daemon by hand rather than programs.coolercontrol, which also installs
  # that GUI: qtwebengine, 425 MiB of the system closure.
  systemd.packages = [pkgs.coolercontrol.coolercontrold];
  systemd.services.coolercontrold = {
    wantedBy = ["multi-user.target"];
    environment.CC_SERVICE_DIR = "/run/systemd/system";
  };
  # AUXTIN4 is an unconnected input that spikes to 127 C, which aborts fan
  # calibration. coolercontrold honours lm-sensors `ignore` (read at startup).
  environment.etc."sensors.d/nct6798.conf".text = ''
    chip "nct6798-*"
      ignore temp7
  '';
  # The board ships the i9-14900K at PL1 = PL2 = 253 W, which holds it at
  # 90-100 C under sustained load no matter what the fans do (they already reach
  # 100% by 70 C). Cap sustained power at Intel's 125 W base; PL2 (253 W, ~2.4 s)
  # still covers bursts. Raise this if the cooler keeps up and you want the speed.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl:0", ATTR{constraint_0_power_limit_uw}="125000000"
  '';
  assertions = [
    {
      assertion = lib.versionAtLeast pkgs.coolercontrol.coolercontrold.version "4.0.0";
      message = ''
        coolercontrold ${pkgs.coolercontrol.coolercontrold.version} predates 4.0.0, which fixed
        CVE-2026-5208/5300/5301/5302: unauthenticated API access, command
        injection, and any website driving the root daemon via CORS.
      '';
    }
  ];
  persistence.directories = [
    # Config, password hash and TLS key.
    {
      directory = "/etc/coolercontrol";
      mode = "0700";
    }
    "/var/lib/coolercontrol"
    # Timer stamps. On the tmpfs root they reset every boot, so Persistent=
    # timers (nh clean, fstrim, flatpak updates) never caught up a missed run:
    # nix-gc had not run once since July.
    "/var/lib/systemd/timers"
    # Kernel crash reports, archived by systemd-pstore (security/mineral.nix keeps efi_pstore on).
    "/var/lib/systemd/pstore"
    # Rootful podman images, containers and volumes.
    "/var/lib/containers"
  ];

  # No ~/.local/bin on PATH (it was first, ahead of /run/wrappers/bin): a
  # `sudo` dropped there by anything running as this user would have been
  # the one asked for the password. Nothing installs there; it is not persisted.

  # USB: what is plugged in at boot works as before (presentDevicePolicy);
  # a device plugged in later must be one of these, or a plain USB stick.
  # Anything else (a keystroke injector at the lock screen, a USB network
  # adapter) stays blocked until `sudo usbguard allow-device <id>`
  # (`usbguard list-devices -b` shows the blocked ones). To add one for good,
  # copy its `usbguard list-devices` line here as an allow rule.
  # ponytail: vendor:product ids, which a malicious device can copy; add
  # `hash "..."` from `usbguard generate-policy` if that matters.
  services.usbguard = {
    enable = true;
    presentDevicePolicy = "allow";
    insertedDevicePolicy = "apply-policy";
    implicitPolicyTarget = "block";
    rules = ''
      allow with-interface equals { 09:*:* }
      allow with-interface equals { 08:*:* }
      allow id 258a:010c
      allow id 046d:c54d
      allow id 3554:fa09
      allow id 352f:0008
      allow id 0b05:19af
      allow id 18d1:2d04
    '';
  };

  # zram is configured once, in nixos/core/system-preferences.nix (the host-level
  # duplicate of these two lines was dead). The 16G disk swap partition in
  # disko.nix stays as overflow only; it is encrypted with a per-boot random
  # key, which rules out hibernation (no stable key to resume under).

  environment.systemPackages = with pkgs; [
    glib

    nodejs
    tmux

    rtk

    podman-compose
  ];

  xdg.portal = {
    extraPortals = [pkgs.xdg-desktop-portal-gtk pkgs.xdg-desktop-portal-gnome];
    enable = true;
    config = {
      common = {
        default = ["gnome" "gtk"];
        "org.freedesktop.impl.portal.FileChooser" = "gtk";
        "org.freedesktop.impl.portal.OpenURI" = "gtk";
      };
      niri = {
        default = lib.mkForce ["gnome" "gtk"];
        "org.freedesktop.impl.portal.FileChooser" = "gtk";
        "org.freedesktop.impl.portal.OpenURI" = "gtk";
        "org.freedesktop.impl.portal.ScreenCast" = ["gnome"];
        "org.freedesktop.impl.portal.Screenshot" = ["gnome"];
      };
    };
  };

  # The greeter's session (greetd's `greeter` user, SDDM's before it) has no
  # compositor and no DISPLAY: portals started there die with "cannot open
  # display:" until they hit their start limit. Skip the units there rather
  # than let them flap. The real session (uid 1000) activates portals only after
  # niri has exported WAYLAND_DISPLAY, and is unaffected.
  systemd.user.services =
    lib.genAttrs [
      "xdg-desktop-portal"
      "xdg-desktop-portal-gtk"
      "xdg-desktop-portal-gnome"
    ] (_: {
      overrideStrategy = "asDropin";
      unitConfig.ConditionUser = "!greeter";
      # The systemd user manager hands its units a PATH of just coreutils,
      # findutils, grep, sed and systemd. GLib refuses to build a GAppInfo for
      # any desktop entry whose Exec/TryExec program is not resolvable on PATH,
      # so without the system and per-user profiles here the portal sees almost
      # no applications at all: every entry with a bare `Exec=nautilus` or
      # `Exec=flatpak run ...` disappears and only the handful with an absolute
      # /nix/store Exec survive. Flatpaks then get an empty "Open With" dialog
      # ("No Apps Available") for any file or folder they hand to OpenURI, and
      # http(s) silently lands on whichever installed app happens to have an
      # absolute Exec rather than the default in xdg.mime.defaultApplications.
      environment.PATH = lib.mkForce (lib.concatStringsSep ":" [
        "/run/wrappers/bin"
        "/etc/profiles/per-user/${config.preferences.user.name}/bin"
        "/run/current-system/sw/bin"
      ]);
    });

  programs.niri = {
    enable = true;
    package = self.packages.${pkgs.stdenv.hostPlatform.system}.niri;
  };

  # The GPU (driver, early KMS, firmware notes, monitoring) is in _gpu.nix.
}
