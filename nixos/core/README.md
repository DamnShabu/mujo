# nixos/core

Foundational NixOS modules shared by all hosts: user identity, persistence scopes, Nix daemon settings, home file management, and local overrides.

## Contents

| File | What it does |
| :--- | :--- |
| `base.nix` | Declares `preferences.*` (user, locale, git) and `persistence.*` options. |
| `general.nix` | Creates the uid 1000 user, sets shell, disables HTML docs, and declares base `persistence.data` paths. |
| `hjem.nix` | Configures `hjem` for user dotfiles (`.gitconfig`) instead of `home-manager`. |
| `impermanence/impermanence.nix` | Maps `persistence.{data,cache,plain,}` scopes to `/persist/{userdata,usercache,userplain,system}`. |
| `nix.nix` | Configures flakes, `mujo-cache` substituter, `direnv`, `nh` cleanup, `nix-ld`, and Nix dev tools. |
| `system-preferences.nix` | Sets defaults for hostname, timezone, locale, firewall, OpenSSH, zram, and `security.mujo.*`. |
| `ui-overrides.nix` | Auto-imports every `*.nix` file in `nixos/overrides/`. |
| `user-config.nix` | Exports `XDG_*_DIR` session variables pointing into `$HOME`. |
| `user.nix` | Reads `nixos/core/username` to set `preferences.user.name`. |
| `username` | Single-line tracked file holding the login username for uid 1000. |

## See also

- [Repository guide](../../docs/repo-guide.md)
- [Storage model](../../docs/storage-model.md)
