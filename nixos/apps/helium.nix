{inputs, ...}: {
  flake.nixosModules.helium = {pkgs, ...}: {
    nixpkgs.overlays = [
      inputs.helium-flake.overlays.default
      # Its bundled fonts.conf lists CJK sans and serif; sans alone covers CJK (-55 MiB).
      # No chromedriver (-27 MiB): pi's browser drives it over CDP.
      (_: prev: {
        helium =
          (prev.helium.override {
            noto-fonts-cjk-serif = prev.noto-fonts-cjk-sans;
            flags = ["--disable-crash-reporter"];
          }).overrideAttrs (o: {
            postFixup = (o.postFixup or "") + "find $out -name 'chromedriver*' -delete\n";
          });
      })
    ];
    environment.systemPackages = [pkgs.helium];

    persistence.data.directories = [".config/net.imput.helium"];
    persistence.cache.directories = [".cache/net.imput.helium"];
  };
}
