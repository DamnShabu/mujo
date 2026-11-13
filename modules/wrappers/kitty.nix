{lib, ...}: {
  flake.wrappers.kitty = {
    wlib,
    config,
    ...
  }: {
    imports = [wlib.wrapperModules.kitty];

    options.shell = lib.mkOption {
      type = lib.types.str;
      default = "";
    };

    config = {
      # Use KITTY_CONFIG_DIRECTORY env var instead of --config flag to fix
      # "Failed to launch child: +open" kitty kitten issue (#1519, #4885).
      # The --config flag placed before +open args makes kitty treat the
      # kitten as a program name instead of a built-in action.
      flags = lib.mkForce {};
      env.KITTY_CONFIG_DIRECTORY = "${builtins.dirOf config.constructFiles.kittyConfig.path}";
      settings =
        {
          enable_audio_bell = "no";

          font_size = 15;
          font_family = "Monocraft";

          # "yes" also accepted remote-control escape codes written to the tty,
          # so printing untrusted text (`cat`, curl output, an agent's reply)
          # could make kitty launch commands. Nothing here uses `kitty @` --
          # theme reloads go through SIGUSR1 -- and socket-only keeps it for a
          # future listen_on socket.
          allow_remote_control = "socket-only";
          shell_integration = "enabled";
          # Disable URL detection to prevent false positives like
          # "flatpak install flathub org.vinegarhq.Sober" being
          # misinterpreted as a URL when clicked.
          detect_urls = "no";
          url_style = "none";

          cursor_trail = 3;

          window_padding_width = 10;
        }
        // lib.optionalAttrs (config.shell != "") {shell = config.shell;};

      # Colours, tab colours and background opacity all come from DMS, which
      # rewrites these on every theme change and then sends kitty SIGUSR1 to
      # reload (dms.nix). Last in the file, so nothing above overrides them.
      extraConfig = lib.mkAfter ''
        include ~/.config/kitty/dank-theme.conf
        include ~/.config/kitty/dank-tabs.conf
      '';

      keybindings = {
        "alt+1" = "goto_tab 1";
        "alt+2" = "goto_tab 2";
        "alt+3" = "goto_tab 3";
        "alt+4" = "goto_tab 4";
        "alt+5" = "goto_tab 5";
        "alt+6" = "goto_tab 6";
        "alt+7" = "goto_tab 7";
        "alt+8" = "goto_tab 8";
        "alt+9" = "goto_tab 9";
        "ctrl+shift+w" = "close_tab";
        "ctrl+t" = "new_tab_with_cwd";
        "ctrl+shift+t" = "new_tab";
      };
    };
  };
}
