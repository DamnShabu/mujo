# Development guide

This guide covers the day-to-day workflow for building, checking, testing, and maintaining mujō. Use it when you are editing modules, running acceptance tests, booting throwaway VMs, or triaging issues.

## At a glance

- **Stage new files first:** Nix flakes ignore untracked files, so run `git add` before building or checking.
- **Use an absolute flake path:** `pkexec` runs from `/root`, so pass `/home/user/nixconf#main` instead of `.#main`.
- **Three check layers:** Validate with `nix flake check`, offline script self-checks, and live-system acceptance tests after switching.
- **Safe VM testing:** Boot `main` or test the installer in disposable QEMU VMs without touching your host disk.

## Applying changes

1. Stage any new files with `git add` so the flake can see them.
2. Apply the configuration:

   ```bash
   nh os switch ~/nixconf/
   ```

   Or run `nixos-rebuild` directly and accept the polkit prompt:

   ```bash
   pkexec nixos-rebuild switch --flake /home/user/nixconf#main
   ```

> [!NOTE]
> `nixos-rebuild` under `pkexec` runs as root from `/root`, so `--flake` must be an absolute path (`/home/user/nixconf#main`). A relative `.#main` resolves inside `/root` and fails.

## Three layers of correctness

Correctness is verified at three layers, from fast offline checks to live-system probes:

```mermaid
flowchart LR
    L1["1. Flake check and formatting"] --> L2["2. Offline self-checks"]
    L2 --> L3["3. Live acceptance tests"]
```

1. **Flake evaluation and build:** `nix flake check` evaluates the flake, builds `checks.hostMain`, `checks.hostGeneric`, `checks.install`, and `checks.installTools`, and runs `treefmt` plus `pre-commit` hooks (`alejandra`, `deadnix`, `shellcheck`).
2. **Offline self-checks:** Standalone scripts validate parsers, wire formats, scoring logic, and shell helpers without a running host.
3. **Running-host acceptance tests:** `tests/run-all-tests.sh` and `tests/hardware/test-gpu.sh` probe the running system, so they deliberately fail until you rebuild and switch into the new generation.

## Formatting and pre-commit

Run `nix fmt` to format Nix files with `alejandra`, and run `nix develop -c true` to install or refresh the git pre-commit hook (`treefmt`, `deadnix`, and `shellcheck -S warning`).

## VM tests, installer, and cache

- **Throwaway host VM:** `bash tests/vm/run.sh` builds `nixosConfigurations.main` with a temporary qcow2 overlay (deleted on exit). It logs in automatically as root (`vmtest`) and uses `secretsecret` for the user and data-volume password.
- **End-to-end installer VM:** `bash tests/vm/install.sh` boots a minimal NixOS ISO over OVMF UEFI (or legacy BIOS with `BIOS=1`), serves the local store and repo, drives the installer over serial with `pexpect`, and verifies the installed system.
- **TUI installer:** `installer/flake.nix` is a single-input flake pinned to `nixpkgs` so `nix run` starts quickly on a live USB while fetching the main repo in the background. Pass `-- --demo` to preview the UI without touching any disk.
- **Binary cache:** `nix run .#cache-push` builds `nixosConfigurations.generic`, `packages.x86_64-linux.install`, `packages.x86_64-linux.install-tools`, and the `installer` flake, then pushes them to `mujo-cache`.

## Issues and coding agents

Issues and specifications live on GitHub in `DamnShabu/mujo` and are managed with the `gh` CLI (PRs are not used as a request surface). See the [issue tracker guide](agents/issue-tracker.md) and [triage labels guide](agents/triage-labels.md) for the exact `gh` and `/wayfinder` conventions used by agent skills.

- **Rules and skills:** `.agents/rules/rtk.md` requires prefixing supported shell commands with `rtk` to compress CLI output. `.agents/skills/` holds repo skills (`handoff`, `hygiene`, `overhaul`), and `~/.agents` is persisted.
- **Agent setup:** `nixos/apps/pi/pi.nix` configures `pi-coding-agent` and `agy` Gemini subagents without runtime `npm` installs.
- **MCP servers:** `.mcp.json` registers `nixos` (`mcp-nixos`) and `vm` (`mujo-vm-mcp`); `.pi/mcp.json` registers `vm` for `pi` and `agy`.

## Reference

### Everyday commands

```bash
nh os switch ~/nixconf/                                        # apply (everyday)
pkexec nixos-rebuild switch --flake /home/user/nixconf#main   # apply (raw; accept polkit prompt)
nix flake update helium-flake                                  # pull latest Helium (weekly upstream releases)
nix flake check                                                # evaluate + treefmt + pre-commit
nix fmt                                                        # format Nix files
nix develop -c true                                            # (re)install git pre-commit hook
nix flake show                                                 # inspect flake outputs
bash tests/run-all-tests.sh                                    # security acceptance tests (running system)
bash tests/hardware/test-gpu.sh                                # GPU checks on the running system
bash tests/vm/run.sh                                           # boot main in a throwaway VM
bash tests/vm/install.sh                                       # e2e installer VM test (BIOS=1 for legacy BIOS)
sudo nix --extra-experimental-features 'nix-command flakes' run --accept-flake-config 'github:DamnShabu/mujo?dir=installer' # TUI installer
nix run .#cache-push                                           # build & push generic + install closures to mujo-cache
```

### Offline self-checks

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
```

### Triage labels

| Label | Meaning |
| :--- | :--- |
| `needs-triage` | Maintainer needs to evaluate this issue. |
| `needs-info` | Waiting on reporter for more information. |
| `ready-for-agent` | Fully specified, ready for an autonomous agent. |
| `ready-for-human` | Requires human implementation. |
| `wontfix` | Will not be actioned. |

### Key files

- `nixos/hosts/main/checks.nix` — `checks.*` flake targets
- `modules/flake/dev.nix` — `treefmt` and `git-hooks` configuration
- `modules/flake/perSystem.nix` — `cache-push` app and vendored packages
- `tests/vm/disko-vm.nix`, `nixos/hosts/generic/install.sh`, `installer/flake.nix` — VM and installer tooling
- `nixos/core/general.nix`, `nixos/core/nix.nix`, `nixos/apps/vm-mcp/` — agent persistence and MCP setup
