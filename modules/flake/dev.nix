# Repo tooling, not host config.
#
#   nix fmt              treefmt (alejandra) over the tree
#   nix develop          installs the git pre-commit hook (.pre-commit-config.yaml)
#   nix flake check      checks.treefmt + checks.pre-commit run the same linters
#
# The hooks are the linters AGENTS.md lists under SELF-CHECKS that are silent
# today. statix is left out: its remaining warnings are the repo's
# repeated-key style, not defects.
{inputs, ...}: {
  imports = [
    inputs.treefmt-nix.flakeModule
    inputs.git-hooks.flakeModule
  ];

  perSystem = {
    config,
    pkgs,
    ...
  }: {
    treefmt = {
      projectRootFile = "flake.nix";
      programs.alejandra.enable = true;
    };

    pre-commit.settings.hooks = {
      treefmt = {
        enable = true;
        package = config.treefmt.build.wrapper;
      };
      deadnix.enable = true;
      shellcheck = {
        enable = true;
        args = ["-S" "warning"];
      };
      # The repo is public: refuse commits that carry a private key or a
      # token-shaped string before they reach history, where only a rewrite
      # and force-push can take them back out.
      detect-private-keys.enable = true;
      ripsecrets.enable = true;
    };

    devShells.default = pkgs.mkShell {
      shellHook = config.pre-commit.installationScript;
      packages = config.pre-commit.settings.enabledPackages;
    };
  };
}
