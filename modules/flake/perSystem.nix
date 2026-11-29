{
  inputs,
  self,
  ...
}: {
  imports = [
    inputs.wrapper-modules.flakeModules.wrappers
  ];

  config = {
    systems = [
      "aarch64-linux"
      "x86_64-linux"
    ];

    perSystem = {
      pkgs,
      system,
      ...
    }: let
      unstable = import inputs.unstable {
        inherit system;
        config.allowUnfree = true;
      };
    in {
      # `formatter` (`nix fmt`) is treefmt, from modules/flake/dev.nix.

      packages.pi-coding-agent = unstable.pi-coding-agent;

      # git 2.56.0 runs code from a hostile repo cloned with
      # --recurse-submodules (CVE-2026-111760) and overflows in merge
      # (CVE-2026-105437). Only the git on PATH: an overlay would rebuild
      # everything that builds with git.
      # ponytail: drop once nixpkgs' git is >= 2.56.1 (nixpkgs PR 586339).
      packages.git =
        if pkgs.lib.versionAtLeast pkgs.git.version "2.56.1"
        then pkgs.git
        else
          pkgs.git.overrideAttrs (_: rec {
            version = "2.56.1";
            src = pkgs.fetchurl {
              url = "https://www.kernel.org/pub/software/scm/git/git-${version}.tar.xz";
              sha256 = "0zv09b9mqx2h7i3h05i8fvd8jfb455skwdj0qvhx56sb4s4vzc7h";
            };
          });

      # monocraft ships plain, no-ligature and nerd-patched .ttc files that all
      # claim the family "Monocraft"; keep only the nerd one so the family
      # always resolves to the variant with icon glyphs.
      packages.monocraft-nerd = pkgs.runCommand "monocraft-nerd-${pkgs.monocraft.version}" {} ''
        install -Dm444 ${pkgs.monocraft}/share/fonts/truetype/*-nerd-fonts-patched.ttc \
          $out/share/fonts/truetype/Monocraft-nerd-fonts-patched.ttc
      '';

      # The script refuses anything but x86_64 itself (preflight).
      # What a stock NixOS live USB lacks for install.sh when it runs as a plain
      # script (installer/flake.nix); it fetches this in the background.
      packages.install-tools = pkgs.buildEnv {
        name = "mujo-install-tools";
        paths = with pkgs; [inputs.disko.packages.${system}.disko sbctl jq openssl gitMinimal mkpasswd];
      };

      packages.install = pkgs.writeShellApplication {
        name = "mujo-install";
        runtimeInputs = with pkgs; [
          inputs.disko.packages.${system}.disko
          nixos-install-tools
          jq
          mkpasswd
          git
          util-linux
          coreutils
          gnugrep
          gawk
          cryptsetup
          lvm2
          sbctl
          openssl
          curl
          kbd
        ];
        runtimeEnv = {
          MUJO_FLAKE = "${self}";
          MUJO_CONSOLE_FONT = "${pkgs.terminus_font}/share/consolefonts/ter-v16b.psf.gz";
          MUJO_BG = self.theme.base00;
          MUJO_MUTED = self.theme.base03;
          MUJO_DIM = self.theme.base04;
          MUJO_FG = self.theme.base05;
          MUJO_RED = self.theme.base08;
          MUJO_YELLOW = self.theme.base0A;
          MUJO_GREEN = self.theme.base0B;
          MUJO_CYAN = self.theme.base0C;
          MUJO_ACCENT = self.theme.base0D;
        };
        meta.mainProgram = "mujo-install";
        text = builtins.readFile ../../nixos/hosts/generic/install.sh;
      };

      apps = pkgs.lib.optionalAttrs (system == "x86_64-linux") {
        cache-push = {
          type = "app";
          program = pkgs.lib.getExe (pkgs.writeShellApplication {
            name = "mujo-cache-push";
            runtimeInputs = [pkgs.cachix];
            text = ''
              flake="''${1:-.}"
              # installer/ reads ../nixos/...: as a git flake, not a path: one
              if [ -d "$flake/.git" ]; then
                installer="git+file://$(realpath "$flake")?dir=installer"
              else
                installer="$flake?dir=installer"
              fi
              nix build --no-link --print-out-paths \
                "$flake#nixosConfigurations.generic.config.system.build.toplevel" \
                "$flake#packages.x86_64-linux.install" \
                "$flake#packages.x86_64-linux.install-tools" \
                "$installer" |
                cachix push mujo-cache
            '';
          });
        };
      };
    };
  };
}
