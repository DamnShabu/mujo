# nixos/services

System and user-level service modules for audio, VPN, local search, and containerized game servers.

## Contents

| File | What it does |
| :--- | :--- |
| `minecraft/minecraft.nix` | Runs per-server rootless Podman Minecraft containers (`minecraft@<name>`) with `playit.gg`. |
| `minecraft/mujo-mc.sh` | `gum` TUI (`mujo-mc`) to manage Minecraft servers, JVM args, RCON, and `playit` tunnels. |
| `mullvad.nix` | Enables `mullvad-daemon`, merges declarative settings, and provides `yami-mullvad` login helper. |
| `pipewire.nix` | Configures PipeWire, ALSA/PulseAudio compat, `deepfilternet`, and 48 kHz/512-quantum defaults. |
| `searxng.nix` | Socket-activated rootless Podman SearXNG on `127.0.0.1:8888` for `pi`'s `web_search` tool. |

## See also

- [Repository guide](../../docs/repo-guide.md)
- [Privacy & metadata model](../../docs/privacy-model.md)
