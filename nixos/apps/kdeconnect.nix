{
  flake.nixosModules.kdeconnect = {
    # Also opens TCP/UDP 1714-1764 in the firewall.
    programs.kdeconnect.enable = true;

    # Pairing keys and trusted devices.
    persistence.data.directories = [".config/kdeconnect"];
  };
}
