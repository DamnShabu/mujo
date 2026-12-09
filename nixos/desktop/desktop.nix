{self, ...}: {
  flake.nixosModules.desktop = {
    pkgs,
    lib,
    config,
    ...
  }: let
    selfpkgs = self.packages."${pkgs.stdenv.hostPlatform.system}";
  in {
    imports = [
      self.nixosModules.gtk
      self.nixosModules.pipewire
    ];

    # Read every installed program into the page cache at boot, so even the
    # first launch after a boot comes from RAM, not the SSD. ~25 GiB (system
    # closure 12, flatpaks 13) of 62: the kernel frees it first when anything
    # needs the memory. Type=exec and after graphical.target: boot never
    # waits on it, and the greeter and session come up first.
    systemd.services.warm-page-cache = {
      description = "read installed programs into the page cache";
      wantedBy = ["graphical.target"];
      after = ["graphical.target"];
      serviceConfig = {
        Type = "exec";
        Nice = 19;
        IOSchedulingClass = "idle";
        # Only reads. Root for the nix-daemon socket (allowed-users is
        # wheel), with no capabilities and nothing writable.
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        PrivateNetwork = true;
        RestrictAddressFamilies = "AF_UNIX";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectProc = "invisible";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        SystemCallArchitectures = "native";
        # mincore: how vmtouch sees what is cached; not in @system-service.
        SystemCallFilter = ["@system-service" "mincore" "~@privileged"];
        ExecStart = pkgs.writeShellScript "warm-page-cache" ''
          ${config.nix.package}/bin/nix-store -qR /run/current-system |
            ${pkgs.findutils}/bin/xargs ${pkgs.vmtouch}/bin/vmtouch -tq
          ${pkgs.vmtouch}/bin/vmtouch -tq /var/lib/flatpak
        '';
      };
    };

    # ── niri Wayland compositor ───────────────────────────────────────────────
    # This wires:
    #   - niri into services.displayManager.sessionPackages (so the greeter can
    #     discover and launch it),
    #   - xdg-desktop-portal + recommended portals,
    #   - services.graphical-desktop.enable → graphical-session.target in the
    #     user systemd instance (so user services can declare their dependencies).
    # ── display manager : greetd ───────────────────────────────────────────────
    # Autologin straight into niri. SDDM started a whole Xorg server (~1.1s of
    # boot) only to log in to a Wayland session. initial_session runs once per
    # boot; after a logout, yami's login screen asks for the password
    # (default_session, set by programs.yami.loginScreen in yami.nix).
    services.greetd = {
      enable = true;
      settings = {
        initial_session = {
          command = "niri-session";
          user = config.preferences.user.name;
        };
      };
    };

    # A running niri keeps the config path it was started with (NIRI_CONFIG,
    # a store path), so a switch never reaches it. niri.service's ExecReload
    # loads the new generation's config, but NixOS's switch doesn't reload
    # user units: do it here. Never restart: that ends the session.
    # Not before the data's unlock: niri runs without key bindings until
    # then, and the reload would bring them back (nixos/security/data-lock/data-lock.nix).
    system.userActivationScripts.niriReload = ''
      if ${pkgs.systemd}/bin/systemctl --user is-active -q niri.service &&
        ! [ -e "/run/user/$(id -u)/mujo-niri-locked" ]; then
        ${pkgs.systemd}/bin/systemctl --user reload niri.service || true
      fi
    '';

    services.displayManager.enable = true;

    # ── GUI session environment ────────────────────────────────────────────────
    environment.sessionVariables = {
      NIXOS_OZONE_WL = "1";
      QT_QPA_PLATFORM = "wayland;xcb";
      DEFAULT_BROWSER = "xdg-open";
      BROWSER = "xdg-open";

      XDG_CURRENT_DESKTOP = "niri:GNOME";
    };

    # ── prompts ───────────────────────────────────────────────────────────────
    # soteria answers polkit (pkexec); gpg-agent asks through gcr's dialog.
    security.soteria.enable = true;
    # wantedBy alone does not restart it when a switch happens mid-session.
    systemd.user.targets.graphical-session.upholds =
      lib.optional config.security.soteria.enable "polkit-soteria.service";
    programs.gnupg.agent = {
      enable = true;
      pinentryPackage = pkgs.pinentry-gnome3;
    };

    # Autologin types no password, so PAM can't unlock the login keyring.
    # It lives in the encrypted data, so the lock screen's unlock, which has
    # the password, unlocks it too (nixos/security/data-lock/data-lock.nix).

    # ── packages ──────────────────────────────────────────────────────────────
    environment.systemPackages = [
      selfpkgs.terminal
      pkgs.wl-clipboard
      pkgs.cliphist
      pkgs.xdg-utils
    ];

    services.gvfs.enable = true;
    # no smb:// browsing: samba is 86 MiB of the closure
    services.gvfs.package = pkgs.gvfs.override {samba = null;};

    # yami-files is the file manager; without this folders open in whatever
    # claims inode/directory first (VSCodium).
    xdg.mime.defaultApplications."inode/directory" = "yami-files.desktop";

    # NixOS turns speech-dispatcher on by default; nothing here uses TTS, and it
    # drags in espeak-ng -> mbrola-voices (645 MB) plus a resident user daemon.
    services.speechd.enable = false;

    # ── fonts ─────────────────────────────────────────────────────────────────
    fonts.packages = with pkgs; [
      selfpkgs.monocraft-nerd
      fira-code
      # Plain JetBrains Mono plus the Nerd glyphs on their own (fontconfig falls
      # back to them for icons), not the 228 MiB pre-patched Nerd family.
      jetbrains-mono
      nerd-fonts.symbols-only
      ubuntu-sans
      cm_unicode
      corefonts
      unifont
      # nixpkgs' defaults minus noto-fonts-cjk-serif (CJK renders with yami's
      # noto-fonts-cjk-sans), FreeFont and TeX Gyre (-70 MiB)
      dejavu_fonts
      liberation_ttf
      noto-fonts-color-emoji
    ];

    fonts.enableDefaultPackages = false;
    fonts.fontconfig = {
      enable = true;
      antialias = true;
      hinting = {
        enable = true;
        style = "slight";
      };
      subpixel = {
        rgba = "rgb";
        lcdfilter = "default";
      };
      defaultFonts = {
        serif = ["Monocraft"];
        sansSerif = ["Monocraft"];
        monospace = ["Monocraft"];
      };
    };

    # ── polkit ────────────────────────────────────────────────────────────────
    # Nix store binaries cannot carry setuid bits, so pkexec from polkit is
    # not executable as root out of the store. security.wrappers handles
    # this the standard way (built into the polkit module itself).
    security.polkit = {
      enable = true;
      enablePkexecWrapper = true;
      # Actions an active session (or a guest, same uid) got without a
      # password:
      # - linger keeps user@ alive past logout, so mujo-data-close never runs
      #   and the data stays open;
      # - loop-setup hands any image the user builds to the kernel's
      #   filesystem parsers;
      # - filesystem-mount* does the same with any USB stick plugged in
      #   (asked once, kept 5 min, so a stick of several partitions is one prompt);
      # - Flatpak (its own 50-flatpak.rules lets wheel) adds remotes and
      #   system apps into persisted /var/lib/flatpak;
      # - bolt authorizes Thunderbolt devices (DMA, the IOMMU is off).
      # 10-nixos.rules is read before 50-flatpak.rules, so this wins.
      extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.login1.set-self-linger" ||
              action.id == "org.freedesktop.login1.set-user-linger" ||
              action.id == "org.freedesktop.udisks2.loop-setup" ||
              (action.id.indexOf("org.freedesktop.Flatpak.") == 0 &&
               action.id != "org.freedesktop.Flatpak.appstream-update") ||
              action.id.indexOf("org.freedesktop.bolt.") == 0) {
            return polkit.Result.AUTH_ADMIN;
          }
          if (action.id.indexOf("org.freedesktop.udisks2.filesystem-mount") == 0) {
            return polkit.Result.AUTH_ADMIN_KEEP;
          }
        });
      '';
    };
    services.udisks2.enable = true;

    # ── hardware ──────────────────────────────────────────────────────────────
    hardware = {
      # enableAllFirmware pulls the full 770 MB linux-firmware tree. This host is
      # AMD-only (services.xserver.videoDrivers = ["amdgpu"]), and
      # enableRedistributableFirmware — already true — covers it.
      enableRedistributableFirmware = true;
      # Beats yami's mkDefault true; the generic installer sets true in _machine.nix.
      bluetooth.enable = lib.mkOverride 999 false;
      graphics = {
        enable = true;
        # No 32-bit GL on the host (-820 MiB): Steam is a Flatpak and brings
        # its own (Flathub GL32). Turn back on for a native 32-bit program.
        enable32Bit = false;
      };
    };
  };
}
