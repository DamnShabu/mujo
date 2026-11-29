# nixos/apps/vm-mcp

`mujo-vm-mcp` exposes an MCP server for booting, inspecting, and driving throwaway QEMU VMs from `tests/vm/`.

## Contents

| File | What it does |
| :--- | :--- |
| `check.py` | Offline self-check for pure helpers in `server.py` (no QEMU or sockets). |
| `server.py` | MCP server wrapping VM lifecycle, VNC input/screenshots, QMP, and serial test runs. |
| `vm-mcp.nix` | Defines `flake.nixosModules.vm-mcp` and packages `mujo-vm-mcp`. |

## See also

- [Development guide](../../../docs/development.md)
- [Security test suite](../../../docs/security-tests.md)
