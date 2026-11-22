{...}: {
  flake.nixosModules.notifications = {pkgs, ...}: {
    environment.systemPackages = [pkgs.libnotify];
  };
}
