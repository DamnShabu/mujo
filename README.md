<a href="https://ko-fi.com/damnshabu"><img align="right" src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support me on Ko-fi"></a>

# mujō

A NixOS desktop (Niri + the yami shell).

- **The system resets on every boot.** Only your files and declared state survive.
- **Your files are encrypted.** One password logs you in and unlocks them. It can't be recovered.

> Personal project, no support. Installing erases the whole disk.

## Requirements

x86_64, UEFI (legacy BIOS works without Secure Boot), ≥ 64 GB disk. AMD/Intel graphics; NVIDIA untested.

## Install

From the NixOS minimal ISO, online:

```bash
sudo nix --extra-experimental-features 'nix-command flakes' run 'github:DamnShabu/mujo?dir=installer'
```

Accept the `mujo-cache` substituter prompt to skip building. `-- --demo` runs the TUI against a fake disk. Log: `/tmp/mujo-install.log`.

## Notes

- The lock screen password opens the LUKS data volume; there is no recovery. "Guest" is a throwaway account.
- `passwd` (while unlocked) rotates the login and LUKS passphrase together.
- Wi-Fi is iwd.
- Config lives in `~/nixconf`; apply with `nh os switch ~/nixconf`. Anything not declared there is gone after reboot.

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

## More

See [docs/README.md](docs/README.md) for the architecture, security model, repository guide, and development docs.
