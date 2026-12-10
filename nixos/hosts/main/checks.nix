# `nix flake check` walks flake outputs it recognises. nixosConfigurations is
# not one of them, so for as long as this file did not exist the host
# configuration was never evaluated by CI at all — it had in fact stopped
# evaluating (a sysctl collision in nixos/security/privacy.nix) without any
# check going red. Exposing the toplevel as a check closes that hole: an option
# conflict, a failed assertion or a broken module now fails `nix flake check`.
{
  self,
  lib,
  ...
}: {
  perSystem = {system, ...}: {
    checks = lib.optionalAttrs (system == "x86_64-linux") {
      hostMain = self.nixosConfigurations.main.config.system.build.toplevel;
      hostGeneric = self.nixosConfigurations.generic.config.system.build.toplevel;
      # Every installer choice flipped from its default (_machine.nix lines it
      # can write): a module that leans on a disabled feature fails here, not
      # on someone's install.
      hostGenericMinimal =
        (self.nixosConfigurations.generic.extendModules {
          modules = [
            {
              mujo.features = lib.genAttrs ["gaming" "minecraft" "searxng" "agents" "discord"] (_: {enable = false;});
              networking.wireless.iwd.enable = false;
              hardware.bluetooth.enable = true;
              services.mullvad-vpn.enable = false;
              # the open module compiles against this kernel (unfree: built locally)
              services.xserver.videoDrivers = ["nvidia"];
              hardware.nvidia.open = true;
              # a hybrid laptop: PRIME offload + RTD3 (nixos/desktop/nvidia.nix)
              hardware.nvidia.prime.intelBusId = "PCI:0:2:0";
              hardware.nvidia.prime.nvidiaBusId = "PCI:1:0:0";
            }
          ];
        })
        .config
        .system
        .build
        .toplevel;
      # Built, not just evaluated: a shellcheck finding in install.sh broke the
      # package while the flake check stayed green, and cache-push then pushed
      # nothing, so installs compiled yami from source.
      install = self.packages.${system}.install;
      installTools = self.packages.${system}.install-tools;
    };
  };
}
