# Boot nixosConfigurations.main as a REAL installed system, in a throwaway VM.
#
# Unlike `nixos-rebuild build-vm`, this runs disko for real: it formats disks to
# the layout in nixos/hosts/main/disko.nix, installs the system onto them, then
# boots that. So the tmpfs root, the btrfs subvolumes, the LVM volume group and
# the random-key swap are all exercised. That is the difference between a test
# that proves the storage model and one that quietly replaces it with ext4.
#
# NOT part of the flake. `tests/` is outside the importTree roots, so this file
# is only ever evaluated when you ask for it by path. See AGENTS.md > COMMANDS.
#
# What it does NOT test: the bootloader. qemu boots the kernel directly, so
# /boot stays empty and no system profile generation is created. Test failures
# about missing generations are artifacts of the method, not the config.
{
  config,
  lib,
  pkgs,
  ...
}: let
  tests = ./..;
  me = config.preferences.user.name;
in {
  # The real device is a 4 TB NVMe; the image only has to hold the ESP, swap and
  # enough btrfs for /persist. qcow2 is sparse, so this does not cost 40 GB.
  disko.devices.disk.main.imageSize = lib.mkForce "40G";
  disko.memSize = 6144;
  # The system LV is 512G on the real disk; the data LV takes the rest.
  disko.devices.lvm_vg.btrfs_vg.lvs.root.size = lib.mkForce "16G";
  # disko would ask for the data volume's password while it builds the image;
  # here it is "secretsecret", which the lock screen then opens it with.
  disko.devices.lvm_vg.btrfs_vg.lvs.data.content.settings.keyFile = "${pkgs.writeText "data.key" "secretsecret"}";

  # disko's image builder hands vmTools an aggregated module tree as `kernel`,
  # and current nixpkgs refuses that unless `kernelImage` names the bootable
  # file inside it. The tree no longer holds the image either, so the path
  # steps out of it to the kernel itself (qemu gets <tree>/../<kernel>/bzImage).
  # Scoped to the image builder so the system being installed is not rebuilt
  # against a patched nixpkgs.
  disko.imageBuilder.pkgs = let
    inherit (config.disko.imageBuilder.kernelPackages) kernel;
  in
    pkgs.extend (_final: prev: {
      vmTools = prev.vmTools.override {kernelImage = "../${baseNameOf "${kernel}"}/${kernel.target}";};
    });

  # Merged into the VM variant only, never into the base configuration.
  disko.tests.extraConfig = {
    # Flip to true for a QEMU window with the real niri/yami session
    # instead of a serial console in this terminal.
    virtualisation.graphics = lib.mkDefault false;

    # qemu-vm rebuilds fileSystems from virtualisation.fileSystems and drops
    # neededForBoot on /persist, so the initrd activation created every
    # persisted directory in the tmpfs *under* the mountpoint, and the real
    # /persist then came up with root-owned, systemd-created bind sources --
    # a whole class of first-boot failures the real host (neededForBoot = true,
    # nixos/core/impermanence/impermanence.nix) never has.
    virtualisation.fileSystems."/persist".neededForBoot = lib.mkForce true;
    virtualisation.cores = 4;
    # The image is installed here, never signed by the host's store key:
    # the boot-time store check (security/store-verify/store-verify.nix) would stop every
    # boot on its warning.
    boot.initrd.systemd.services.mujo-store-verify.enable = lib.mkForce false;
    virtualisation.qemu.options = ["-cpu host"];

    # The host reads its login hash from /persist/passwd, which a freshly
    # formatted disk does not have. This override exists only inside this VM --
    # the real machine's credentials are never touched.
    users.users.root.password = lib.mkForce "vmtest";
    # The same as the data volume's: one password opens both, as on the host.
    users.users.${me} = {
      hashedPasswordFile = lib.mkForce null;
      password = lib.mkForce "secretsecret";
    };
    # Autologin everywhere made Ctrl+Alt+F2 a root shell at the VM's keyboard.
    # asDropin: a full unit replaced the template (no StandardInput=tty, no
    # Restart=always), so agetty died on EPERM and the serial shell never came.
    systemd.services."serial-getty@ttyS0".overrideStrategy = "asDropin";
    systemd.services."serial-getty@ttyS0".serviceConfig.ExecStart = [
      ""
      "${lib.getExe' pkgs.util-linux "agetty"} --login-program ${config.services.getty.loginProgram} --issue-file /etc/issue:/etc/issue.d:/run/issue:/run/issue.d --autologin root %I --keep-baud $TERM"
    ];

    systemd.services.mujo-acceptance = {
      description = "Mujo security acceptance suite";
      wantedBy = ["multi-user.target"];
      after = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # As the user, not root: the suite asks whether an *unprivileged*
        # process can cross a boundary, and root crosses most of them by
        # definition. Run it as root and it reports breaches that are not real.
        User = me;
        Group = "users";
        StandardOutput = "journal+console";
        StandardError = "journal+console";
        WorkingDirectory = "/tmp";
      };
      # The system path, or every `command -v mujo-*` reports "not installed"
      # and the containment checks all skip into a falsely green run.
      environment.PATH =
        lib.mkForce
        "/run/wrappers/bin:/run/current-system/sw/bin:${lib.makeBinPath (with pkgs; [jq socat])}";
      script = ''
        # multi-user.target is reached before the autologin session exists, and
        # the sandbox checks need the user's session bus -- without it a
        # sandboxed GTK app cannot register and the suite reported a failure
        # that an interactive run never shows. Wait for the session.
        export XDG_RUNTIME_DIR=/run/user/$(id -u)
        for _ in $(seq 1 120); do
          [ -S "$XDG_RUNTIME_DIR/bus" ] && break
          sleep 1
        done
        echo "########## MUJO ACCEPTANCE START ##########"
        ${pkgs.bash}/bin/bash ${tests}/run-all-tests.sh || true
        echo "########## MUJO ACCEPTANCE END ##########"
      '';
    };
  };
}
