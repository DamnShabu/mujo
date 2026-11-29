# nixos

NixOS system configuration for mujō, organized into domain subfolders.

`flake.nix` uses `importTree` to auto-import every `.nix` file under `nixos/` without a leading `_`. Files starting with `_` are fragments skipped by `importTree` and imported explicitly by a parent module.

## Contents

| Folder | What it does |
| :--- | :--- |
| [apps/](apps/README.md) | Per-application integrations, Flatpak, `pi` extensions, `tryx`, and `vm-mcp`. |
| [core/](core/README.md) | Base options, user identity, impermanence, Nix daemon, `hjem`, and override loader. |
| [desktop/](desktop/README.md) | Wayland desktop session, GTK, `yami` shell patches, `keyd`, Plymouth, and welcome wizard. |
| [hosts/](hosts/README.md) | Host definitions (`main` workstation and `generic` installer target), disko, and checks. |
| [overrides/](overrides/README.md) | Machine-local drop-in modules (`*.nix` auto-imported; `*.disabled` ignored). |
| [security/](security/README.md) | Modular hardening, LUKS2 data lock/sleep, `mujo-sentry`, and store verification. |
| [services/](services/README.md) | System and user services (PipeWire, Mullvad, Podman Minecraft, SearXNG). |

## Adding a module

1. Create a `.nix` file in the appropriate subfolder (no leading `_`).
2. Define `flake.nixosModules.<name>` inside it.
3. Add `self.nixosModules.<name>` to `hostCommon` or `hostMain` in `nixos/hosts/main/configuration.nix`.
4. Run `git add <file>` so the flake sees it before rebuilding or checking.

## See also

- [Repository guide](../docs/repo-guide.md)
- [Documentation index](../docs/README.md)
