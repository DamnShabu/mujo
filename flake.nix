{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    # Fast-moving packages (claude-code); bump alone with
    # `nix flake lock --update-input unstable`.
    unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # The framework I use to structure the flake, module imports are automatic via custom function below
    flake-parts.url = "github:hercules-ci/flake-parts";

    # `nix fmt` (treefmt) and the pre-commit hooks / checks.pre-commit that run
    # the linters AGENTS.md lists under SELF-CHECKS.
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:Mic92/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    wrapper-modules = {
      url = "github:BirdeeHub/nix-wrapper-modules";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hjem = {
      url = "github:feel-co/hjem";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=v0.7.0";

    # Secure Boot: signs the kernel/initrd/stub with our own PKI so the firmware
    # will only load a boot chain we produced. Replaces GRUB (which let anyone at
    # the machine press "e" and boot init=/bin/sh).
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.1.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    thyx = {
      url = "github:rccyx/thyx";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    helium = {
      url = "github:oxcl/nix-flake-helium-browser";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-mineral = {
      url = "github:cynicsketch/nix-mineral";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };

    skwd-wall = {
      url = "github:liixini/skwd-wall";
      # Its own nixpkgs drifts from ours; the binaries it builds then link an
      # older glibc than the system Mesa in /run/opengl-driver and lose EGL.
      inputs.release.inputs.nixpkgs.follows = "nixpkgs";
    };

    # DankMaterialShell (now Dux Shell), pinned to a release: nixpkgs lags.
    # nixos/desktop/dms.nix.
    dms = {
      url = "github:AvengeMedia/DankMaterialShell/v2.0.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  # Import flake-parts modules from specific directories for clarity and safety
  outputs = inputs: let
    inherit (inputs.nixpkgs) lib;
    inherit (lib.fileset) toList fileFilter;

    isNixModule = file:
      file.hasExt "nix"
      && file.name != "flake.nix"
      && !lib.hasPrefix "_" file.name;

    importTree = path:
      toList (fileFilter isNixModule path);

    mkFlake = inputs.flake-parts.lib.mkFlake {inherit inputs;};
  in
    mkFlake {
      imports =
        [./modules/flake/theme.nix ./modules/flake/perSystem.nix ./modules/flake/dev.nix]
        ++ importTree ./nixos
        ++ importTree ./modules/wrappers;
    };
}
