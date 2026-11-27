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

      # Cubi (CalaKuad1/Minecraft-Local-Server-GUI): desktop GUI that installs
      # and runs local Java servers (vanilla, Paper, Fabric, Forge, NeoForge).
      packages.cubi = let
        pname = "cubi";
        version = "2.0.2";
        src = pkgs.fetchurl {
          url = "https://github.com/CalaKuad1/Minecraft-Local-Server-GUI/releases/download/v${version}/Cubi-${version}.AppImage";
          hash = "sha256-9w4wjIvmt9s1Tv8TMM5AEJqYS+j3Yw4rthbRfU/zd34=";
        };
        contents = pkgs.appimageTools.extract {inherit pname version src;};
      in
        pkgs.appimageTools.wrapType2 {
          inherit pname version src;
          extraInstallCommands = ''
            install -Dm444 ${contents}/*.desktop -t $out/share/applications
            substituteInPlace $out/share/applications/*.desktop --replace-fail 'Exec=AppRun' 'Exec=cubi'
            install -Dm444 ${contents}/minecraft-server-gui.png -t $out/share/icons/hicolor/512x512/apps
          '';
        };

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
      packages.install = pkgs.writeShellApplication {
        name = "mujo-install";
        runtimeInputs = with pkgs; [
          gum
          inputs.disko.packages.${system}.disko
          nixos-install-tools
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
        ];
        runtimeEnv.MUJO_FLAKE = "${self}";
        meta.mainProgram = "mujo-install";
        text = builtins.readFile ../../nixos/hosts/generic/install.sh;
      };
    };
  };
}
