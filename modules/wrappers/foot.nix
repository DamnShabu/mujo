{lib, ...}: {
  flake.wrappers.foot = {
    wlib,
    config,
    ...
  }: {
    imports = [wlib.wrapperModules.foot];

    options.shell = lib.mkOption {
      type = lib.types.str;
      default = "";
    };

    # No tabs in foot: niri's columns take their place.
    # The rest is yami's own terminal look (its config/kitty/yami.conf):
    # frosted glass (translucent, and yami's niri rules.kdl blurs what is
    # behind foot), 8 px padding like its window gaps, a block cursor.
    config.settings = {
      main =
        {
          font = "Monocraft:size=15";
          pad = "8x8";
          # Colours come from yami, which rewrites this on every theme change
          # (nixos/desktop/yami/yami.nix); new windows pick them up. It must exist,
          # or foot refuses the config: yami.nix creates it empty.
          include = "~/.config/foot/yami-colors.ini";
        }
        // lib.optionalAttrs (config.shell != "") {inherit (config) shell;};
      # yami writes [colors-dark] without alpha, so this one stays.
      colors-dark.alpha = 0.84;
      cursor = {
        style = "block";
        blink = "yes";
      };
    };
  };
}
