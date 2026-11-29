# .agents/

Repo-local rules and skills loaded by coding agents working in this repository.

## Contents

| Path | What it does |
| :--- | :--- |
| `rules/rtk.md` | Mandates prefixing supported CLI shell commands with `rtk` to reduce token output. |
| `skills/handoff/` | `SKILL.md` (+ `agents/openai.yaml`): compacts a session into a handoff document in the OS temp directory for the next agent. |
| `skills/hygiene/` | `SKILL.md` + `scan.sh`: quick read-only/mechanical repo drift check and cleanup pass (`/hygiene`). |
| `skills/overhaul/` | `SKILL.md`: full-repo production audit and hardening pass with a per-file verdict ledger (`/overhaul`). |

## See also

- [Agent instructions](../AGENTS.md)
- [Development guide](../docs/development.md)
