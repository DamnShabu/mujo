{inputs, ...}: {
  flake.nixosModules.impermanence = {
    lib,
    config,
    ...
  }: let
    cfg = config.persistence;
    # security-privacy pins /etc/machine-id to a shared value; then there is
    # nothing machine-specific to keep.
    sec = config.security.mujo or {};
    sharedMachineId =
      (sec.enable or false)
      && (sec.privacy.enable or false)
      && (sec.privacy.genericMachineId or false);
    # security-opsec keeps the journal and /var/log in RAM; then /var/log
    # must not be bound to the unencrypted /persist/system.
    volatileLogs =
      (sec.enable or false)
      && (sec.opsec.enable or false)
      && (sec.opsec.volatileLogs or false);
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
                "/var/lib/nixos"
              ]
              ++ lib.optional (!volatileLogs) "/var/log"
              ++ cfg.directories;
            files =
              lib.optional (!sharedMachineId) "/etc/machine-id"
              ++ [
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
