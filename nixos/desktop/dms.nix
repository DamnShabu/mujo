{inputs, ...}: {
  # DankMaterialShell (renamed Dux Shell upstream) is the shell. Taken from its own flake, pinned to a release tag in
  # flake.nix, because nixpkgs' programs.dms-shell lags a major version behind.
  flake.nixosModules.dms = {
    config,
    pkgs,
    lib,
    ...
  }: let
    # Our own matugen templates (fish, btop), which DMS runs alongside its
    # built-in ones from ~/.config/matugen/config.toml on every theme change.
    # DMS splices that file on the literal [config] and [templates] lines,
    # so both must be there. The custom colours back colors.cyan etc.
    fishLive = pkgs.writeShellScript "matugen-fish-live" ''
      # New shells source the file; running ones only see universal variables.
      sed 's/^set -g /set -U /' "$HOME/.config/quickshell/fish-theme.fish" | ${config.programs.fish.package}/bin/fish
    '';
    btopSelect = pkgs.writeShellScript "matugen-btop-select" ''
      f=$HOME/.config/btop/btop.conf
      if [ ! -f "$f" ]; then
        printf 'color_theme = "matugen"\ntheme_background = False\n' > "$f"
      else
        ${pkgs.gnused}/bin/sed -i 's/^color_theme = .*/color_theme = "matugen"/' "$f"
      fi
    '';
    matugenConfig = pkgs.writeText "matugen-config.toml" (''
        [config]
      ''
      + lib.concatMapStrings (c: ''
        [config.custom_colors.${c.name}]
        color = "${c.value}"
        blend = true
      '') (lib.attrsToList {
        red = "#FF0000";
        green = "#00FF00";
        yellow = "#FFFF00";
        blue = "#0000FF";
        magenta = "#FF00FF";
        cyan = "#00FFFF";
        white = "#FFFFFF";
      })
      + ''

        [templates]
        [templates.fish]
        input_path = "${./matugen/fish-theme.fish}"
        output_path = "~/.config/quickshell/fish-theme.fish"
        post_hook = "${fishLive}"

        [templates.btop]
        input_path = "${./matugen/btop.theme}"
        output_path = "~/.config/btop/themes/matugen.theme"
        post_hook = "${btopSelect}"
      '');

    # File opening: the default app per type, preset so files open straight
    # in it. DMS's Settings > Default Apps reads and changes these same XDG
    # defaults (a change there lands in ~/.config/mimeapps.list, which wins
    # over this list); its "Open with" picker (dms-open.desktop) offers every
    # other app for the type. The GTK apps take DMS's colours through
    # gtk.css, GTK3 flatpaks through the adw-gtk3 flatpak theme
    # (dms-app-themes and services.flatpak below).
    fileApps = {
      "org.gnome.Loupe.desktop" = [
        "image/png"
        "image/jpeg"
        "image/gif"
        "image/webp"
        "image/avif"
        "image/heif"
        "image/heic"
        "image/jxl"
        "image/bmp"
        "image/tiff"
        "image/svg+xml"
        "image/x-icon"
      ];
      "org.gnome.Papers.desktop" = [
        "application/pdf"
        "application/x-ext-pdf"
        "application/x-bzpdf"
        "application/x-gzpdf"
        "application/vnd.comicbook-rar"
        "image/vnd.djvu"
        "application/vnd.comicbook+zip"
      ];
      "org.gnome.FileRoller.desktop" = [
        "application/zip"
        "application/x-7z-compressed"
        "application/vnd.rar"
        "application/x-rar"
        "application/x-tar"
        "application/gzip"
        "application/x-bzip2"
        "application/x-xz"
        "application/zstd"
        "application/x-compressed-tar"
        "application/x-bzip2-compressed-tar"
        "application/x-xz-compressed-tar"
        "application/x-zstd-compressed-tar"
        "application/x-java-archive"
      ];
      "org.gnome.TextEditor.desktop" = [
        "text/plain"
        "text/x-log"
        "application/x-zerosize"
        "text/x-shellscript"
        "text/x-python"
        "text/x-python3"
        "text/x-csrc"
        "text/x-chdr"
        "text/x-c++src"
        "text/x-c++hdr"
        "text/x-csharp"
        "text/x-java"
        "text/x-go"
        "text/rust"
        "text/x-lua"
        "text/x-nix"
        "text/javascript"
        "application/javascript"
        "application/x-typescript"
        "text/css"
        "text/x-scss"
        "application/json"
        "application/xml"
        "text/xml"
        "application/x-yaml"
        "application/toml"
        "application/x-shellscript"
        "text/x-makefile"
        "text/x-cmake"
        "text/x-patch"
        "application/x-php"
        "application/x-ruby"
        "application/sql"
        "application/x-desktop"
      ];
      "org.videolan.VLC.desktop" = [
        "video/mp4"
        "video/x-matroska"
        "video/webm"
        "video/quicktime"
        "video/x-msvideo"
        "video/avi"
        "video/mpeg"
        "audio/mpeg"
        "audio/flac"
        "audio/x-flac"
        "audio/wav"
        "audio/webm"
        "audio/ogg"
        "audio/opus"
        "audio/x-wav"
        "audio/mp4"
        "audio/aac"
      ];
      "org.gnome.Nautilus.desktop" = ["inode/directory" "x-scheme-handler/file" "x-scheme-handler/sftp"];
      "brave-origin.desktop" = [
        "text/html"
        "application/xhtml+xml"
        "x-scheme-handler/http"
        "x-scheme-handler/https"
      ];
    };
    mimes = lib.concatLists (lib.attrValues fileApps);

    # The picker filters its list by MIME type, and `dms open` only guesses one
    # from a few extensions (Go's table), so a .zip, a .py or a folder gave an
    # unfiltered list of every app. GIO reads shared-mime-info, as the apps do.
    # Absolute in Exec: the portal drops entries it cannot resolve on its PATH.
    dmsOpen = pkgs.writeShellScript "dms-open" ''
      ct=$(${pkgs.glib.bin}/bin/gio info -a standard::content-type "$1" 2>/dev/null |
        ${pkgs.gnused}/bin/sed -n 's/^ *standard::content-type: //p')
      if [ -n "$ct" ]; then exec dms open "$1" --mime "$ct"; fi
      exec dms open "$1"
    '';
  in {
    imports = [inputs.dms.nixosModules.default];

    programs.dank-material-shell = {
      enable = true;
      # Upstream defaults this to false: without it nothing starts the shell.
      systemd.enable = true;
      # The region selector and colour picker keep the last wl_seat, which is
      # niri's agent seat: the screen freezes and ignores you. Keep the first.
      # dms-open.desktop (the picker, which leaves itself out of its own list)
      # is extended to claim every type above, so "Open with" offers it.
      package = inputs.dms.packages.${pkgs.stdenv.hostPlatform.system}.dms-shell.overrideAttrs (old: {
        patches = (old.patches or []) ++ [./dms-first-seat.patch];
        postFixup =
          (old.postFixup or "")
          + ''
            sed -i \
              -e 's|^Exec=.*|Exec=${dmsOpen} %u|' \
              -e 's|^MimeType=.*|MimeType=x-scheme-handler/dms;${lib.concatStringsSep ";" mimes};|' \
              $out/share/applications/dms-open.desktop
          '';
      });
    };
    # wantedBy only fires at login; upholds= also starts it on every switch.
    systemd.user.targets.graphical-session.upholds = ["dms.service"];

    hjem.users.${config.preferences.user.name}.files.".config/matugen/config.toml".source = matugenConfig;

    # The niri overview backdrop in the wallpaper's most used colour, as is.
    # Not matugen: its colours are Material tones derived from a scored
    # source colour, not the wallpaper's actual pixels. The wallpaper is
    # quantized to 16 colours (so near-identical shades count as one) and
    # the most frequent one wins. Runs whenever DMS's session state names a
    # new wallpaper; niri reloads the included overview.kdl on its own.
    systemd.user.services.niri-overview-color = {
      description = "Colour the niri overview from the wallpaper";
      # Once at login too: the .path only fires on a change.
      wantedBy = ["graphical-session.target"];
      serviceConfig.Type = "oneshot";
      path = [pkgs.jq pkgs.imagemagick pkgs.coreutils pkgs.gnugrep];
      script = ''
        wp=$(jq -r '.wallpaperPath // empty' "$HOME/.local/state/dms/session.json")
        last=$XDG_RUNTIME_DIR/niri-overview-wallpaper
        [ -f "$wp" ] || exit 0
        [ "$wp" = "$(cat "$last" 2>/dev/null)" ] && exit 0
        hex=$(magick "$wp" -alpha off -resize 200x200 -colors 16 -depth 8 -format %c histogram:info:- |
          sort -rn | head -1 | grep -o '#[0-9A-Fa-f]\{6\}')
        [ -n "$hex" ] || exit 1
        mkdir -p "$HOME/.config/niri/dms"
        printf '// Generated by niri-overview-color (nixos/desktop/dms.nix) from the wallpaper.\noverview {\n    backdrop-color "%s"\n}\n' "$hex" \
          > "$HOME/.config/niri/dms/overview.kdl"
        echo "$wp" > "$last"
      '';
    };
    systemd.user.paths.niri-overview-color = {
      wantedBy = ["graphical-session.target"];
      pathConfig.PathChanged = "%h/.local/state/dms/session.json";
    };

    xdg.mime = {
      enable = true;
      defaultApplications =
        lib.concatMapAttrs (app: ms: lib.genAttrs ms (_: [app])) fileApps;
    };

    # The user's own picks (DMS Default Apps, the welcome wizard) live in
    # ~/.config/{mimeapps,xdg-terminals}.list, on the wiped root. GLib replaces
    # mimeapps.list by rename, which a bind mount refuses and a symlink loses,
    # so copy both into /persist on change and back at login, before anything
    # reads them (dms-app-themes would otherwise reset the terminal to kitty).
    systemd.user.services.default-apps-restore = {
      description = "Restore the user's default apps";
      wantedBy = ["graphical-session.target"];
      before = ["dms.service" "dms-app-themes.service" "welcome.service"];
      serviceConfig.Type = "oneshot";
      script = ''
        for f in mimeapps.list xdg-terminals.list; do
          [ -f "$HOME/.local/state/default-apps/$f" ] && cp "$HOME/.local/state/default-apps/$f" "$HOME/.config/$f"
        done
        true
      '';
    };
    systemd.user.services.default-apps-save = {
      description = "Keep the user's default apps";
      serviceConfig.Type = "oneshot";
      script = ''
        mkdir -p "$HOME/.local/state/default-apps"
        for f in mimeapps.list xdg-terminals.list; do
          [ -f "$HOME/.config/$f" ] && cp "$HOME/.config/$f" "$HOME/.local/state/default-apps/$f"
        done
        true
      '';
    };
    systemd.user.paths.default-apps-save = {
      wantedBy = ["graphical-session.target"];
      after = ["default-apps-restore.service"];
      pathConfig.PathChanged = ["%h/.config/mimeapps.list" "%h/.config/xdg-terminals.list"];
    };

    # App theme sync. On every theme/wallpaper change DMS runs matugen and
    # rewrites a colour file per app it finds (GTK, qt5ct/qt6ct, KDE, kitty,
    # Vesktop...); dms-app-themes below hooks each app up to read its
    # file. Kitty's include is in modules/wrappers/kitty.nix, the
    # libadwaita-coloured GTK3 theme in gtk.nix.
    qt = {
      enable = true;
      # Installs qt5ct and qt6ct; DMS only writes their palettes when it finds them.
      platformTheme = "qt5ct";
    };
    # qt.platformTheme only reaches login shells; apps started from niri or
    # DMS get the systemd user environment, which is built from these.
    environment.sessionVariables.QT_QPA_PLATFORMTHEME = "qt5ct";

    # Flatpaks: GTK apps read the same gtk.css, KDE-runtime apps kdeglobals.
    # GTK3 flatpaks cannot follow ~/.local/share/themes into
    # /nix/store; this is the same theme as a flatpak runtime.
    services.flatpak.packages = ["org.gtk.Gtk3theme.adw-gtk3-dark"];
    services.flatpak.overrides = {
      global.Context.filesystems = [
        "xdg-config/gtk-3.0:ro"
        "xdg-config/gtk-4.0:ro"
        "xdg-config/kdeglobals:ro"
      ];
    };

    # Written as real files, not store symlinks: a flatpak cannot see
    # /nix/store, and DMS edits qt*ct.conf in place (icon theme).
    #  - GTK 3/4: gtk.css imports DMS's dank-colors.css.
    #  - Qt (native): qt5ct/qt6ct use DMS's palette, under Fusion, the style
    #    that draws everything from the palette.
    #  - Qt (KDE apps, flatpak KDE runtime): kdeglobals is a copy of DMS's
    #    KDE colour scheme -- a copy because flatpaks can't follow a link out.
    #  - Vesktop: DMS's dank-discord.css is the enabled theme.
    # Runs at login and again whenever DMS writes a new scheme (the .path).
    systemd.user.services.dms-app-themes = {
      description = "Point GTK, Qt and Vesktop at the DMS colour files";
      wantedBy = ["graphical-session.target"];
      serviceConfig.Type = "oneshot";
      path = [pkgs.jq pkgs.coreutils pkgs.gnugrep];
      script = ''
        c=$HOME/.config
        # DMS's Default Apps reads its terminal from here; kept once changed.
        [ -s "$c/xdg-terminals.list" ] || echo kitty.desktop > "$c/xdg-terminals.list"
        for v in 3 4; do
          mkdir -p "$c/gtk-$v.0"
          rm -f "$c/gtk-$v.0/gtk.css"
          echo '@import url("dank-colors.css");' > "$c/gtk-$v.0/gtk.css"
        done
        for q in qt5ct qt6ct; do
          mkdir -p "$c/$q"
          rm -f "$c/$q/$q.conf"
          printf '[Appearance]\ncustom_palette=true\ncolor_scheme_path=%s\nicon_theme=Colloid-Dark\nstyle=Fusion\n' \
            "$c/$q/colors/matugen.conf" > "$c/$q/$q.conf"
        done
        k=$HOME/.local/share/color-schemes/DankMatugen.colors
        if [ -f "$k" ]; then
          rm -f "$c/kdeglobals"
          cp "$k" "$c/kdeglobals"
        fi
        s=$HOME/.var/app/dev.vencord.Vesktop/config/vesktop/settings/settings.json
        if [ -f "$s" ]; then
          jq '.enabledThemes = ["dank-discord.css"]' "$s" > "$s.tmp" && mv "$s.tmp" "$s"
        fi
      '';
    };
    systemd.user.paths.dms-app-themes = {
      wantedBy = ["graphical-session.target"];
      pathConfig.PathChanged = "%h/.local/share/color-schemes/DankMatugen.colors";
    };

    # DMS's printer settings talk to CUPS through cups-pk-helper (system bus +
    # polkit actions). Inert while printing.enable is false. Then the file apps
    # of fileApps above.
    environment.systemPackages = [pkgs.cups-pk-helper] ++ (with pkgs; [loupe papers file-roller gnome-text-editor]);
    services.dbus.packages = [pkgs.cups-pk-helper];

    # Settings, session (wallpaper, night mode...), plugins and its caches.
    # Since 2.0 these are .../dms; on first start DMS moves the pre-2.0
    # .../DankMaterialShell dirs over, but by rename, which fails across the
    # bind mount -- so persist the new names only.
    persistence.data.directories = [
      ".config/dms"
      ".config/qt5ct"
      ".local/state/dms"
      ".local/state/default-apps"
      ".local/share/dms"
    ];
    persistence.cache.directories = [".cache/dms"];
  };
}
