{...}: {
  networking = {
    # hostName and firewall.enable come from nixos/core/system-preferences.nix
    # (the Settings app's JSON). A second mkDefault here made any change there
    # a "conflicting definition values" build failure.

    # Wired-only (eno1): networkd DHCP replaces NetworkManager.
    networkmanager.enable = false;
    useNetworkd = true;
    useDHCP = true;

    # The router advertises IPv6 but no traffic actually routes: every global
    # IPv6 address resolves fine and then times out on connect (~1s each).
    # glibc returns AAAA first, so clients that connect serially instead of
    # doing Happy Eyeballs (e.g. Rust's ureq) burn ~3s per connection
    # before falling back to IPv4.
    #
    # RFC 3484 precedence table, glibc defaults except ::ffff:0:0/96, which is
    # raised above ::/0 so IPv4 sorts first. Setting this option replaces the
    # built-in table wholesale, hence the other rows.
    getaddrinfo.precedence = {
      "::1/128" = 50;
      "::/0" = 40;
      "2002::/16" = 30;
      "::/96" = 20;
      "::ffff:0:0/96" = 100;
    };
  };

  # all/default (security/network.nix) are 0, but eno1 came up with 1:
  # name it. The firewall drops ICMPv6 redirects anyway.
  boot.kernel.sysctl."net.ipv6.conf.eno1.accept_redirects" = 0;
}
