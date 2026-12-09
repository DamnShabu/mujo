{...}: {
  flake.nixosModules.security-audit = {
    config,
    lib,
    ...
  }: let
    cfg = config.security.mujo;
  in {
    config = lib.mkIf (cfg.enable && cfg.audit.enable) {
      security.audit = {
        enable = lib.mkDefault true;
        rules = [
          # Monitor changes to authentication configuration
          "-w /etc/pam.d/ -p wa -k pam_changes"
          "-w /etc/shadow -p wa -k shadow_changes"
          "-w /etc/passwd -p wa -k passwd_changes"
          # Monitor sudoers configuration
          "-w /etc/sudoers -p wa -k sudoers_changes"
        ];
      };

      # Auditd service for event logging
      security.auditd.enable = lib.mkDefault true;

      # The scanners run on demand, not installed (vulnix alone is 175 MiB):
      #   nix run ~/nixconf#vulnix -- --system --whitelist /etc/mujo/vulnix-whitelist.toml
      #   nix run nixpkgs#lynis -- audit system --profile /etc/lynis/mujo.prf
      # vulnix misses what has no NVD CPE match for nixpkgs' names (openssl
      # 3.5.9's set, 2026-11): an SBOM through grype as well. grype cannot see
      # nixpkgs' backported patches, so triage each hit against the SBOM.
      #   nix run nixpkgs#sbomnix -- /run/current-system --cdx /tmp/sbom.json
      #   nix run nixpkgs#grype -- sbom:/tmp/sbom.json --only-fixed --fail-on high
      # tests/security/test-vulnerability-scan.sh already falls back to nix run.

      environment.etc."mujo/vulnix-whitelist.toml".source = ./vulnix-whitelist.toml;
      environment.etc."lynis/mujo.prf".source = ./lynis-mujo.prf;
    };
  };
}
