{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  # On here (below). Setting it false swaps back to GRUB, the rollback path;
  # docs/physical-security.md section 2a has the firmware side.
  secureBoot = config.security.mujo.boot.secureBoot;
in {
  imports = [inputs.lanzaboote.nixosModules.lanzaboote];

  # The keys are on the encrypted data volume, at /var/lib/sbctl only while
  # it is open (security/data-lock/data-lock.nix). Both services run then, from
  # mujo-data.target; at boot, with the data still locked, they are skipped
  # (a RequiresMountsFor would wait on the closed volume, and keys generated
  # on the empty tmpfs under it would vanish).
  systemd.services = lib.mkIf secureBoot {
    generate-sb-keys = {
      after = ["var-lib-sbctl.mount"];
      unitConfig.ConditionPathIsMountPoint = "/var/lib/sbctl";
    };
    prepare-sb-auto-enroll = {
      after = ["var-lib-sbctl.mount"];
      unitConfig.ConditionPathIsMountPoint = "/var/lib/sbctl";
      unitConfig.RequiresMountsFor = ["/boot"];
    };
  };
  systemd.targets.mujo-data.wants = lib.mkIf secureBoot ["generate-sb-keys.service" "prepare-sb-auto-enroll.service"];

  # A rebuild with the data locked finds no keys; allowUnsigned (on, for a
  # fresh install's first boot) would then install unsigned images, which
  # the enforcing firmware refuses. Once keys were made (their .auth files
  # are on the ESP), no keys means locked data: refuse instead.
  boot.lanzaboote.package = let
    lzbt = inputs.lanzaboote.packages.${pkgs.stdenv.hostPlatform.system}.lzbt;
  in
    pkgs.writeShellApplication {
      name = "lzbt";
      text = ''
        if [ "''${1:-}" = install ] && [ -e /boot/loader/keys/auto/db.auth ] &&
          [ ! -e ${config.boot.lanzaboote.privateKeyFile} ]; then
          echo "lanzaboote: no signing keys at ${config.boot.lanzaboote.pkiBundle}: unlock the data first (they are on it), then rebuild" >&2
          exit 1
        fi
        ${lib.getExe lzbt} "$@"
        # The store's tamper check (security/store-verify/store-verify.nix) needs a signed
        # manifest for every generation just installed.
        if [ "''${1:-}" = install ]; then
          ${lib.getExe config.system.build.mujoStoreSign} "$@"
        fi
      '';
    };

  # lanzaboote in place of GRUB; keys are generated and enrolled by the config
  # (boot.lanzaboote below). Firmware enforcement is the only manual part:
  # docs/physical-security.md section 2a.
  security.mujo.boot.secureBoot = true;

  boot = {
    # GRUB: only the rollback loader now (secureBoot = false). Its menu cannot
    # be locked: anyone at the keyboard can press "e", append init=/bin/sh and
    # get root without a password, which is what lanzaboote below closes.
    loader.grub = {
      enable = lib.mkDefault (!secureBoot);
      efiSupport = true;
      # Mutually exclusive with canTouchEfiVariables, so both track secureBoot.
      efiInstallAsRemovable = !secureBoot;
      # Limit kernels in /boot to prevent filling the partition
      configurationLimit = 5;

      # install-grub.pl copies kernels to the ESP with copy+rename and never
      # fsyncs, then skips any destination that already exists ("if (! -e
      # $dst)"). On vfat the rename can reach disk before the 84MB of initrd
      # data does, so a hard reset in that window leaves a full-size directory
      # entry with no content: fsck truncates it to 0 and parks the orphaned
      # clusters in /boot/FSCK*.REC. The entry still "exists", so no later
      # rebuild repairs it and that generation is silently unbootable until you
      # pick it from the menu. That is how configuration 793 died.
      #
      # Both grub hooks run after the copy pass -- extraPrepareConfig is invoked
      # at install-grub.pl:618, well past the copyToKernelsDir calls -- so this
      # rewrites the bad bytes itself instead of deleting and waiting for a
      # re-copy that would never come. It only ever overwrites a file that
      # already disagrees with its store original, and never removes one it
      # cannot replace, so the worst case is a redundant copy. `set -e` in the
      # generated installer means a failure aborts the install and leaves the
      # working bootloader untouched.
      extraInstallCommands = ''
        for f in /boot/kernels/*-bzImage /boot/kernels/*-initrd; do
          [ -e "$f" ] || continue
          n=''${f##*/}
          case "$n" in
            *-bzImage) src=/nix/store/''${n%-bzImage}/bzImage ;;
            *-initrd)  src=/nix/store/''${n%-initrd}/initrd ;;
            *) continue ;;
          esac
          # A garbage-collected kernel cannot be sourced again. Keep whatever
          # copy /boot still holds rather than destroying a bootable entry.
          [ -e "$src" ] || continue
          # ponytail: size comparison, not a hash. Truncation is the failure
          # mode this actually sees, and hashing every kept generation would
          # read ~350MB on every rebuild. Move to sha256 if silent bit rot
          # ever turns up.
          if [ "$(${pkgs.coreutils}/bin/stat -c%s "$f")" = "$(${pkgs.coreutils}/bin/stat -c%s "$src")" ]; then
            continue
          fi
          echo "install-grub: /boot copy of $n is corrupt, restoring from $src"
          ${pkgs.coreutils}/bin/cp "$src" "$f.tmp"
          ${pkgs.coreutils}/bin/sync "$f.tmp"
          ${pkgs.coreutils}/bin/mv "$f.tmp" "$f"
        done

        # Orphaned clusters fsck salvaged out of a truncated kernel. Nothing
        # reads them and they cost 84MB of a 1GB partition.
        ${pkgs.coreutils}/bin/rm -f /boot/FSCK*.REC

        # The other half of the fix: flush the ESP now, so the next hard reset
        # cannot truncate a kernel this very rebuild just wrote.
        ${pkgs.coreutils}/bin/sync -f /boot
      '';
    };

    # lanzaboote installs a systemd-boot-compatible EFI stub signed with our own
    # PKI, so the firmware refuses any boot chain we did not produce. It signs at
    # activation time: with no keys in /var/lib/sbctl, `nixos-rebuild switch`
    # fails during bootloader install and leaves the installed bootloader
    # untouched — a missing key bundle cannot by itself brick the machine.
    lanzaboote = {
      enable = secureBoot;
      pkiBundle = "/var/lib/sbctl";
      # No manual key steps, on a fresh install or here. With no keys yet,
      # generate-sb-keys creates them at first boot (allowUnsigned follows this,
      # so the install itself does not need them). prepare-sb-auto-enroll then
      # writes PK/KEK/db .auth files to /boot/loader/keys/auto and re-signs the
      # ESP; systemd-boot enrolls them by itself on any boot where the firmware
      # is in Setup Mode. Microsoft's keys stay in (includeMicrosoftKeys is the
      # default): the RX 9060 XT's option ROM is Microsoft-signed, and without
      # them there is no display. What is left is firmware-only: docs/
      # physical-security.md section 2a.
      autoGenerateKeys.enable = true;
      autoEnrollKeys.enable = true;
    };

    # lanzaboote takes systemd-boot's place; both cannot install at once. It
    # still reads the systemd-boot options below for the loader it generates.
    loader.systemd-boot.enable = lib.mkForce false;
    loader.systemd-boot.configurationLimit = 5;
    loader.efi.canTouchEfiVariables = secureBoot;

    supportedFilesystems.ntfs = true;

    # The first btrfs mount request_module()s crc32c; that modprobe then waits
    # ~1.3 s on ftrace_lock while amdgpu loads. Preloaded, /nix mounts at once.
    initrd.kernelModules = ["crc32c_cryptoapi"];

    kernelParams = [
      "quiet"
      # The impermanence bind mounts after switch-root trip the 5/s default.
      "SYSTEMD_DEFAULT_MOUNT_RATE_LIMIT_BURST=64"
      # PID 1 otherwise probes /dev/console (333 ms timeouts) in initrd and after
      # switch-root; 80x25 is tty0 before fbcon takeover (docs/performance-budget.md).
      "TERM=linux"
      "systemd.tty.rows.console=25"
      "systemd.tty.columns.console=80"
    ];

    # init_on_free=1 zeroes all 64 GiB at boot; without deferred page init
    # that runs on one core before SMP (3.83 s). Deferred, it runs on every
    # core after SMP. Costs a local kernel build (no binary cache).
    kernelPatches = [
      {
        name = "deferred-struct-page-init";
        patch = null;
        structuredExtraConfig.DEFERRED_STRUCT_PAGE_INIT = lib.kernel.yes;
      }
      # Loading amdgpu checked each of its ~15k ftrace records with a linear scan of
      # its ~61k symbols (~1.3 s in the initrd); this binary-searches a sorted copy, same result.
      {
        name = "ftrace-module-kallsyms";
        patch = ./_ftrace-module-kallsyms.patch;
      }
    ];

    # No menu: boot the default at once (~1s per boot). Hold Space during boot,
    # or `systemctl reboot --boot-loader-menu=10`, to pick another generation.
    loader.timeout = 0;

    kernel.sysctl = {
      # Keep directory/inode caches over page cache: with 62 GiB a file lookup
      # (every program launch does thousands) should not go back to the disk.
      "vm.vfs_cache_pressure" = 50;

      # Flush dirty write buffers sooner to keep active page cache lean
      "vm.dirty_background_ratio" = 5;
      "vm.dirty_ratio" = 10;

      # Disable watermark boost to eliminate kernel memory allocation spikes and fragmentation
      "vm.watermark_boost_factor" = 0;

      # Single-page cluster for compressed ZRAM swap
      "vm.page-cluster" = 0;

      # zram is the only swap while running (data-sleep.nix's swapfile is
      # for suspend): swapping to
      # compressed RAM is cheaper than dropping page cache (ArchWiki zram).
      "vm.swappiness" = 150;
    };
  };
}
