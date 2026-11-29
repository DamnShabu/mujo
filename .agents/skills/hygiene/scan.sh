#!/usr/bin/env bash
# Mechanical hygiene findings for the mujō flake. Read-only: prints, never edits.
# Each section prints nothing when clean. Exit 1 if any section found something.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
found=0

section() {
  local title="$1" body="$2"
  if [[ -n "$body" ]]; then
    printf '\n## %s\n%s\n' "$title" "$body"
    found=1
  fi
}

host=nixos/hosts/main/configuration.nix

# 1. nixosModules defined but never imported anywhere (host or another module)
#    -> evaluates, does nothing.
defined=$(git grep -hoE 'flake\.nixosModules\.[A-Za-z0-9_-]+' -- 'nixos/*.nix' 'modules/*.nix' \
  | sed 's/flake\.nixosModules\.//' | sort -u)
unwired=""
for m in $defined; do
  [[ "$m" == hostMain ]] && continue
  git grep -qE "self\.nixosModules\.${m}([^A-Za-z0-9_-]|$)" -- '*.nix' || unwired+="$m"$'\n'
done
section "Modules defined but never imported (root: $host)" "${unwired%$'\n'}"

# 2. _-prefixed fragments nobody imports by filename.
orphans=""
while IFS= read -r f; do
  base=$(basename "$f")
  git grep -qF "$base" -- ':!'"$f" || orphans+="$f"$'\n'
done < <(git ls-files 'nixos/**/_*.nix' 'modules/**/_*.nix')
section "_-fragments never referenced" "${orphans%$'\n'}"

# 3. Untracked files under the flake tree (invisible to the build).
untracked=$(git ls-files --others --exclude-standard -- nixos modules flake.nix tests docs || true)
section "Untracked files (invisible to nix until git add)" "$untracked"

# 4. Repo paths mentioned in AGENTS.md / docs that do not exist.
missing=""
while IFS= read -r p; do
  [[ -e "$p" ]] || missing+="$p"$'\n'
done < <(git grep -hoE '`(nixos|modules|tests|docs|tools|\.agents)/[A-Za-z0-9_./-]+`' -- AGENTS.md 'docs/*.md' \
  | tr -d '`' | sed 's/[.,:]$//' | grep -v '[*<>]' | sort -u)
section "Paths cited in docs that do not exist" "${missing%$'\n'}"

# 5. Hardcoded home / colors in Nix.
home=$(git grep -nE '/home/[a-z]' -- '*.nix' | grep -vE '/home/(user|guest)' || true)
section "Hardcoded /home/<name> in Nix" "$home"
colors=$(git grep -nE '"#[0-9a-fA-F]{6}"' -- 'nixos/*.nix' 'modules/wrappers/*.nix' || true)
section "Hex color literals in Nix (use self.theme.baseXX)" "$colors"

# 6. Executable shell scripts (shebang) without at least `set -u` + pipefail.
#    Sourced libraries (no shebang) inherit the caller's mode and are skipped;
#    test drivers may drop -e deliberately to keep going after a failure.
lax=""
while IFS= read -r f; do
  head -1 "$f" | grep -q '^#!' || continue
  grep -qE '^set -[a-z]*u[a-z]*o pipefail' "$f" || lax+="$f"$'\n'
done < <(git ls-files '*.sh')
section "Shell scripts without set -u / pipefail" "${lax%$'\n'}"

# 7. Debt markers (count + locations).
debt=$(git grep -nE '\b(TODO|FIXME|XXX|HACK)\b|ponytail:' -- ':!*.md' ':!*.patch' ':!.agents/skills/hygiene/*' || true)
section "Debt markers ($(printf '%s' "$debt" | grep -c . || true))" "$debt"

# 8. Commented-out Nix code blocks (3+ consecutive '# foo = ...;' lines).
commented=$(git ls-files '*.nix' | xargs awk '
  FNR==1 {run=0}
  /^[[:space:]]*#[[:space:]]*[A-Za-z0-9_."${}-]+[[:space:]]*=.*;[[:space:]]*$/ {run++; if (run==3) print FILENAME":"FNR; next}
  {run=0}' || true)
section "Commented-out Nix blocks (file:line of 3rd line)" "$commented"

# 9. Git-tracked direct children missing from their folder README.md.
missing_readme=""
while IFS= read -r readme; do
  dir="${readme%/README.md}"
  [[ "$dir" == nixos/desktop/plymouth/images ]] && continue
  while IFS= read -r child; do
    [[ "$child" == README.md ]] && continue
    grep -qF -- "$child" "$readme" || missing_readme+="$dir/$child (missing from $readme)"$'\n'
  done < <(git ls-files -- "$dir/" | grep -v '^nixos/desktop/plymouth/images/' | while IFS= read -r p; do
    rel="${p#"$dir/"}"
    printf '%s\n' "${rel%%/*}"
  done | sort -u)
done < <(git ls-files -- nixos/ modules/ installer/ tests/ .agents/ | grep -E '/README\.md$')
section "Files missing from folder README" "${missing_readme%$'\n'}"

if (( found == 0 )); then
  echo "hygiene scan: clean"
fi
exit "$found"
