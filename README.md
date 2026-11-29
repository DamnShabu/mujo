# mujō

A NixOS desktop (Niri + the yami shell).

- **The system resets on every boot.** Only your files and declared state survive.
- **Your files are encrypted.** One password logs you in and unlocks them. It can't be recovered.

> Personal project, no support. Installing erases the whole disk.

## Needs

- x86_64 PC, disk ≥ 64 GB, internet. UEFI preferred (legacy BIOS works, without Secure Boot).
- AMD or Intel graphics. NVIDIA is untested.

## Install

1. Boot the [NixOS minimal ISO](https://nixos.org/download/#nixos-iso) from USB. If it won't boot, turn Secure Boot off for now.
2. Get online (cable, or Wi-Fi via `wpa_cli`).
3. Run:

   ```bash
   sudo nix --extra-experimental-features 'nix-command flakes' \
   run 'github:DamnShabu/mujo?dir=installer'
   ```

   Answer `y` when Nix asks to use the mujo-cache settings (otherwise it compiles everything). Pick a disk, username and password; it downloads the prebuilt system (~3 GB) and installs. Add `-- --demo` to click through without touching anything.

## Use

- **Login:** the lock screen's password opens your session and files. "Guest" is a throwaway account.
- **Wi-Fi:** `iwctl`, then `station wlan0 connect "NAME"`.
- **Password:** `passwd` (while unlocked) changes login and encryption together.
- **Change the system:** edit `~/nixconf`, then `nh os switch ~/nixconf`. Programs installed any other way vanish on reboot.
- **Broke something:** hold **Space** at boot and pick an earlier generation.

## Troubleshooting

- **Installer failed:** log is `/tmp/mujo-install.log`; fix the cause (usually network) and rerun.
- **Forgot the password:** reinstall and restore from backup.

## Built on

- [NixOS](https://github.com/NixOS/nixpkgs): the whole system from one config
- [Niri](https://github.com/niri-wm/niri) + [yami](https://github.com/Trendorin/yami) ([yami-niri](https://github.com/Trendorin/yami-niri)): scrolling tiling compositor and the desktop shell
- [lanzaboote](https://github.com/nix-community/lanzaboote): Secure Boot
- [disko](https://github.com/nix-community/disko) + [impermanence](https://github.com/nix-community/impermanence): disk layout and the reset-on-boot root
- [nix-mineral](https://github.com/cynicsketch/nix-mineral): system hardening
- [hjem](https://github.com/feel-co/hjem): home config
- [nix-wrapper-modules](https://github.com/BirdeeHub/nix-wrapper-modules): wrapped, preconfigured programs
- [nix-flatpak](https://github.com/gmodena/nix-flatpak): Flatpak apps
- [flake-parts](https://github.com/hercules-ci/flake-parts), [treefmt-nix](https://github.com/numtide/treefmt-nix), [git-hooks.nix](https://github.com/cachix/git-hooks.nix): flake structure, formatting, pre-commit
- [pi](https://github.com/earendil-works/pi) with [pi-config](https://github.com/amosblomqvist/pi-config), [pi-interactive-subagents](https://github.com/amosblomqvist/pi-interactive-subagents), [learn](https://github.com/amosblomqvist/learn) and [ponytail](https://github.com/DietrichGebert/ponytail): the coding agent setup

## More

See [docs/README.md](docs/README.md) for the architecture, security model, repository guide, and development docs.
