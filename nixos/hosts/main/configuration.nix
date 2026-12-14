{
  inputs,
  self,
  ...
}: {
  flake.nixosConfigurations.main = inputs.nixpkgs.lib.nixosSystem {
    specialArgs = {
      inherit inputs self;
    };
    modules = [
      self.nixosModules.hostMain
    ];
  };

  flake.nixosModules.hostCommon = {lib, ...}: {
    imports = [
      ./_boot.nix
      ./_networking.nix
      ./_hardware-and-services.nix
      ./_usbguard.nix

      self.nixosModules.base
      self.nixosModules.general
      self.nixosModules.desktop

      self.nixosModules.ui-overrides

      self.nixosModules.impermanence
      self.nixosModules.system-preferences

      self.nixosModules.flatpak

      self.nixosModules.pi
      self.nixosModules.vm-mcp
      self.nixosModules.herdr
      self.nixosModules.brave-origin
      self.nixosModules.metadata-scrub
      self.nixosModules.discord
      self.nixosModules.picked
      self.nixosModules.steam
      self.nixosModules.gaming
      self.nixosModules.user-config
      self.nixosModules.user
      self.nixosModules.mullvad
      self.nixosModules.minecraft
      self.nixosModules.searxng

      self.nixosModules.notifications
      self.nixosModules.yami
      self.nixosModules.welcome
      self.nixosModules.keyd

      # Mujo 2.0 Security Architecture Subsystems
      self.nixosModules.security-baseline
      self.nixosModules.security-kernel
      self.nixosModules.security-boot
      self.nixosModules.security-storage
      self.nixosModules.security-data-lock
      self.nixosModules.security-data-sleep
      self.nixosModules.security-sentry
      self.nixosModules.security-network
      self.nixosModules.security-users
      self.nixosModules.security-devices
      self.nixosModules.security-audit
      self.nixosModules.security-privacy
      self.nixosModules.security-opsec
      self.nixosModules.security-mineral
      self.nixosModules.security-store-verify

      self.nixosModules.plymouth

      # disko
      inputs.disko.nixosModules.disko
      self.diskoConfigurations.hostMain

      # flatpak management
      inputs.nix-flatpak.nixosModules.nix-flatpak
    ];

    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    programs.appimage.enable = true;
    programs.appimage.binfmt = true;

    system.stateVersion = "25.11";
  };

  flake.nixosModules.hostMain = {
    imports = [
      self.nixosModules.hostCommon
      ./_gpu.nix
      ./_main-hardware.nix
      self.nixosModules.tryx
      self.nixosModules.virt
    ];
  };
}
