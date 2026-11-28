# mujō — agent instructions

**This file is the source of truth for the repo.** The desktop shell is yami (`nixos/desktop/yami.nix`, github:Trendorin/yami), configured upstream-style, not code in this repo.

Personal NixOS flake (flake-parts), one host `main`: Intel CPU (i9-14900K, `hardware.cpu.intel.updateMicrocode`) + AMD Radeon RX 9060 XT (16 GB, RDNA4, `amdgpu`; everything GPU is in `nixos/hosts/main/_gpu.nix`), dual monitor, Niri/Wayland, tmpfs root with btrfs `/persist` (impermanence).

Correctness has three layers, and they check different things. `nix flake check`
evaluates the flake *and* builds the host toplevel (via `checks.hostMain`), so an
option conflict or a failed assertion goes red there. The self-checks under
**SELF-CHECKS** below run offline against no running system and are the ones to
reach for while editing. `tests/run-all-tests.sh` probes the **running** host, so
it fails until you rebuild — that is deliberate, a check that cannot fail is not
a check.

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
sudo nix --extra-experimental-features 'nix-command flakes' run --accept-flake-config github:DamnShabu/mujo#install # TUI installer for generic x86_64 UEFI
sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/DamnShabu/mujo/main/nixos/hosts/generic/install.sh)" # same installer, opens at once; repo + install-tools fetched in the background
nix run .#cache-push                                           # build & push generic + install closures to mujo-cache
```

## SELF-CHECKS

Offline, no running system, no framework — each is a plain script that prints
PASS/FAIL and exits non-zero on failure. Non-trivial logic in this repo leaves
one of these behind rather than a test suite.

```bash
nix shell nixpkgs#shellcheck -c shellcheck -S warning \
  $(git ls-files '*.sh')                         # every tracked script; must stay silent
python3 nixos/apps/tryx/check.py                 # tryx panel wire format
python3 nixos/desktop/welcome/check.py           # welcome wizard helpers
python3 nixos/apps/pi-agy-on-stop-check.py       # agy subagent Stop hook (result hand-off to pi)
nix shell --impure --expr 'with import <nixpkgs> {}; python3.withPackages (p: [p.mcp p.vncdotool p.service-identity])' -c python3 nixos/apps/vm-mcp/check.py # vm-mcp server helpers
python3 nixos/security/sentry/check.py           # mujo-sentry input-anomaly scoring
bash nixos/security/store-verify-check.sh        # store tamper check: sign, verify, tampered copies (~30 s)
bash nixos/services/mujo-mc.sh --self-test       # mujo-mc server.properties / user_jvm_args.txt / RCON helpers
```

## CORE CONSTRAINTS

- **`--flake` takes an absolute path.** pkexec runs as root from `/root`, so `.#main` resolves there and fails.
- **`git add` new files before rebuilding.** The flake source is git; untracked files are invisible to the build.
- **The host boots via lanzaboote** (`security.mujo.boot.secureBoot = true`, set in `nixos/hosts/main/_boot.nix`; signing keys on the encrypted data volume, bound to `/var/lib/sbctl` only while it is open — a rebuild with the data locked refuses to install rather than write unsigned images; generated and enrolled by lanzaboote's `autoGenerateKeys`/`autoEnrollKeys` at the first unlock, fresh installs included). Whether the firmware *enforces* the signatures is a manual firmware step, `docs/physical-security.md` §2a; check with `mujo-secureboot status`. Until it enforces, and while the firmware has no setup password, physical access can still switch Secure Boot off. Rollback: disable Secure Boot in firmware, or set the switch to false and rebuild from a working generation.
- **No hibernation; suspend wipes the data key.** Swap is zram plus, while the data is open, a swapfile on the data volume (`nixos/security/data-sleep.nix`); the disk swap partition is unused. On suspend the user's programs are frozen and pushed to that swapfile and the volume is `luksSuspend`-ed: the lock screen's password brings it back. `security.mujo.storage.encryptedSwap` still forbids a resume device.
- **User data is encrypted; the system is not.** `persistence.data` and `persistence.cache` live on the LUKS2 volume `btrfs_vg/data` (`disko.nix`), which boot never opens: autologin brings the session up behind yami's lock screen, and its password opens the volume (`nixos/security/data-lock.nix`, `nixos/desktop/yami-data-unlock.patch`); "guest" there logs out straight into a separate account (`guest`, uid 1001: no password, not wheel, home wiped at logout). Persist with `persistence.plain.directories` only what the session needs before the unlock, unencrypted (today: yami's look, the welcome mark). `passwd` changes both the login password (`/persist/passwd`) and the data volume's passphrase, only while the data is open.
- **`security.mujo.devices.dmaProtection` is deliberately off** because it acts during early device initialisation. Turn it on by itself (never together with a bootloader change), with a known-good generation still selectable in the boot menu. `dmaProtection = false` is enforced, not just left unset: `devices.nix` appends `intel_iommu=off efi=no_disable_early_pci_dma` last on the command line, so no other module (a hardening preset such as nix-mineral) can switch the IOMMU on behind it. That also overrules a firmware's own IOMMU opt-in (Thunderbolt "Kernel DMA Protection"); this board has none, but on one that does, turn `dmaProtection` on instead.
- **The GPU is an RX 9060 XT (Navi 44, RDNA4), configured in `nixos/hosts/main/_gpu.nix`.** It asserts kernel ≥ 6.12 (the first with GFX 12 in amdgpu) and Mesa ≥ 25.0 at build time, so a kernel pin that would drop the card fails `nix flake check` instead of booting without GPU acceleration. Flatpak apps (Steam, Proton) render with their runtime's Mesa, not the host's; `nixos/apps/flatpak.nix` keeps Flathub updated weekly for that reason. Never add `page_poison=1` to the kernel parameters: the kernel lets it override `init_on_alloc`/`init_on_free` and switches both off (`nixos/security/kernel.nix`).
- **Never hardcode the username or `/home/<name>`.** The login name (`config.preferences.user.name`, from tracked `nixos/core/username`) is interchangeable; the account is uid 1000 with fixed home `config.preferences.user.home` (`/home/user`). Build paths from `home`, never from `name`.
- **Persist state explicitly.** `/` is tmpfs, gone on every boot; only `/persist` survives. Each module declares its own `persistence.data.directories`, `persistence.cache.directories`, `persistence.directories`, or `persistence.files` entries.
- **Read colors from `self.theme.base00..base0F`** (`modules/flake/theme.nix`) in Nix for anything that is themed chrome.
- **Home config is hjem** (`hjem.users."${user}".files/...`), not home-manager.
- **Check `modules/flake/perSystem.nix` before assuming a package is upstream** — `monocraft-nerd` is built there.
- **`hostMain = hostCommon + main-only hardware`** (`nixos/hosts/main/configuration.nix`); new machine-specific settings go in `nixos/hosts/main/_main-hardware.nix`.

## LAYOUT

```
nixos/
├── hosts/main/   configuration.nix -> nixosConfigurations.main + nixosModules.hostCommon/hostMain;
│                 _boot.nix, _networking.nix, _hardware-and-services.nix, _gpu.nix, _main-hardware.nix, _usbguard.nix,
│                 disko.nix, checks.nix (re-exports the toplevels as checks.hostMain/hostGeneric)
├── hosts/generic/ configuration.nix -> nixosConfigurations.generic; _machine.nix (installer-generated), install.sh
├── core/         base options, user, persistence, impermanence, nix daemon, hjem, ui-overrides
├── desktop/      session, GTK, plymouth, notifications, auth prompts, shell (yami), welcome wizard
├── security/     modular security architecture (baseline, kernel, boot, storage, data-lock, data-sleep, sentry, network, users, devices, audit, privacy, mineral, store-verify)
├── services/     daemons (pipewire, mullvad, minecraft: rootless podman + playit tunnel, searxng for pi)
├── apps/         per-app integrations (flatpak, brave-origin, pi, steam, virt, …)
└── overrides/    machine-local drop-ins — see nixos/overrides/README.md

modules/
├── flake/        theme.nix (palette), perSystem.nix (vendored packages + wrapper-modules)
└── wrappers/     nix-wrapper-modules: fish, foot, niri, environment (login shell + CLI toolset)

tests/            security acceptance test suite (kernel, storage, network, physical, recovery, redteam, hardware);
                  lib.sh holds the shared assertions. These probe the running
                  system, not the flake, so they fail until you rebuild — that is
                  the point, a check that cannot fail is not a check.
tests/vm/         throwaway VM harness: disko formats the real layout, installs
                  the host config onto it and boots it, running the suite at
                  startup. Outside importTree, so it only evaluates on request.
docs/             security specifications (threat-model, security-architecture, storage-model, physical-security, privacy-model, performance-budget, security-tests)
docs/agents/      issue-tracker + domain-doc conventions consumed by skills
```

## MODULE DISCOVERY

1. `flake.nix` auto-imports every `.nix` under `./nixos/` and `./modules/wrappers/` **without** a leading `_`, via `importTree`.
2. Auto-import only **evaluates** a file. To run on the host, the module must define `flake.nixosModules.<name>` **and** be listed as `self.nixosModules.<name>` in `nixos/hosts/main/configuration.nix`. Missing that line = the file does nothing.
3. `_`-prefixed files are fragments — import them explicitly.
4. `modules/flake/theme.nix` and `modules/flake/perSystem.nix` are wired directly in `flake.nix`, outside `importTree`.
5. **`nix flake check` does not evaluate `nixosConfigurations` on its own.** `nixos/hosts/main/checks.nix` re-exports the host toplevel as `checks.hostMain` so it does. Without that the host config can stop evaluating entirely and every check still reports green.

## CODING AGENTS

This file is the only agent instruction file; it applies to whichever coding
agent works in the repo (installed: `nixos/apps/pi.nix`).

- **`.agents/` is the agent tree.** `.agents/rules/*.md` holds shared rules
  (`~/.agents` is persisted in `nixos/core/general.nix`); `rtk.md` there mandates prefixing
  shell commands with `rtk`, a proxy that compresses command output before it reaches the
  model. `.agents/skills/*` holds every repo skill (`handoff`, `hygiene`, `overhaul`).
- **MCP**: checked-in `.mcp.json` declares `nixos` (`mcp-nixos`, installed system-wide in
  `nixos/core/nix.nix`) and `vm` (`mujo-vm-mcp`, `nixos/apps/vm-mcp/`); `.pi/mcp.json`
  and `nixos/apps/pi.nix` register `vm` for pi and agy.
- **Issues**: GitHub Issues on `DamnShabu/mujo` via the `gh` CLI
  (`docs/agents/issue-tracker.md`). Triage labels: `needs-triage`, `needs-info`,
  `ready-for-agent`, `ready-for-human`, `wontfix` (`docs/agents/triage-labels.md`).
- **Domain docs**: single context, root `CONTEXT.md` (glossary; `docs/agents/domain.md`).

## FURTHER READING

| Topic | Document |
|---|---|
| Security architecture | `docs/security-architecture.md` |
| Threat model & invariants | `docs/threat-model.md` |
| Storage model | `docs/storage-model.md` |
| Physical & boot security | `docs/physical-security.md` |
| Privacy & metadata model | `docs/privacy-model.md` |
| Security test suite layout | `docs/security-tests.md` §3 |
| Performance budget | `docs/performance-budget.md` |
| Machine-local overrides | `nixos/overrides/README.md` |
| Issues & specs (`gh` in `DamnShabu/mujo`) | `docs/agents/issue-tracker.md` |
| Domain glossary (`CONTEXT.md`) | `docs/agents/domain.md` |
