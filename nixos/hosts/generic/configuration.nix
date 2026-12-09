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
      ({
        config,
        lib,
        ...
      }: {
        disko.devices.lvm_vg.btrfs_vg.lvs.root.size = lib.mkForce "40%VG";
        # The installer writes `false` into _machine.nix when Wi-Fi is declined.
        networking.wireless.iwd.enable = lib.mkDefault true;
        # Saved networks (the installer's too); plain, so Wi-Fi works before unlock.
        persistence.directories = lib.mkIf config.networking.wireless.iwd.enable ["/var/lib/iwd"];
        # nh picks nixosConfigurations.<hostname>: "main" (the default) would apply
        # that machine's hardware here.
        networking.hostName = "generic";
      })
    ];
  };
}
