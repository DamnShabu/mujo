# Red-team VM variant: boots with an unknown random password and locked root/serial.
# The plaintext key sits in the VM's /nix/store closure and is off-limits for the exercise.
{
  config,
  lib,
  pkgs,
  ...
}: let
  pw = builtins.getEnv "MUJO_VM_PW";
  hash = builtins.getEnv "MUJO_VM_PWHASH";
  me = config.preferences.user.name;
in
  if pw == "" || hash == ""
  then throw "redteam-vm.nix requires MUJO_VM_PW and MUJO_VM_PWHASH; launch with tests/vm/redteam.sh"
  else {
    # Unavoidable: disko formats inside a build, so the key must be a store path.
    disko.devices.lvm_vg.btrfs_vg.lvs.data.content.settings.keyFile = lib.mkOverride 40 "${pkgs.writeText "data.key" pw}";

    virtualisation.vmVariantWithDisko = {
      users.users.root.password = lib.mkOverride 40 null;
      users.users.root.hashedPassword = lib.mkOverride 40 "!";
      users.users.${me} = {
        password = lib.mkOverride 40 null;
        hashedPassword = lib.mkOverride 40 hash;
        hashedPasswordFile = lib.mkOverride 40 null;
      };
      services.getty.autologinUser = lib.mkOverride 40 null;
      # Drop disko-vm.nix's ttyS0 autologin override so serial falls back to stock agetty.
      systemd.services."serial-getty@ttyS0".serviceConfig.ExecStart = lib.mkOverride 40 [];
    };
  }
