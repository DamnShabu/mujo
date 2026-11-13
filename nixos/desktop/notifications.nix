{...}: {
  flake.nixosModules.notifications = {pkgs, ...}: {
    environment.systemPackages = [pkgs.libnotify];

    # DMS runs on quickshell; its QML cache survives the impermanence wipe.
    persistence.cache.directories = [".cache/quickshell"];
  };
}
