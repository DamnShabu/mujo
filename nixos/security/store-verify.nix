# Offline tamper check for the unencrypted store (threat model A1).
#
# At every bootloader install, while the data is open, each bootable
# generation's closure is hashed (per store path: file types, modes, symlink
# targets, file contents) and the list is signed with a key that lives on the
# encrypted data volume, next to the Secure Boot keys. The signed initrd holds
# the public key and re-hashes the closure before anything from the disk runs:
# a mismatch stops the boot on a warning until Enter is pressed.
#
# Off until ./store-verify.pub exists (docs/physical-security.md §2c).
{
  flake.nixosModules.security-store-verify = {
    config,
    lib,
    pkgs,
    ...
  }: let
    pub = ./store-verify.pub;
    enforce = builtins.pathExists pub;
    dir = "nix/var/mujo-store";

    # stdin: store paths relative to the cwd (the root they live under).
    # stdout: "<sha256> <path>" per path, sorted.
    hash = pkgs.writeShellApplication {
      name = "mujo-store-hash";
      runtimeInputs = with pkgs; [coreutils findutils];
      text = ''
        if [ "''${1:-}" = one ]; then
          h=$({ find "$2" -printf '%y %m %p -> %l\n' | LC_ALL=C sort
                find "$2" -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
              } | sha256sum)
          echo "''${h%% *} $2"
          exit
        fi
        xargs -r -P"$(nproc)" -n1 "$0" one | LC_ALL=C sort -k2
      '';
    };

    # Run by the lzbt wrapper (hosts/main/_boot.nix) after install, with the
    # generation links lanzaboote was given.
    sign = pkgs.writeShellApplication {
      name = "mujo-store-sign";
      runtimeInputs = [pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.openssl config.nix.package hash];
      text = ''
        # No Secure Boot keys (a fresh install's first boot): nothing is signed yet.
        [ -e ${config.boot.lanzaboote.privateKeyFile} ] || exit 0
        key=${config.boot.lanzaboote.pkiBundle}/mujo-store.key
        if [ ! -e "$key" ]; then
          (umask 077; openssl genpkey -algorithm ed25519 -out "$key")
          echo "mujo-store: new signing key; put its public half in the repo:" >&2
          echo "  sudo openssl pkey -in $key -pubout > nixos/security/store-verify.pub" >&2
        fi
        cd /
        install -d -m 755 ${dir}
        # The bootable ones: lanzaboote installs the newest configurationLimit.
        for link in $(printf '%s\n' "$@" | grep '/system-[0-9]*-link$' | sort -V | tail -n ${toString config.boot.loader.systemd-boot.configurationLimit}); do
          top=$(readlink -f "$link")
          m=${dir}/''${top##*/}
          [ -e "$m.sig" ] && continue
          echo "mujo-store: signing $top" >&2
          { echo "closure $top"; nix-store -qR "$top" | sed 's|^/||' | mujo-store-hash; } > "$m.tmp"
          openssl pkeyutl -sign -inkey "$key" -rawin -in "$m.tmp" -out "$m.sig.tmp"
          mv "$m.tmp" "$m"
          mv "$m.sig.tmp" "$m.sig"
        done
        for s in ${dir}/*.sig; do
          [ -e "/nix/store/$(basename "$s" .sig)" ] || rm -f "$s" "''${s%.sig}"
        done
      '';
    };

    # Not errexit: every failure has to end in the warning, never in a
    # silently failed unit and a normal boot.
    verify = pkgs.writeShellApplication {
      name = "mujo-store-verify";
      bashOptions = [];
      runtimeInputs = with pkgs; [coreutils diffutils gnused openssl hash];
      text = ''
        cd /sysroot || exit 1
        closure=$(readlink /nixos-closure)
        m=${dir}/''${closure##*/}
        problem=
        if ! openssl pkeyutl -verify -pubin -inkey /etc/mujo-store.pub -rawin -in "$m" -sigfile "$m.sig" >/dev/null 2>&1; then
          problem="No valid signed manifest for $closure."
        elif [ "$(head -n1 "$m")" != "closure $closure" ]; then
          problem="The manifest belongs to another generation."
        else
          { echo "closure $closure"; tail -n +2 "$m" | cut -d' ' -f2 | mujo-store-hash; } > /run/mujo-store.actual
          if ! cmp -s "$m" /run/mujo-store.actual; then
            problem="Changed store paths:
        $(diff "$m" /run/mujo-store.actual | sed -n 's/^[<>] [0-9a-f]* /  /p' | sort -u)"
          fi
        fi
        if [ -z "$problem" ]; then
          echo ok > /run/mujo-store-verify
          exit 0
        fi
        echo "TAMPERED: $problem" > /run/mujo-store-verify
        echo "$problem" >&2
        ${lib.optionalString config.boot.plymouth.enable "${config.boot.plymouth.package}/bin/plymouth quit"}
        {
          printf '\n\n  !!! SYSTEM FILES CHANGED SINCE THEY WERE SIGNED !!!\n\n%s\n\n' "$problem"
          printf '  Someone may have modified this disk. Do NOT type your password.\n'
          printf '  Shut down and check from a live USB (docs/physical-security.md 2c).\n\n'
          printf '  Press Enter to boot anyway.\n'
        } > /dev/tty1
        read -r _ < /dev/tty1
      '';
    };
  in
    lib.mkIf config.boot.lanzaboote.enable {
      system.build = {
        mujoStoreHash = hash;
        mujoStoreSign = sign;
        mujoStoreVerify = verify;
      };

      assertions = [
        {
          assertion = !config.system.nixos-init.enable;
          message = "store-verify reads /nixos-closure, which nixos-init does not create.";
        }
      ];

      boot.initrd.systemd.contents."/etc/mujo-store.pub" = lib.mkIf enforce {source = pub;};
      boot.initrd.systemd.services.mujo-store-verify = lib.mkIf enforce {
        description = "Verify the system closure against its signed manifest";
        wantedBy = ["initrd.target"];
        after = ["initrd-find-nixos-closure.service"];
        before = ["initrd.target"];
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = "/sysroot/nix/store";
        };
        serviceConfig = {
          Type = "oneshot";
          TimeoutStartSec = "infinity";
          ExecStart = lib.getExe verify;
        };
        # The initrd copies only what is listed: these scripts' PATH entries.
        path = [verify hash] ++ (with pkgs; [coreutils findutils diffutils gnused openssl]);
      };
    };
}
