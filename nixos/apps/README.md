# nixos/apps

Per-application NixOS modules, Flatpak declarations, `pi` coding agent extensions/patches, and standalone app helpers.

## Contents

| File | What it does |
| :--- | :--- |
| `brave-origin.nix` | Installs `pkgs.brave-origin`, writes its managed privacy policies, and persists `.config/BraveSoftware` and `.cache/BraveSoftware`. |
| `catalog.json` | App catalog offered by the welcome wizard and consumed by `picked.nix`. |
| `discord.nix` | Installs `dev.vencord.Vesktop` via Flatpak with Wayland and GPU-only overrides. |
| `flatpak.nix` | Configures Flathub, base Flatpak packages (`Zed`, `Warehouse`, `PrismLauncher`), and weekly updates. |
| `gaming.nix` | Configures GameMode, `gamescope`, `mangohud`, and `wfhelper` AppImage wrapper. |
| `herdr.nix` | Installs `herdr` terminal multiplexer with generated read-only `herdr-config.toml`. |
| `metadata-scrub.nix` | Installs `mat2`, `exiftool` and `mujo-scrub` (CLI plus an "Open With > Remove metadata" entry) that saves metadata-free copies, plus a clipboard watcher that scrubs copied files automatically. |
| `pi-agents/` | Agent prompt files (`researcher.md`, `scout.md`, `worker.md`) for `agy` subagents. |
| `pi-agy-on-stop-check.py` | Offline self-check for `pi-agy-on-stop.py`. |
| `pi-agy-on-stop.py` | `agy` Stop hook that hands subagent results back to `pi` via `PI_AGY_SENTINEL`. |
| `pi-herdr-name.ts` | `pi` extension that names the current `herdr` pane after the session's task. |
| `pi-minimal-ui.ts` | `pi` extension rendering tool rows with a thin status gutter instead of full boxes. |
| `pi-orchestrator.ts` | `pi` extension instructing the top-level agent to delegate via `subagent`. |
| `pi-quiz-tex.ts` | Inline LaTeX-to-Unicode converter appended to `pi-learn`'s `quiz.ts`. |
| `pi-searxng-search.ts` | Replaces Google Custom Search with local SearXNG in `pi-config`'s `web-search`. |
| `pi-subagents-agy.patch` | Patches `pi-interactive-subagents` to spawn `agy` in `herdr` panes. |
| `pi-subagents-herdr.patch` | Patches `pi-interactive-subagents` error messages to mention `herdr` alongside `tmux`. |
| `pi-subagents-minimal.patch` | Patches `pi-interactive-subagents` UI blocks to use minimal gutter styling. |
| `pi-vm-test.ts` | `pi` extension running `tests/vm/` scripts detached with per-line timing reports. |
| `pi.nix` | Wires `pi-coding-agent`, extensions, `pi-agents/`, patches, and `PI_AGY_SENTINEL` hook. |
| `picked.json` | App IDs selected in the welcome wizard (read by `picked.nix`). |
| `picked.nix` | Installs Nix/Flatpak packages and persistence paths for entries in `picked.json`. |
| `steam.nix` | Installs Flatpak Steam, runtime Vulkan layers, and udev rules without `/dev/uinput`. |
| `tryx.nix` | Packages `tryx-panel` and enables its `systemd.user` service for the cooler display. |
| [tryx/](tryx/README.md) | GTK4/libusb control panel (`panel.py`) and wire-format self-check (`check.py`). |
| `virt.nix` | Configures session `libvirt` (`qemu:///session`), `qemu-jail` (`bwrap`), and 3D `virtio-gpu`. |
| [vm-mcp/](vm-mcp/README.md) | `mujo-vm-mcp` MCP server for driving throwaway `tests/vm/` QEMU VMs. |

## See also

- [Repository guide](../../docs/repo-guide.md)
- [Development guide](../../docs/development.md)
