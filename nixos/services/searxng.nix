{
  # SearXNG in rootless podman: the backend of pi's web_search tool
  # (apps/pi-searxng-search.ts). Socket-activated, so it costs nothing until
  # a search: the first connection to 127.0.0.1:8888 starts the container
  # (and pulls the image, the very first time), systemd-socket-proxyd
  # forwards to it, and both stop after 10 idle minutes.
  #
  #   curl 'http://127.0.0.1:8888/search?q=nixos&format=json'
  #   journalctl --user -u searxng
  #
  # Never before the unlock (security/data-lock.nix): the image lives on the
  # data volume, and nothing of this user's runs on the empty home.
  flake.nixosModules.searxng = {
    config,
    lib,
    pkgs,
    ...
  }: let
    user = config.preferences.user.name;
    podman = "${config.virtualisation.podman.package}/bin/podman";
    port = 8888; # proxied, what clients use
    backend = 8889; # the container's
    # Pinned by digest: a tag is whatever the registry serves today.
    # Update: podman pull docker.io/searxng/searxng:latest, then podman images --digests.
    image = "docker.io/searxng/searxng:latest@sha256:a7fc607aa6723f5a8982105bcc5ffba4d1b9fc7c6922a31a88d6e4cba49ef12a";
    # json for pi; no limiter or image proxy on a loopback-only instance.
    # POST: the search page sends queries in the body, so they stay out of
    # URLs, browser history and Referer headers (pi's GET still works).
    # ponytail: wikipedia/wikidata/osm engines stay off (they want a
    # general.contact_url, sent to the operator in the User-Agent).
    settings = pkgs.writeText "searxng-settings.yml" ''
      use_default_settings: true
      server:
        limiter: false
        image_proxy: false
        public_instance: false
        method: "POST"
      search:
        formats: [html, json]
    '';
    start = pkgs.writeShellScript "searxng-start" ''
      # A fresh secret per start: it only signs this instance's own cookies.
      export SEARXNG_SECRET=$(head -c 32 /dev/urandom | base64)
      exec ${podman} run --rm --replace --name searxng \
        --user searxng --cap-drop=all --security-opt no-new-privileges \
        --network pasta:--no-map-gw -p 127.0.0.1:${toString backend}:8080 \
        -e SEARXNG_SECRET -v ${settings}:/etc/searxng/settings.yml:ro \
        ${image}
    '';
    ready = pkgs.writeShellScript "searxng-ready" ''
      for _ in $(seq 150); do
        ${lib.getExe pkgs.curl} -sf -o /dev/null http://127.0.0.1:${toString backend}/healthz && exit 0
        sleep 0.2
      done
      exit 1
    '';
  in {
    systemd.user.sockets.searxng-proxy = {
      wantedBy = ["sockets.target"];
      unitConfig.ConditionUser = user;
      listenStreams = ["127.0.0.1:${toString port}"];
    };

    systemd.user.services.searxng-proxy = {
      description = "SearXNG socket proxy";
      requires = ["searxng.service"];
      after = ["searxng.service"];
      serviceConfig.ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd --exit-idle-time=10min 127.0.0.1:${toString backend}";
    };

    systemd.user.services.searxng = {
      description = "SearXNG metasearch";
      # newuidmap/newgidmap for rootless podman.
      path = ["/run/wrappers"];
      unitConfig = {
        ConditionPathExists = "!/run/mujo/data-locked";
        # stops with the proxy, once it idles out
        StopWhenUnneeded = true;
      };
      serviceConfig = {
        ExecStart = start;
        ExecStartPost = ready;
        ExecStop = "${podman} stop searxng";
        # The first start pulls the image.
        TimeoutStartSec = "5min";
      };
    };
  };
}
