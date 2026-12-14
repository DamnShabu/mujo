{...}: {
  # Tactics from the "OPSEC iceberg" checklist that fit a desktop config.
  # What is covered elsewhere, and what was left out and why, is in
  # docs/opsec.md.
  flake.nixosModules.security-opsec = {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.security.mujo;

    # PRNU: every camera sensor leaves its own faint noise pattern in each
    # photo, and it survives metadata scrubbing. Shrinking, adding noise and
    # recompressing weakens it a lot; it is not a guarantee against a lab
    # that holds other photos from the same camera.
    photo-anon = pkgs.writeShellApplication {
      name = "mujo-photo-anon";
      runtimeInputs = [pkgs.imagemagick pkgs.coreutils];
      text = ''
        usage() {
          echo "usage: mujo-photo-anon [-s PERCENT] PHOTO..." >&2
          echo "  Saves NAME.anon.jpg beside each photo: scaled to PERCENT (default 50)," >&2
          echo "  light noise added, recompressed, every tag stripped. The original is kept." >&2
          exit 2
        }
        scale=50
        while getopts s:h opt; do
          case $opt in
            s) scale=$OPTARG ;;
            *) usage ;;
          esac
        done
        shift $((OPTIND - 1))
        [ $# -gt 0 ] || usage
        case $scale in
          "" | *[!0-9]*) usage ;;
        esac
        if [ "$scale" -lt 10 ] || [ "$scale" -gt 90 ]; then
          echo "mujo-photo-anon: -s takes 10 to 90" >&2
          exit 2
        fi

        rc=0
        for f in "$@"; do
          if [ ! -f "$f" ]; then
            echo "mujo-photo-anon: $f: not a file" >&2
            rc=1
            continue
          fi
          out="''${f%.*}.anon.jpg"
          if [ -e "$out" ]; then
            echo "mujo-photo-anon: $out already exists, skipped" >&2
            rc=1
            continue
          fi
          # [0]: the first frame/page only. -auto-orient before -strip, or
          # the rotation tag goes and the photo comes out sideways.
          if magick "''${f}[0]" -auto-orient -resize "$scale%" \
            -attenuate 0.4 +noise Gaussian \
            -strip -sampling-factor 4:2:0 -quality 85 "$out"; then
            echo "$out"
          else
            rm -f "$out"
            rc=1
          fi
        done
        exit "$rc"
      '';
    };
  in {
    options.security.mujo.opsec = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.enable;
        description = "Volatile logs and the opsec tool set (docs/opsec.md).";
      };

      volatileLogs = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Keep the journal and /var/log in RAM only.

          /persist/system is not encrypted, so a persisted journal is a
          readable timeline for anyone holding the disk: every boot, unlock
          attempt, Wi-Fi network, USB device, VPN server and program start,
          with times. journald's binary files cannot be scrubbed line by line
          either. Volatile logs vanish at power-off, like the rest of /.

          The cost: `journalctl -b -1` is gone, so a crash or failed boot
          leaves no trace after the reboot. Set this to false while chasing one.
          impermanence.nix stops persisting /var/log when this is on.
        '';
      };

      tools = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Install Tor Browser (every user looks the same, and its profile
          lives in the tmpfs home, so it is gone at reboot), age and minisign
          (encrypted, signed backups without PGP), and mujo-photo-anon
          (weakens a photo's camera-sensor fingerprint).
        '';
      };
    };

    config = lib.mkIf (cfg.enable && cfg.opsec.enable) (lib.mkMerge [
      (lib.mkIf cfg.opsec.volatileLogs {
        services.journald.settings.Journal = {
          Storage = "volatile";
          # RAM, not disk: /run is a tmpfs sized from memory.
          RuntimeMaxUse = "200M";
        };
      })

      (lib.mkIf cfg.opsec.tools {
        environment.systemPackages = [
          pkgs.tor-browser
          pkgs.age
          pkgs.minisign
          photo-anon
        ];
      })
    ]);
  };
}
