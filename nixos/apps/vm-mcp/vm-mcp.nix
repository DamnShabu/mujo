{...}: {
  # MCP server `mujo-vm-mcp` for driving tests/vm/ throwaway QEMU VMs.
  # Self-check: python3 nixos/apps/vm-mcp/check.py (inside python3 with mcp, vncdotool, service-identity)
  flake.nixosModules.vm-mcp = {
    config,
    lib,
    pkgs,
    ...
  }: let
    vmMcp = pkgs.writers.writePython3Bin "mujo-vm-mcp" {
      libraries = with pkgs.python3Packages; [
        mcp
        vncdotool
        service-identity
      ];
      flakeIgnore = ["E501"];
    } (builtins.readFile ./server.py);
  in {
    config = lib.mkIf config.mujo.features.agents.enable {
      environment.systemPackages = [vmMcp];
    };
  };
}
