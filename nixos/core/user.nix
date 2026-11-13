{
  # The login name is only a label for uid 1000. Home and persisted data hang
  # off preferences.user.home, so renaming is: edit ./username, rebuild.
  flake.nixosModules.user = {lib, ...}: {
    preferences.user.name = lib.mkDefault (lib.trim (builtins.readFile ./username));
  };
}
