{...}: {
  flake.nixosModules.security-network = {
    config,
    lib,
    ...
  }: let
    cfg = config.security.mujo;
  in {
    config = lib.mkIf (cfg.enable && cfg.network.enable) {
      # firewall.enable is owned by nixos/core/system-preferences.nix (default
      # true); a second mkDefault here would conflict with the Settings toggle.
      networking.firewall = {
        allowPing = lib.mkDefault false;
        logRefusedConnections = lib.mkDefault true;
      };

      # Replace systemd-timesyncd (unauthenticated NTP) with chrony + NTS.
      services.timesyncd.enable = false;
      services.chrony = {
        enable = true;
        enableNTS = true;
        servers = [
          "time.cloudflare.com"
          "nts.netnod.se"
          "ptbtime1.ptb.de"
        ];
      };
      persistence.directories = [
        {
          directory = "/var/lib/chrony";
          user = "chrony";
          group = "chrony";
          mode = "0750";
        }
      ];

      boot.kernel.sysctl = {
        # Reverse Path Filtering: reject packets whose source address is not reachable via the interface they arrived on (anti-spoofing)
        "net.ipv4.conf.all.rp_filter" = 1;
        "net.ipv4.conf.default.rp_filter" = 1;

        # Ignore ICMP redirects to prevent routing table tampering
        "net.ipv4.conf.all.accept_redirects" = 0;
        "net.ipv4.conf.default.accept_redirects" = 0;
        "net.ipv6.conf.all.accept_redirects" = 0;
        "net.ipv6.conf.default.accept_redirects" = 0;

        # Do not send ICMP redirects
        "net.ipv4.conf.all.send_redirects" = 0;
        "net.ipv4.conf.default.send_redirects" = 0;

        # Not even redirects from the listed gateway; nix-mineral sets 1 at
        # mkOverride 900, which this plain assignment beats.
        "net.ipv4.conf.all.secure_redirects" = 0;
        "net.ipv4.conf.default.secure_redirects" = 0;

        # Reject IP source routed packets
        "net.ipv4.conf.all.accept_source_route" = 0;
        "net.ipv4.conf.default.accept_source_route" = 0;
        "net.ipv6.conf.all.accept_source_route" = 0;
        "net.ipv6.conf.default.accept_source_route" = 0;

        # Log martian packets (impossible IP addresses)
        "net.ipv4.conf.all.log_martians" = 1;
        "net.ipv4.conf.default.log_martians" = 1;

        # Enable SYN cookies against SYN flood denial of service
        "net.ipv4.tcp_syncookies" = 1;

        # Protect against TIME-WAIT assassination (RFC 1337)
        "net.ipv4.tcp_rfc1337" = 1;

        # Ignore bogus ICMP error responses
        "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
        "net.ipv4.icmp_ignore_bogus_error_responses" = 1;
      };
    };
  };
}
