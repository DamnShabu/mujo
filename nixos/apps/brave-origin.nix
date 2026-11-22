{
  flake.nixosModules.brave-origin = {pkgs, ...}: {
    environment.systemPackages = [pkgs.brave-origin];

    persistence.data.directories = [".config/BraveSoftware"];
    persistence.cache.directories = [".cache/BraveSoftware"];
  };
}
