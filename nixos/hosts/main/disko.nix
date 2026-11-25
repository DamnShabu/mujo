{
  flake.diskoConfigurations.hostMain = {
    disko.devices = {
      disk.main = {
        device = "/dev/disk/by-id/nvme-Samsung_SSD_990_PRO_4TB_S7DPNJ0Y311033P";
        type = "disk";
        content = {
          type = "gpt";
          partitions = {
            boot = {
              name = "boot";
              size = "1M";
              type = "EF02";
            };
            esp = {
              name = "ESP";
              size = "2G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                # Root only: the random seed, the Secure Boot .auth files and
                # the kernels' command lines were readable by any user.
                mountOptions = ["umask=0077"];
              };
            };
            swap = {
              size = "16G";
              content = {
                type = "swap";
                # Re-keyed with a fresh random key on every boot, so pages that
                # held plaintext are unrecoverable once the machine powers off.
                # This is what makes the "remove the SSD" test pass for swap.
                #
                # It rules out hibernation: a resume image cannot be read back
                # under a key that no longer exists. zram (50% of RAM) still
                # absorbs normal pressure and this partition remains overflow.
                randomEncryption = true;
              };
            };
            root = {
              name = "root";
              size = "100%";
              content = {
                type = "lvm_pv";
                vg = "btrfs_vg";
              };
            };
          };
        };
      };
      nodev = {
        "/" = {
          fsType = "tmpfs";
          mountOptions = [
            "size=25%"
            "mode=755"
          ];
        };
      };
      lvm_vg = {
        btrfs_vg = {
          type = "lvm_vg";
          lvs = {
            # The system: the store, flatpaks, /persist (system state and
            # persistence.plain). Holds no user data, but the Secure Boot
            # keys, /persist/passwd and every program that reads the
            # password: unencrypted, all readable and writable from the
            # removed SSD. LVM and btrfs both grow online if it fills.
            #
            # encryptRoot wraps it in LUKS2, opened in the initrd by the TPM
            # (PCR 7: only a boot chain signed by our keys gets the key), so
            # boot still asks for nothing. Flip it only together with the
            # in-place migration: docs/physical-security.md section 2b.
            root = let
              encryptRoot = false;
              fs = {
                type = "btrfs";
                extraArgs = ["-f"];

                subvolumes = {
                  "/root" = {
                    # mountpoint = "/";
                  };

                  "/persist" = {
                    mountOptions = ["subvol=persist" "noatime" "compress=zstd:1"];
                    mountpoint = "/persist";
                  };

                  "/nix" = {
                    # noatime: relatime existed only so the preload daemon could
                    # learn prefetch order from atime. preload is gone, so the
                    # store no longer needs access-time writes at all.
                    # zstd:1 is cheap and /nix is highly compressible.
                    mountOptions = ["subvol=nix" "noatime" "compress=zstd:1"];
                    mountpoint = "/nix";
                  };
                };
              };
            in {
              size = "512G";
              content =
                if encryptRoot
                then {
                  type = "luks";
                  name = "root";
                  settings = {
                    allowDiscards = true;
                    crypttabExtraOpts = ["tpm2-device=auto"];
                  };
                  content = fs;
                }
                else fs;
            };
            # The user's data (persistence.data/.cache), LUKS2 with the login
            # password. Boot never opens it: the lock screen does
            # (nixos/security/data-lock.nix), which also mounts the two
            # subvolumes, so there are no mountpoints here. disko asks for the
            # password when it formats.
            data = {
              size = "100%FREE";
              content = {
                type = "luks";
                name = "data";
                initrdUnlock = false;
                settings.allowDiscards = true;
                content = {
                  type = "btrfs";
                  extraArgs = ["-f"];
                  subvolumes = {
                    "/userdata" = {};
                    "/usercache" = {};
                  };
                };
              };
            };
          };
        };
      };
    };
  };
}
