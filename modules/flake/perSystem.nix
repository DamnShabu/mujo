{inputs, ...}: {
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

      packages.claude-code = unstable.claude-code;

      packages.helium = inputs.helium.packages.${system}.default.overrideAttrs (old: {
        buildInputs = (old.buildInputs or []) ++ [pkgs.libpulseaudio];
        postFixup =
          (old.postFixup or "")
          + ''
            patchelf --add-rpath ${pkgs.libpulseaudio}/lib $out/opt/helium/helium
          '';
        preFixup =
          (old.preFixup or "")
          + ''
            gappsWrapperArgs+=(
              --prefix LD_LIBRARY_PATH : "${pkgs.libpulseaudio}/lib"
            )
          '';
      });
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
      # monocraft ships plain, no-ligature and nerd-patched .ttc files that all
      # claim the family "Monocraft"; keep only the nerd one so the family
      # always resolves to the variant with icon glyphs.
      packages.monocraft-nerd = pkgs.runCommand "monocraft-nerd-${pkgs.monocraft.version}" {} ''
        install -Dm444 ${pkgs.monocraft}/share/fonts/truetype/*-nerd-fonts-patched.ttc \
          $out/share/fonts/truetype/Monocraft-nerd-fonts-patched.ttc
      '';
    };
  };
}
