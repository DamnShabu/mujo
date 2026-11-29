# Development Guide

Day-to-day workflow for building, checking, testing, and maintaining mujō.

## Applying Changes

Because Nix flakes only see files tracked by git, stage any new files with `git add` before building or checking.

```bash
nh os switch ~/nixconf/                                        # apply (everyday)
pkexec nixos-rebuild switch --flake /home/user/nixconf#main   # apply (raw; user accepts the polkit prompt)
```

`nixos-rebuild` under `pkexec` runs as root from `/root`, so `--flake` must be an absolute path (`/home/user/nixconf#main`); a relative `.#main` resolves inside `/root` and fails.

## Three Layers of Correctness

Correctness is verified at three distinct layers, from fast offline checks to live-system probes:

```mermaid
flowchart LR
    L1["1. nix flake check (eval + hostMain/hostGeneric + treefmt/pre-commit)"] --> L2["2. Offline self-checks (script unit checks)"]
    L2 --> L3["3. Live acceptance suite (tests/run-all-tests.sh after rebuild)"]
```

1. **Flake evaluation and build (`nix flake check`):** Evaluates the flake, builds `checks.hostMain`, `checks.hostGeneric`, `checks.install`, and `checks.installTools` (`nixos/hosts/main/checks.nix`), and runs `treefmt` plus `pre-commit` hooks (`alejandra`, `deadnix`, `shellcheck` from `modules/flake/dev.nix`).
2. **Offline self-checks:** Standalone scripts that validate parsers, wire formats, scoring logic, and shell helpers without a running host.
3. **Running-host acceptance tests:** `tests/run-all-tests.sh` and `tests/hardware/test-gpu.sh` probe the **running** system, so they deliberately fail until you rebuild and switch into the new generation.

## Commands and Self-Checks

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

### Offline Self-Checks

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

## VM Tests, Installer, and Cache

- **Throwaway host VM (`bash tests/vm/run.sh`):** Builds `nixosConfigurations.main` with `tests/vm/disko-vm.nix` into a temporary qcow2 overlay (deleted on exit). Logs in automatically as root (`vmtest`); the user and data-volume password is `secretsecret`.
- **End-to-end installer VM (`bash tests/vm/install.sh`):** Boots a minimal NixOS ISO over OVMF UEFI (or legacy BIOS with `BIOS=1`), serves the local store and repo, drives `nixos/hosts/generic/install.sh` over serial with `pexpect`, and verifies the installed system.
- **TUI installer (`installer/flake.nix`):** A single-input flake pinned to `nixpkgs` so `nix run` starts quickly on a live USB while fetching the main repo in the background. Pass `-- --demo` to preview the UI without touching any disk.
- **Binary cache (`nix run .#cache-push`):** Defined in `modules/flake/perSystem.nix`; builds `nixosConfigurations.generic`, `packages.x86_64-linux.install`, `packages.x86_64-linux.install-tools`, and the `installer` flake, then pushes them to `mujo-cache`.

## Formatting and Pre-Commit

`modules/flake/dev.nix` configures `treefmt` (`alejandra`) and `git-hooks` (`treefmt`, `deadnix`, `shellcheck -S warning`). Run `nix fmt` to format Nix files, and `nix develop -c true` to install or refresh the git pre-commit hook.

## Issues and Triage

Issues and specifications live on GitHub in `DamnShabu/mujo` and are managed with the `gh` CLI (PRs are not used as a request surface). Five canonical triage labels are used:

| Label | Meaning |
| :--- | :--- |
| `needs-triage` | Maintainer needs to evaluate this issue. |
| `needs-info` | Waiting on reporter for more information. |
| `ready-for-agent` | Fully specified, ready for an autonomous agent. |
| `ready-for-human` | Requires human implementation. |
| `wontfix` | Will not be actioned. |

See [docs/agents/issue-tracker.md](agents/issue-tracker.md) and [docs/agents/triage-labels.md](agents/triage-labels.md) for the exact `gh` and `/wayfinder` conventions used by agent skills.

## Coding Agents

- **Rules and skills (`.agents/`):** `.agents/rules/rtk.md` requires prefixing supported shell commands with `rtk` to compress CLI output. `.agents/skills/` holds repo skills (`handoff`, `hygiene`, `overhaul`), and `~/.agents` is persisted in `nixos/core/general.nix`.
- **Agent setup (`nixos/apps/pi.nix`):** Configures `pi-coding-agent` and `agy` Gemini subagents without runtime `npm` installs.
- **MCP servers:** `.mcp.json` registers `nixos` (`mcp-nixos`, installed in `nixos/core/nix.nix`) and `vm` (`mujo-vm-mcp`, `nixos/apps/vm-mcp/`); `.pi/mcp.json` registers `vm` for `pi` and `agy`.
