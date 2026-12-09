#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
perl_script="$repo_root/nixos/core/impermanence/_persist-dirs.pl"

impermanence_src="$(nix eval --raw --impure --expr "(builtins.getFlake \"$repo_root\").inputs.impermanence.outPath")"
create_dirs_bash="$impermanence_src/create-directories.bash"
if [[ ! -f $create_dirs_bash ]]; then
  echo "Missing upstream create-directories.bash at $create_dirs_bash" >&2
  exit 1
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

user="$(id -un)"
group="$(id -gn)"

setup_tree() {
  local t="$1"
  mkdir -p "$t/src/real_prefix$t/tgt" "$t/src$t/tgt" "$t/tgt/preexist"
  mkdir -p "$t/src$t/tgt/existing_dir"
  chmod 0750 "$t/src$t/tgt/existing_dir"
  chmod 0700 "$t/tgt/preexist"
  ln -s real_prefix "$t/src/sym_prefix"
  mkdir -p "$t/src/regular_file"
  # Replace regular_file/$t/tgt parent with a regular file so mkdir fails
  rm -rf "$t/src/regular_file"
  : > "$t/src/regular_file"
}

write_runner() {
  local out="$1"
  local cmd_prefix="$2"
  local t="$3"
  {
    echo '#!/usr/bin/env bash'
    echo '_status=0'
    echo 'trap "_status=1" ERR'
    emit() {
      printf '%s' "$cmd_prefix"
      for a in "$@"; do
        printf ' %q' "$a"
      done
      printf '\n'
    }
    emit '' "$t/src/plain_base" "$user" "$group" '0755' ''
    emit '' "$t/src/plain_base/sub" "$user" "$group" '0700' ''
    emit "$t/src" "$t/tgt/existing_dir" "$user" "$group" '0755' ''
    emit "$t/src" "$t/tgt/with space" "$user" "$group" '0755' ''
    emit "$t/src" "$t/tgt/with space/child" "$user" "$group" '0700' ''
    emit "$t/src/sym_prefix" "$t/tgt/sym_child" "$user" "$group" '0750' ''
    emit "$t/src" "$t/tgt/preexist" "$user" "$group" '0750' ''
    emit "$t/src" "$t/tgt/symmode" "$user" "$group" 'u=rwx,g=,o=' ''
    emit "$t/src/regular_file" "$t/tgt/fail_child" "$user" "$group" '0755' ''
    emit "$t/src" "$t/tgt/after_fail" "$user" "$group" '0700' ''
    echo 'exit $_status'
  } > "$out"
}

tree_a="$tmpdir/A"
tree_b="$tmpdir/B"
setup_tree "$tree_a"
setup_tree "$tree_b"

runner_a="$tmpdir/runner_a.sh"
runner_b="$tmpdir/runner_b.sh"
write_runner "$runner_a" "bash $(printf '%q' "$create_dirs_bash")" "$tree_a"
write_runner "$runner_b" "/nix/store/00000000000000000000000000000000-persistence-create-directories" "$tree_b"

set +e
bash "$runner_a" >"$tmpdir/out_a" 2>"$tmpdir/err_a"
rc_a=$?
perl "$perl_script" "$runner_b" >"$tmpdir/out_b" 2>"$tmpdir/err_b"
rc_b=$?
set -e

if [[ $rc_a -ne 1 || $rc_b -ne 1 ]]; then
  echo "Expected both exit codes to be 1, got bash=$rc_a perl=$rc_b" >&2
  exit 1
fi

if [[ ! -d "$tree_a/tgt/after_fail" || ! -d "$tree_b/tgt/after_fail" ]]; then
  echo "Expected after_fail entry to run after failing entry" >&2
  exit 1
fi

snap_a="$tmpdir/snap_a"
snap_b="$tmpdir/snap_b"
(cd "$tree_a" && find . -printf '%P %m %u %g %y\n' | sed "s|${tree_a#/}|TREE|g" | LC_ALL=C sort > "$snap_a")
(cd "$tree_b" && find . -printf '%P %m %u %g %y\n' | sed "s|${tree_b#/}|TREE|g" | LC_ALL=C sort > "$snap_b")

if ! diff -u "$snap_a" "$snap_b"; then
  echo "Tree mismatch between upstream create-directories.bash and _persist-dirs.pl" >&2
  exit 1
fi

echo "persist-dirs-check: PASS (exit=$rc_b, $(wc -l < "$snap_b") entries matched)"
