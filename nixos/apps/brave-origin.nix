{
  flake.nixosModules.brave-origin = {pkgs, ...}: {
    environment.systemPackages = [pkgs.brave-origin];

    # Managed policies (brave://policy lists what took effect). Shields'
    # fingerprinting protection is already on by default in Origin; these turn
    # off what still phones home and keep WebRTC from handing sites the LAN
    # address behind the Mullvad tunnel.
    environment.etc."brave/policies/managed/mujo-privacy.json".text = builtins.toJSON {
      WebRtcIPHandlingPolicy = "default_public_interface_only";
      MetricsReportingEnabled = false;
      BraveP3AEnabled = false;
      BraveStatsPingEnabled = false;
      BraveWebDiscoveryEnabled = false;
    };

    persistence.data.directories = [".config/BraveSoftware"];
    persistence.cache.directories = [".cache/BraveSoftware"];
  };
}
