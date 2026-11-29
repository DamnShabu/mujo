# tests/vm/

Throwaway QEMU harnesses that boot `nixosConfigurations.main` on real `disko` layouts or run end-to-end installer and GUI security tests. Ephemeral qcow2 overlays are deleted on exit.

## Contents

| File | What it does |
| :--- | :--- |
| `disko-vm.nix` | NixOS VM module that formats and boots `nixos/hosts/main/disko.nix` (`tmpfs` root, btrfs, LVM, random-key swap). |
| `run.sh` | Builds and boots `nixosConfigurations.main` with `disko-vm.nix` (auto-login root, user/LUKS password `secretsecret`). |
| `install.sh` | End-to-end `mujo-install` test: boots a minimal NixOS ISO, drives the TUI over serial, and verifies the installed disk. |
| `gui-vm.nix` | Enables `virtualisation.graphics = true` for `gui.sh`. |
| `gui.sh` | Boots the `run.sh` VM headless with `virtio-vga-gl` and exposes `qmp`, `serial`, and `vnc` sockets in `DIR`. |
| `gui-attack.sh` | Red-team suite against a booted `gui.sh` VM over VNC, QMP USB hotplug, and the `guest` account. |
| `gui-data-lock.sh` | End-to-end data-lock test against `gui.sh`: unlocks via VNC, checks state over serial, and saves step screenshots. |
| `passwd-sync.sh` | Verifies `passwd` updates both the login password and LUKS2 data-volume key in a `gui.sh` VM. |
| `redteam-vm.nix` | Locks root/serial and sets an unknown random password and LUKS key for `redteam.sh`. |
| `redteam.sh` | Launches `gui.sh` with `redteam-vm.nix` and generated random credentials. |
| `serial.py` | Runs a shell command as root over the `gui.sh` Unix serial socket and prints its output. |

## Running

```bash
bash tests/vm/run.sh                      # interactive console VM
bash tests/vm/install.sh                  # e2e installer (UEFI; prefix BIOS=1 for legacy BIOS)
bash tests/vm/gui.sh /tmp/vm &            # headless GUI VM (wait for boot, then run a suite below)
bash tests/vm/gui-data-lock.sh /tmp/vm    # or gui-attack.sh / passwd-sync.sh
bash tests/vm/redteam.sh /tmp/vm          # GUI VM with unknown random credentials
```

## See also

- [Development guide](../../docs/development.md)
- [Security tests](../../docs/security-tests.md)
