{
  flake.nixosModules.gtk = {
    pkgs,
    lib,
    config,
    options,
    ...
  }: let
    # adw-gtk3 draws GTK3 from libadwaita's named colours, so GTK3 and GTK4
    # apps look alike.
    themePackage = pkgs.adw-gtk3;
    themeName = "adw-gtk3-dark";

    iconThemePackage = pkgs.colloid-icon-theme;
    iconThemeName = "Colloid-Dark";

    # bibata-cursors ships all 12 colour/handedness variants (322 MB); only
    # cursorThemeName below is ever referenced. Slice out the one theme.
    cursorThemePackage = pkgs.runCommand "bibata-modern-classic" {} ''
      mkdir -p $out/share/icons
      cp -a ${pkgs.bibata-cursors}/share/icons/Bibata-Modern-Classic $out/share/icons/
    '';
    cursorThemeName = "Bibata-Modern-Classic";

    gtksettings = ''
      [Settings]
      gtk-theme-name = ${themeName}
      gtk-icon-theme-name = ${iconThemeName}
      gtk-cursor-theme-name = ${cursorThemeName}
      gtk-xft-antialias = 1
      gtk-xft-hinting = 1
      gtk-xft-hintstyle = hintslight
      gtk-xft-rgba = rgb
      gtk-recent-files-enabled = 0
    '';
  in {
    environment = {
      etc = {
        "xdg/gtk-3.0/settings.ini".text = gtksettings;
        "xdg/gtk-4.0/settings.ini".text = gtksettings;
      };
    };

    environment.variables = {
      # No XCURSOR_THEME: it would beat yami's cursor for every app started
      # outside niri (the shell's launcher too). Unset, apps take "default",
      # which yami points at its cursor in ~/.local/share/icons/default.
      XCURSOR_SIZE = "24";
    };

    programs = {
      dconf = {
        enable = lib.mkDefault true;
        profiles = {
          user = {
            databases = [
              {
                lockAll = false;
                settings = {
                  "org/gnome/desktop/interface" = {
                    gtk-theme = themeName;
                    icon-theme = iconThemeName;
                    cursor-theme = cursorThemeName;
                    color-scheme = "prefer-dark";
                    font-name = "Monocraft 11";
                    document-font-name = "Monocraft 11";
                    monospace-font-name = "Monocraft 11";
                    font-antialiasing = "rgba";
                    font-hinting = "slight";
                    font-rgba-order = "rgb";
                  };
                  "org/gnome/desktop/privacy" = {
                    remember-recent-files = false;
                  };
                };
              }
            ];
          };
        };
      };
    };

    environment.systemPackages = [
      themePackage
      iconThemePackage
      cursorThemePackage

      pkgs.gtk3
      pkgs.gtk4
      pkgs.adwaita-icon-theme
      pkgs.gnome-themes-extra
    ];

    # gtk3/gtk4 ship their demo apps' launchers (Widget Factory, Icon
    # Browser, Demo, Node/Print Editor); keep the libraries, drop those.
    environment.extraSetup = ''
      rm -f $out/share/applications/{gtk3-demo,gtk3-icon-browser,gtk3-widget-factory,org.gtk.Demo4,org.gtk.gtk4.NodeEditor,org.gtk.PrintEditor4,org.gtk.WidgetFactory4}.desktop
    '';

    systemd.user.tmpfiles.rules = [
      "L+ %h/.local/share/themes/${themeName} - - - - ${themePackage}/share/themes/${themeName}"
      "L+ %h/.local/share/icons/${iconThemeName} - - - - ${iconThemePackage}/share/icons/${iconThemeName}"
    ];

    services = lib.optionalAttrs (options.services ? flatpak && options.services.flatpak ? overrides) {
      flatpak.overrides = lib.mkIf (config.services.flatpak.enable or false) {
        global.Context.filesystems = ["xdg-data/icons:ro" "xdg-data/themes:ro"];
      };
    };
  };
}
