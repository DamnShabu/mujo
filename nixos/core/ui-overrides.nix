{lib, ...}: let
  overrideDir = ../overrides;
  # Enabled overrides are *.nix; disabled ones are renamed *.disabled and the
  # committed template is *.nix.example, so neither matches.
  names = lib.filter (lib.hasSuffix ".nix") (lib.attrNames (builtins.readDir overrideDir));
in {
  flake.nixosModules.ui-overrides = {
    imports = map (n: overrideDir + "/${n}") names;
  };
}
