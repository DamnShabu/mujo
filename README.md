# mujō

A NixOS desktop (Niri + the yami shell) with security and privacy on by default.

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
     run --accept-flake-config 'github:DamnShabu/mujo?dir=installer'
   ```

   Pick a disk, username and password; it downloads the prebuilt system (~3 GB) and installs. Add `-- --demo` to click through without touching anything.

## Use

- **Login:** the lock screen's password opens your session and files. "Guest" is a throwaway account.
- **Wi-Fi:** `iwctl`, then `station wlan0 connect "NAME"`.
- **Password:** `passwd` (while unlocked) changes login and encryption together.
- **Change the system:** edit `~/nixconf`, then `nh os switch ~/nixconf`. Programs installed any other way vanish on reboot.
- **Broke something:** hold **Space** at boot and pick an earlier generation.

## Secure Boot

After the first unlock (which creates your keys): in the firmware, reset the Secure Boot keys (Setup Mode), turn Secure Boot on, set a firmware password, and disable USB boot. Restart; `mujo-secureboot status` should say **ENABLED (Enforcing)**. If it won't start, turn Secure Boot off again.

## Troubleshooting

- **Installer failed:** log is `/tmp/mujo-install.log`; fix the cause (usually network) and rerun.
- **Forgot the password:** reinstall and restore from backup.

## More

`AGENTS.md` is the technical reference; `docs/` holds the design docs. The installed system is the `generic` host (`nixos/hosts/generic/`, manual steps in its `install.sh`); `main` is the author's PC.
