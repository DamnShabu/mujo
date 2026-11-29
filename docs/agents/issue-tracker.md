# Issue Tracker: GitHub

Issues and specifications for this repo live on GitHub (`DamnShabu/mujo`) and are managed with the `gh` CLI. See [docs/development.md](../development.md#issues-and-triage) for overview.

**PRs as a request surface: no.**

## Operations

- **Create**: `gh issue create --title "..." --body "..."`
- **Read**: `gh issue view <number> --comments`
- **List**: `gh issue list --state open --json number,title,body,labels,comments`
- **Comment / label / close**: `gh issue comment <n> --body "..."`, `gh issue edit <n> --add-label "..."`, `gh issue close <n>`
- **Disambiguate `#<n>`**: try `gh pr view <n>`, fall back to `gh issue view <n>`.

## Wayfinding (`/wayfinder`)

- **Map**: single issue labelled `wayfinder:map`.
- **Child ticket**: linked as a GitHub sub-issue (or `Part of #<map>` in body + map task list), labelled `wayfinder:<type>` (`research`/`prototype`/`grilling`/`task`).
- **Blocking**: native GitHub issue dependencies (`gh api --method POST repos/<owner>/<repo>/issues/<child>/dependencies/blocked_by -F issue_id=<blocker-db-id>`), or `Blocked by: #<n>` fallback.
- **Frontier**: open children with `issue_dependencies_summary.blocked_by == 0` and no assignee; claim with `gh issue edit <n> --add-assignee @me`, resolve with comment + close + map pointer.
