{
  flake.nixosModules.kdeconnect = {
    programs.kdeconnect.enable = true;
    # Its ports (TCP/UDP 1714-1764) on the wired LAN only, not on every
    # interface (the Mullvad tunnel, podman bridges).
    programs.kdeconnect.openFirewall = false;
    networking.firewall.interfaces.eno1 = let
      range = [
        {
          from = 1714;
          to = 1764;
        }
      ];
    in {
      allowedTCPPortRanges = range;
      allowedUDPPortRanges = range;
    };

    # Pairing keys and trusted devices.
    persistence.data.directories = [".config/kdeconnect"];
  };
}
