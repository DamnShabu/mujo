#!/usr/bin/env bash
# Boot the GUI VM (gui.sh) with a random password nobody ever sees.
# The password is never printed or saved; root login and serial autologin are
# disabled. Drive the VM through the sockets in DIR (qmp, serial, vnc — see
# gui.sh). Each run rebuilds the disk image because the LUKS key changes.
#
#   bash tests/vm/redteam.sh DIR
set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
dir=${1:?usage: redteam.sh DIR}

# The flake source is git: an unstaged tests/vm/redteam-vm.nix is invisible here.
if ! git -C "$repo" ls-files --error-unmatch tests/vm/redteam-vm.nix >/dev/null 2>&1; then
  echo "tests/vm/redteam-vm.nix is not tracked by git; run 'git add' first." >&2
  exit 1
fi

pw=$(head -c 32 /dev/urandom | base64 | tr -d '/+=\n')
hash=$(printf '%s\n' "$pw" | nix shell nixpkgs#mkpasswd -c mkpasswd -m yescrypt --stdin)

MUJO_VM_PW="$pw" \
MUJO_VM_PWHASH="$hash" \
MUJO_VM_MODULES="$repo/tests/vm/redteam-vm.nix" \
  exec bash "$repo/tests/vm/gui.sh" "$dir"
