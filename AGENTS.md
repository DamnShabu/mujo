# mujō — agent instructions

Personal NixOS flake (`main`: i9-14900K + RX 9060 XT, Niri + yami shell, `tmpfs` root + `/persist` on btrfs, LUKS2 user data). Start with `CONTEXT.md` for repo vocabulary and `docs/README.md` for the full documentation map.

## DOCS

| Topic | Document |
| :--- | :--- |
| Documentation index | `docs/README.md` |
| Repo layout, module discovery & conventions | `docs/repo-guide.md` |
| Building, checks, VMs, issues & agents | `docs/development.md` |
| Security architecture | `docs/security-architecture.md` |
| Threat model & invariants | `docs/threat-model.md` |
| Storage model | `docs/storage-model.md` |
| Physical & boot security | `docs/physical-security.md` (§2a firmware SB, §2c store-verify) |
| Privacy & metadata model | `docs/privacy-model.md` |
| Security test suite layout | `docs/security-tests.md` §3 |
| Performance budget | `docs/performance-budget.md` |
| Machine-local overrides | `nixos/overrides/README.md` |
| Domain glossary & agent docs | `CONTEXT.md`, `docs/agents/domain.md`, `docs/agents/issue-tracker.md`, `docs/agents/triage-labels.md` |

## COMMANDS

```bash
nh os switch ~/nixconf/                                        # apply (everyday)
pkexec nixos-rebuild switch --flake /home/user/nixconf#main   # apply (raw; user accepts the polkit prompt)
nix flake check                                                # evaluate (also treefmt + pre-commit: alejandra, deadnix, shellcheck)
nix fmt                                                        # format (treefmt; modules/flake/dev.nix)
nix develop -c true                                            # (re)install the git pre-commit hook
nix flake show                                                 # inspect outputs
bash tests/run-all-tests.sh                                    # security acceptance tests (checks the RUNNING system)
bash tests/hardware/test-gpu.sh                                # GPU on the running system: driver, firmware, ReBAR, hangs/resets this boot
bash tests/vm/run.sh                                           # boot the host config as a real installed system in a throwaway VM
bash tests/vm/install.sh                                       # e2e installer VM test (UEFI; prefix BIOS=1 for legacy BIOS)
sudo nix --extra-experimental-features 'nix-command flakes' run --accept-flake-config 'github:DamnShabu/mujo?dir=installer' # TUI installer (installer/flake.nix: one input, starts fast; fetches the repo in the background)
nix run .#cache-push                                           # build & push generic + install closures to mujo-cache
```

## SELF-CHECKS

Offline checks (no running system needed); see `docs/development.md` for details.

```bash
nix shell nixpkgs#shellcheck -c shellcheck -S warning \
  $(git ls-files '*.sh')                         # every tracked script; must stay silent
python3 nixos/apps/tryx/check.py                 # tryx panel wire format
python3 nixos/desktop/welcome/check.py           # welcome wizard helpers
python3 nixos/apps/pi/pi-agy-on-stop-check.py       # agy subagent Stop hook (result hand-off to pi)
nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (p: [p.mcp p.vncdotool p.service-identity])' -c python3 nixos/apps/vm-mcp/check.py # vm-mcp server helpers
python3 nixos/security/sentry/check.py           # mujo-sentry input-anomaly scoring
bash nixos/security/store-verify/store-verify-check.sh        # store tamper check: sign, verify, tampered copies (~30 s)
bash nixos/services/minecraft/mujo-mc.sh --self-test       # mujo-mc server.properties / user_jvm_args.txt / RCON helpers
bash nixos/core/impermanence/persist-dirs-check.sh            # impermanence single-process perl dir creator vs upstream bash
```

## CORE CONSTRAINTS

- **`--flake` takes an absolute path** (`/home/user/nixconf#main`): `pkexec` runs from `/root` (`docs/development.md`).
- **`git add` new files before rebuilding**: flakes only see git-tracked files (`docs/development.md`).
- **Module discovery (`importTree`)**: skips `_*` files; modules must export `flake.nixosModules.<name>` and be listed in `nixos/hosts/main/configuration.nix`; `nixos/hosts/main/checks.nix` exposes `checks.hostMain` (`docs/repo-guide.md`).
- **lanzaboote Secure Boot**: `security.mujo.boot.secureBoot = true` (`nixos/hosts/main/_boot.nix`); signing keys live on the encrypted data volume (`/var/lib/sbctl` only when unlocked), so rebuilding while locked refuses to install; firmware enforcement is manual (`docs/physical-security.md` §2a, `mujo-secureboot status`).
- **No hibernation; suspend wipes the data key**: swap is zram plus a swapfile on the data volume while open (`nixos/security/data-lock/data-sleep.nix`); suspend freezes user programs there and runs `luksSuspend`, unlocked by the lock screen (`docs/storage-model.md`).
- **User data is encrypted; the system is plain**: `persistence.data`/`.cache` live on LUKS2 `btrfs_vg/data` unlocked at yami's lock screen (`nixos/security/data-lock/data-lock.nix`); `guest` (uid 1001) wipes home on logout; use `persistence.plain.directories` only for pre-unlock state; `passwd` updates both login and LUKS while unlocked (`docs/storage-model.md`).
- **`security.mujo.devices.dmaProtection` is off by default**: `nixos/security/devices.nix` appends `intel_iommu=off efi=no_disable_early_pci_dma` last; enable it alone with a working generation in the boot menu (`docs/physical-security.md`).
- **RX 9060 XT (RDNA4, `nixos/hosts/main/_gpu.nix`)**: asserts kernel ≥ 6.12 and Mesa ≥ 25.0; Flatpak uses its runtime's Mesa (`nixos/apps/flatpak/flatpak.nix`); never add `page_poison=1` to kernelParams (`nixos/security/kernel.nix`).
- **Never hardcode username or `/home/<name>`**: use `config.preferences.user.home` (`/home/user`); `config.preferences.user.name` comes from `nixos/core/username` (`docs/repo-guide.md`).
- **Persist state explicitly**: `/` is `tmpfs` (`nixos/hosts/main/disko.nix`); declare `persistence.{data,cache,plain,}.{directories,files}` (`docs/repo-guide.md`, `docs/storage-model.md`).
- **Theme, home, wrappers, packages, overrides**: read colors from `self.theme.base00..base0F` (`modules/flake/theme.nix`); home config is `hjem` (`nixos/core/hjem.nix`), not home-manager; check `modules/flake/perSystem.nix` for vendored packages (`monocraft-nerd`); machine-specific `main` hardware goes in `nixos/hosts/main/_main-hardware.nix` (`docs/repo-guide.md`).
- **Agent rules**: `.agents/rules/rtk.md` mandates `rtk` prefix on supported CLI commands; `.mcp.json` / `.pi/mcp.json` configure `nixos` and `vm` MCP servers (`docs/development.md`).
