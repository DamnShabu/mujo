{inputs, ...}: {
  flake.nixosModules.impermanence = {
    lib,
    pkgs,
    config,
    options,
    ...
  }: let
    cfg = config.persistence;
    # Run all persistence dir entries in one perl process instead of ~100 bash+coreutils spawns (~2 s boot saving).
    upstreamRunner =
      (lib.findFirst
        (d: d.value ? createPersistentStorageDirs && d.value ? persist-files)
        (throw "impermanence activationScripts definition not found")
        options.system.activationScripts.definitionsWithLocations)
      .value
      .createPersistentStorageDirs
      .text;
  in {
    imports = [
      inputs.impermanence.nixosModules.impermanence
    ];

    config = lib.mkMerge [
      {
        persistence.enable = lib.mkDefault true;
        persistence.user = lib.mkDefault config.preferences.user.name;
      }
      (lib.mkIf cfg.enable {
        fileSystems."/persist".neededForBoot = true;

        programs.fuse.userAllowOther = true;

        boot.tmp.cleanOnBoot = lib.mkDefault true;

        system.activationScripts.createPersistentStorageDirs.text =
          lib.mkForce "${pkgs.perl}/bin/perl ${./_persist-dirs.pl} ${upstreamRunner}";

        environment.persistence = {
          "/persist/userdata".users."${cfg.user}" = {
            directories = cfg.data.directories;
            files =
              cfg.data.files
              ++ [
                {
                  file = ".face.icon";
                  method = "symlink";
                }
                {
                  file = ".face";
                  method = "symlink";
                }
              ];
          };

          "/persist/usercache".users."${cfg.user}" = {
            directories = cfg.cache.directories;
            files = cfg.cache.files;
          };

          "/persist/userplain".users."${cfg.user}".directories = cfg.plain.directories;

          "/persist/system" = {
            hideMounts = true;
            directories =
              [
                "/etc/nixos"
                "/var/log"
                "/var/lib/nixos"
              ]
              ++ cfg.directories;
            files =
              [
                "/etc/machine-id"
                {
                  file = "/var/keys/secret_file";
                  parentDirectory = {mode = "u=rwx,g=,o=";};
                }
              ]
              ++ cfg.files;
          };
        };

        # There is no root-wipe script: / is a tmpfs (disko.nix nodev "/"), so
        # it is empty on every boot by construction. The old nukeRoot
        # postDeviceCommands could not even be enabled -- systemd stage 1 fails
        # the build on postDeviceCommands.
      })
    ];
  };
}
