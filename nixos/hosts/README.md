# nixos/hosts

Host-level NixOS configurations, partitioning, and flake checks for `main` (primary workstation) and `generic` (installer target).

## main/

| File | What it does |
| :--- | :--- |
| `_boot.nix` | Configures `lanzaboote` Secure Boot with keys on `/var/lib/sbctl` and `lzbt` store-sign wrapper. |
| `_gpu.nix` | Configures RX 9060 XT (`amdgpu` early KMS, `ttm.page_pool_size`, LACT, kernel/Mesa assertions). |
| `_hardware-and-services.nix` | Enables Flatpak, rootless Podman, `earlyoom`, `btrfs` scrub, `smartd`, and `systemd-pstore`. |
| `_main-hardware.nix` | Pins Raptor Lake B0 microcode and caps degraded 14900K cores at 5.7 GHz. |
| `_networking.nix` | Switches to `systemd-networkd` DHCP and prefers IPv4 over broken IPv6 in `getaddrinfo`. |
| `_usbguard.nix` | Enforces USBGuard allowlist for hubs, storage, HID, and known devices with desktop notify. |
| `checks.nix` | Exposes `checks.{hostMain,hostGeneric,install,installTools}` for `nix flake check`. |
| `configuration.nix` | Defines `nixosConfigurations.main`, `nixosModules.hostCommon`, and `nixosModules.hostMain`. |
| `disko.nix` | Defines `diskoConfigurations.hostMain` (`tmpfs` root, ESP, LVM `btrfs_vg` for `/persist` and LUKS2 data). |

## generic/

| File | What it does |
| :--- | :--- |
| `_machine.nix` | Placeholder disk/hardware file replaced by `install.sh` during installation. |
| `configuration.nix` | Defines `nixosConfigurations.generic` (`hostCommon`, `_machine.nix`, `iwd` with `/var/lib/iwd` persisted, `40%VG` root LV). The installer copies the live USB's NetworkManager Wi-Fi (or asks for one) and writes Wi-Fi / Bluetooth / Mullvad / `mujo.features.*` choices into `_machine.nix` (non-defaults only). |
| `install.sh` | Interactive TUI installer (`mujo-install`) for partitioning, LUKS2 setup, and `nixos-install`. |

## See also

- [Repository guide](../../docs/repo-guide.md)
- [Development guide](../../docs/development.md)
