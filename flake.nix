{
  nixConfig = {
    extra-substituters = ["https://mujo-cache.cachix.org"];
    extra-trusted-public-keys = ["mujo-cache.cachix.org-1:pvCCwbg/5/Q9rk21HuDABa+X+jApd/4Rm47f74MJvhs="];
  };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    # Fast-moving packages (pi-coding-agent); bump alone with
    # `nix flake lock --update-input unstable`.
    unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # pi's preset (nixos/apps/pi.nix): copied pieces, not pi packages, so
    # nothing is installed with npm at runtime.
    pi-config = {
      url = "github:amosblomqvist/pi-config";
      flake = false;
    };
    pi-interactive-subagents = {
      url = "github:amosblomqvist/pi-interactive-subagents";
      flake = false;
    };
    pi-learn = {
      url = "github:amosblomqvist/learn";
      flake = false;
    };
    ponytail = {
      url = "github:DietrichGebert/ponytail";
      flake = false;
    };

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
      # Only its home-manager module wants it; this repo uses hjem.
      inputs.home-manager.follows = "";
    };
    disko = {
      url = "github:nix-community/disko";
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
      inputs.pre-commit.follows = "git-hooks";
    };

    # Pinned to a rev: it sets kernel and sysctl policy as root, and a branch
    # changed that on every `nix flake update`. Bump by hand, read the diff.
    nix-mineral = {
      url = "github:cynicsketch/nix-mineral/f51b73450de0ee5367e4a38d8ae96bc1c17c347f";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };

    # yami, the shell for now (nixos/desktop/yami.nix). Pinned to a rev: a
    # young single-maintainer repo that supplies the lock screen (it gets the
    # data's password), the greeter, the polkit agent and a NixOS module, so
    # `nix flake update` must not move it unread. To bump: read the diff,
    # then change the rev here.
    yami = {
      url = "github:Trendorin/yami/dad643915fc4048df8b4005acc3ff8eab15b610a";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # yami's niri: patches for niri v26.04 and the smithay it pins, built
    # in modules/wrappers/niri.nix. Pinned to a rev for the same reason as yami.
    yami-niri = {
      url = "github:Trendorin/yami-niri/b2fd6f6df7b088c74bdf357ad9d679aef78ec527";
      flake = false;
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
