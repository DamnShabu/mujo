---
name: hygiene
description: "Quick repo hygiene pass on the mujō flake — find and fix drift, dead code, unwired modules, stale docs, lint failures. Lighter than /overhaul: small, safe, mechanical fixes only. Trigger: /hygiene"
argument-hint: "optional scope, e.g. 'nixos/security' or 'docs'"
disable-model-invocation: true
---

# Hygiene

A fast, low-risk cleanup pass. The goal is a tree with **no drift**: every
module wired, every doc true, every linter silent. It is not a redesign — if a
finding needs a structural change, list it for the user (or `/overhaul`), do
not do it here.

Read `AGENTS.md` first. Its CORE CONSTRAINTS apply unchanged.

## Hard rules

1. **Never apply.** No `nh os switch`, no `nixos-rebuild`. Verify by evaluation.
2. **Never touch credentials** (`/persist/passwd`, `hashedPasswordFile`,
   `secrets/`, `/var/lib/sbctl`) or boot-risk switches (`secureBoot`,
   `dmaProtection`, kernel params, initrd).
3. **`git add` new files before any `nix` command.**
4. **No behaviour change.** A hygiene fix must leave the built system
   identical or strictly smaller. If the toplevel would change in a way that
   affects runtime (a service, an option value, a package), it is not hygiene —
   report it instead.
5. **Delete, don't comment out.** Git is the archive.

## Procedure

### 1. Baseline

```bash
rtk git status                      # start from a known tree; note pre-existing changes
bash .agents/skills/hygiene/scan.sh # mechanical findings (read-only)
nix flake check                     # must be green before you start, or record why not
```

If the tree is dirty with the user's work, do not mix it in: work around it and
leave those hunks unstaged.

### 2. Triage every finding from `scan.sh`

| Section | Fix |
|---|---|
| Module defined but not imported | Wire it into `nixos/hosts/main/configuration.nix` **only if** a doc or the user says it should be on; otherwise delete the module. If unsure, report. |
| `_`-fragment never referenced | Delete it (check `git log -- <file>` for intent first). |
| Untracked files | `git add` if they belong; otherwise ask. Never delete untracked files you did not create. |
| Path cited in docs that does not exist | Fix the doc to the real path, or remove the claim. |
| Hardcoded `/home/<name>` | `config.preferences.user.home`. |
| Hex colour literal | `self.theme.base0X` if it is themed chrome; leave and note if it is content (e.g. an upstream logo). |
| Shell script without `set -u`/pipefail | Add `set -euo pipefail` (or `-uo` for a test driver that must keep going), then re-read for anything that relied on lax mode (`grep` with no match, unset vars). |
| Debt marker | `ponytail:` marks an *accepted* trade-off with its reason — check the reason still holds (e.g. the nixpkgs version it waits on); drop it once it doesn't. `TODO`/`FIXME`/`XXX`/`HACK`: fix if trivial (<10 lines), delete if obsolete, else list it. Markers inside vendored `.patch` files are upstream's — ignore. Never invent an issue number. |
| Commented-out Nix block | Delete. |
| Files missing from folder README | Add a one-line row for it to that README (or delete the file if dead). |

The scanner is heuristic: every finding is a lead, not a verdict. Confirm before
editing.

### 3. Things the scanner can't see — check by hand

- **AGENTS.md drift**: LAYOUT tree, COMMANDS, SELF-CHECKS and the CODING AGENTS
  skill list match `ls` reality (e.g. `.agents/skills/*`).
- **Persistence drift**: `persistence.*` entries for apps/services no longer
  installed; state written by a module with no `persistence.*` entry.
- **Vendored packages** in `modules/flake/perSystem.nix` now available upstream
  (check with the `nixos` MCP server or `nix search nixpkgs`).
- **Stale `flake.lock` inputs** no module references (`nix flake metadata`
  vs `git grep inputs.<name>`).
- **Overrides**: `nixos/overrides/` has only `README.md`, the template, and
  intentional drop-ins.

### 4. Lint and verify

```bash
nix fmt
nix shell nixpkgs#shellcheck -c shellcheck -S warning $(git ls-files '*.sh')
python3 nixos/apps/tryx/check.py
python3 nixos/desktop/welcome/check.py
python3 nixos/apps/pi/pi-agy-on-stop-check.py
python3 nixos/security/sentry/check.py
bash nixos/security/store-verify/store-verify-check.sh
git add -A -- <files you touched>
nix flake check
bash .agents/skills/hygiene/scan.sh   # re-run; remaining findings must all be in the report
```

All green, or stop and report the failure — do not paper over it.

### 5. Commit

One commit, `chore: hygiene pass` (add scope if given), containing only your
hunks. Do not push.

## Report

Short, in this order:

1. **Fixed** — one line per change (`path: what`).
2. **Left for the user** — findings you did not fix, each with one line of why
   and the concrete next step.
3. **Gate** — pass/fail of `nix flake check`, shellcheck, the self-checks, and
   the final `scan.sh` output.

No prose beyond that.

## Scope argument

With an argument (`nixos/security`, `docs`), limit edits and the report to that
subset. Still run the full gate.
