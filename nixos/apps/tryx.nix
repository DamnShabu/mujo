{
  # Control panel for the TRYX Panorama cooler display (tryx/panel.py): brightness,
  # presets, your own images/videos, overlay metrics, RGB fans that follow the screen. Starts hidden with the session
  # and streams CPU/GPU metrics to the display; the "Cooler display" launcher opens
  # the window. Talks to the cooler over libusb + adb, which the logged-in user may
  # already use via uaccess — no extra groups or udev rules.
  flake.nixosModules.tryx = {pkgs, ...}: let
    panel = pkgs.stdenv.mkDerivation {
      pname = "tryx-panel";
      version = "1";
      src = ./tryx;
      nativeBuildInputs = with pkgs; [wrapGAppsHook4 gobject-introspection];
      buildInputs = with pkgs; [gtk4 libadwaita];
      installPhase = ''
        install -Dm755 panel.py $out/bin/tryx-panel
        sed -i '1i #!${pkgs.python3.withPackages (p: [p.pygobject3 p.pyusb p.openrgb-python])}/bin/python3' $out/bin/tryx-panel
        install -Dm644 /dev/stdin $out/share/applications/dev.mujo.TryxPanel.desktop <<DESKTOP
        [Desktop Entry]
        Type=Application
        Name=Cooler display
        Comment=Control the TRYX Panorama cooler screen
        Exec=$out/bin/tryx-panel
        Icon=video-display
        Categories=Settings;HardwareSettings;
        DESKTOP
      '';
      preFixup = ''
        gappsWrapperArgs+=(--prefix PATH : ${pkgs.lib.makeBinPath [pkgs.android-tools pkgs.ffmpeg]})
      '';
    };
  in {
    environment.systemPackages = [panel];

    systemd.user.services.tryx-panel = {
      description = "TRYX Panorama cooler display panel";
      wantedBy = ["graphical-session.target"];
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      serviceConfig = {
        ExecStart = "${panel}/bin/tryx-panel --hidden";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # The fans follow the screen through OpenRGB's local server (Direct mode, no
    # writes to the controller's memory).
    # motherboard = null: only the USB Aura controller is needed, not SMBus/i2c.
    services.hardware.openrgb = {
      enable = true;
      motherboard = null;
      # Headless server: no Qt wrapper, whose QML/Wayland/qttools paths pulled
      # in qtdeclarative, qtwayland and qttools (~280 MiB). Qt runs offscreen (env below).
      package = pkgs.openrgb.overrideAttrs {dontWrapQtApps = true;};
    };
    # A root daemon with an unauthenticated SDK port (127.0.0.1:6742) whose
    # protocol has had file-write bugs: root with no capabilities, a
    # read-only system and only the USB/hidraw nodes it drives.
    systemd.services.openrgb.environment = {
      QT_QPA_PLATFORM = "offscreen";
      QT_PLUGIN_PATH = "${pkgs.qt6.qtbase}/${pkgs.qt6.qtbase.qtPluginPrefix}";
    };
    systemd.services.openrgb.serviceConfig = {
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ReadWritePaths = ["/var/lib/OpenRGB"];
      ProtectHome = true;
      PrivateTmp = true;
      DeviceAllow = ["char-hidraw rw" "char-usb_device rw"];
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictNamespaces = true;
      RestrictRealtime = true;
      LockPersonality = true;
      RestrictAddressFamilies = ["AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK"];
      SystemCallArchitectures = "native";
      SystemCallFilter = ["@system-service"];
    };

    # OpenRGB's rules match SUBSYSTEMS=="usb|hidraw" (any ancestor), so the
    # input nodes under each supported keyboard get uaccess too: an ACL that
    # lets anything running as the seat user, Flatpaks with devices=all among
    # them, read raw keystrokes (the unlock password). It needs hidraw only,
    # and runs as root here. Between 70-uaccess and 73-seat-late, where the
    # ACLs are applied (extraRules is 99, too late): back to systemd's
    # default, joysticks and Steam Input (Valve) only.
    # The same rules tag the keyboards' hidraw nodes (raw reports: the
    # keystrokes again), every i2c bus (SMBus writes to RAM/board
    # controllers) and /dev/port. The daemon is root and needs none of these
    # ACLs. hidraw keeps uaccess only for the Aura controller (0b05) and the
    # game controllers Steam's rules grant it for (vendors read from them).
    services.udev.packages = [
      (pkgs.runCommand "mujo-no-input-uaccess" {} ''
        pads=$(grep -h hidraw ${pkgs.steam-devices-udev-rules}/lib/udev/rules.d/*.rules |
          grep -oE 'idVendor}=="[0-9a-f]{4}' | cut -d'"' -f2 | sort -u | paste -sd'|')
        mkdir -p $out/lib/udev/rules.d
        cat > $out/lib/udev/rules.d/72-mujo-no-input-uaccess.rules <<EOF
        SUBSYSTEM=="input", ENV{ID_INPUT_JOYSTICK}!="?*", ENV{ID_VENDOR_ID}!="28de", TAG-="uaccess"
        SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}!="0b05|$pads", TAG-="uaccess"
        KERNEL=="i2c-[0-9]*|port", TAG-="uaccess"
        EOF
      '')
    ];

    persistence.data.directories = [".local/state/tryx-panel"];
    persistence.directories = ["/var/lib/OpenRGB"];
  };
}
