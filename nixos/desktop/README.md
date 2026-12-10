# nixos/desktop

Graphical session configuration: `niri` + `yami` shell, GTK theming, `keyd` input remapping, Plymouth boot splash, and the first-boot welcome wizard.

## Contents

| File | What it does |
| :--- | :--- |
| `desktop.nix` | Configures desktop packages, fonts, portals, `warm-page-cache`, and base graphics/firmware. |
| `gtk.nix` | Sets `adw-gtk3-dark`, `Colloid-Dark` icons, and `Bibata-Modern-Classic` cursor for GTK3/GTK4. |
| `keyd.nix` | Remaps `leftmeta` tap to `f13` (`XF86Tools`) for the launcher while keeping hold as `Super`. |
| `notifications.nix` | Installs `pkgs.libnotify` (`notify-send`). |
| `nvidia.nix` | When `videoDrivers` has `nvidia` (installer, NVIDIA GPU): VRAM kept over suspend, legacy 580 for the closed module, niri's VRAM-pool profile; with PRIME bus ids (hybrid laptop) offload, `nvidia-offload` and RTD3 power-off. |
| `plymouth.nix` | Enables Plymouth with the `nixos-mac-style` theme and `monocraft-nerd` font. |
| `plymouth/` | `nixos-mac-style.plymouth` theme definition and `images/` boot animation frames. |
| `welcome.nix` | Packages and enables the user `welcome` service for first-boot setup. |
| `welcome/` | `welcome.py` (GTK4/Libadwaita first-boot wizard) and `check.py` (offline self-check). |
| `yami/yami-data-unlock.patch` | Adds LUKS2 data-unlock and guest-login flow to `yami` lock screen (`shell/src/lock.rs`). |
| `yami/yami-dock-foot.patch` | Changes `yami` dock terminal launcher from `kitty` to `foot` (`shell/src/dock.rs`). |
| `yami/yami-games-nix.patch` | Resolves Steam Proton game PIDs behind `xwayland-satellite` for GameMode (`shell/src/gameboost.rs`). |
| `yami/yami-greet-guest.patch` | Adds the passwordless `guest` account button to `yami-greet` (`src/draw.rs`). |
| `yami/yami-greet-host.patch` | Includes `/etc/yami-greet/host.kdl` in `yami-greet` niri config (`src/kdl.rs`). |
| `yami/yami-lock-mods.patch` | Ignores stale `Ctrl` modifiers on `yami` lock screen password input (`shell/src/lock.rs`). |
| `yami/yami-mullvad.patch` | Adds native Mullvad VPN bar module and popup to `yami` (`shell/src/mullvad.rs`). |
| `yami/yami.nix` | Configures `yami` shell, `yami-greet`, `fish` recolor template, and applies `yami-*.patch`. |

## See also

- [Repository guide](../../docs/repo-guide.md)
- [Performance budget](../../docs/performance-budget.md)
