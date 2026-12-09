# modules/

Flake-level wiring and standalone program wrappers. `modules/flake/` is imported directly by `flake.nix`; `modules/wrappers/` is auto-imported by `importTree` and built with `nix-wrapper-modules`.

## modules/flake/

| File | What it does |
| :--- | :--- |
| `dev.nix` | Configures `treefmt` (`alejandra`), `git-hooks` (`deadnix`, `shellcheck`, `treefmt`), and `devShells.default`. |
| `perSystem.nix` | Exports vendored packages (`pi-coding-agent`, patched `git`, `monocraft-nerd`, `install`, `install-tools`) and the `cache-push` app. |
| `theme.nix` | Defines the shared `self.theme.base00`–`base0F` color palette. |

## modules/wrappers/

| File | What it does |
| :--- | :--- |
| `environment.nix` | Defines `flake.wrappers.environment`, bundling `fish` with core CLI tools and `git`. |
| `fish.nix` | Defines `flake.wrappers.fish` with git prompt glyphs and live yami palette reloading. |
| `foot.nix` | Defines `flake.wrappers.foot` terminal settings (`Monocraft`, 8 px padding, translucent dark alpha, yami color include). |
| `niri/niri.nix` | Defines `flake.wrappers.niri` compositor config, keybinds, and `yami-niri` / agent-seat patches. |
| `niri/niri-settings.json` | Output layout and input settings folded into `niri.nix` (written by yami's settings UI). |
| `niri/niri-agent-seat.patch` | Adds a second `wl_seat` (`agent`) and `AgentSeat` IPC to `niri` for isolated agent input. |
| `niri/niri-fullscreen-capture-cursor.patch` | Clamps pointer movement to the active output when a fullscreen window is open. |
| `niri/xwayland-satellite-first-seat.patch` | Restricts `xwayland-satellite` to the first `wl_seat` so the `agent` seat does not hijack XWayland focus. |

## See also

- [Repository guide](../docs/repo-guide.md)
- [Development guide](../docs/development.md)
