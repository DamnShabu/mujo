{
  inputs,
  self,
  ...
}: {
  flake.nixosConfigurations.generic = inputs.nixpkgs.lib.nixosSystem {
    specialArgs = {
      inherit inputs self;
    };
    modules = [
      self.nixosModules.hostCommon
      ./_machine.nix
      ({lib, ...}: {
        disko.devices.lvm_vg.btrfs_vg.lvs.root.size = lib.mkForce "40%VG";
        networking.wireless.iwd.enable = true;
      })
    ];
  };
}
