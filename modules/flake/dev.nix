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
      gitleaks = {
        enable = true;
        name = "gitleaks";
        entry = "${pkgs.gitleaks}/bin/gitleaks git --staged --no-banner";
        pass_filenames = false;
      };
      no-bidi-unicode = {
        enable = true;
        name = "no-bidi-unicode";
        types = ["text"];
        entry = toString (pkgs.writeShellScript "no-bidi-unicode" ''
          ! LC_ALL=C.UTF-8 ${pkgs.gnugrep}/bin/grep -IHnP '[\x{200B}-\x{200F}\x{202A}-\x{202E}\x{2066}-\x{2069}\x{FEFF}]' "$@"
        '');
      };
    };

    devShells.default = pkgs.mkShell {
      # The hook execs pre-commit (and its bash/python) by store path; rooted
      # beside the config symlink, or the next GC breaks every commit.
      shellHook =
        config.pre-commit.installationScript
        + ''
          nix-store --add-root "$(git rev-parse --git-common-dir)/pre-commit-gcroot" --realise ${config.pre-commit.settings.package} >/dev/null
        '';
      packages = config.pre-commit.settings.enabledPackages;
    };
  };
}
