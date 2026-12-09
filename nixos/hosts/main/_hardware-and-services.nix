{
  pkgs,
  self,
  lib,
  config,
  ...
}: {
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
    # crun only (no runc fallback), without libkrun microVM containers (-38 MiB)
    extraRuntimes = [];
    package = pkgs.podman.override {crun = pkgs.crun.override {withLibkrun = false;};};
  };
  # Rootless API socket ($XDG_RUNTIME_DIR/podman/podman.sock), which Podman
  # Desktop and compose tools connect to.
  systemd.user.sockets.podman.wantedBy = ["sockets.target"];
  # Rootless podman images, containers and volumes.
  persistence.data.directories = [".local/share/containers"];

  # The journal had grown to 3.6 GB: the default cap is 10% of the filesystem,
  # and /var/log lives on a 3.7 TB volume.
  services.journald.settings.Journal = {
    SystemMaxUse = "200M";
    MaxRetentionSec = "7day";
  };

  # 5.3s of every boot, spent blocking network-online.target for a desktop that
  # has nothing ordered after it.
  systemd.network.wait-online.enable = false;

  # No location services.
  services.geoclue2.enable = false;
  # so the portal needs no geoclue (and ModemManager) either (-22 MiB);
  # its location tests assume geoclue, hence no checks.
  nixpkgs.overlays = [
    (_: prev: {
      xdg-desktop-portal = (prev.xdg-desktop-portal.override {enableGeoLocation = false;}).overrideAttrs {doCheck = false;};
    })
  ];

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

  persistence.directories = [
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

  # zram is configured once, in nixos/core/system-preferences.nix (the host-level
  # duplicate of these two lines was dead). The 16G disk swap partition in
  # disko.nix stays as overflow only; it is encrypted with a per-boot random
  # key, which rules out hibernation (no stable key to resume under).

  environment.systemPackages = with pkgs; [
    glib

    nodejs
    tmux

    # Use the closure's patched git instead of pulling in git-minimal.
    (rtk.override {gitMinimal = self.packages.${pkgs.stdenv.hostPlatform.system}.git;})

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
