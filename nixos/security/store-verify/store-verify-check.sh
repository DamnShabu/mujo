#!/usr/bin/env bash
# Self-check for store-verify.nix: signs the host's toplevel with a throwaway
# key, then runs the initrd's verifier in a bwrap sandbox laid out like the
# initrd (/sysroot, /nixos-closure, /etc/mujo-store.pub) against a clean store
# and against tampered copies. Offline, unprivileged; prints PASS/FAIL.
set -euo pipefail
cd "$(dirname -- "${BASH_SOURCE[0]}")/../../.."

build() { nix build --no-link --print-out-paths "$@" 2>/dev/null | tail -n1; }
host=.#nixosConfigurations.main.config.system.build
top=$(build "$host.toplevel")
sign=$(build "$host.mujoStoreSign")/bin/mujo-store-sign
verify=$(build "$host.mujoStoreVerify")/bin/mujo-store-verify
bwrap=$(build nixpkgs#bubblewrap)/bin/bwrap
openssl=$(build nixpkgs#openssl.bin)/bin/openssl

t=$(mktemp -d)
mkdir -p "$t/sbctl/keys/db" "$t/ms" "$t/empty"
touch "$t/sbctl/keys/db/db.key"
"$openssl" genpkey -algorithm ed25519 -out "$t/sbctl/mujo-store.key"
"$openssl" pkey -in "$t/sbctl/mujo-store.key" -pubout -out "$t/pub"
ln -s "$top" "$t/system-1-link"

"$bwrap" --dev-bind / / --tmpfs /var/lib --bind "$t/sbctl" /var/lib/sbctl \
  --tmpfs /nix/var --bind /nix/var/nix /nix/var/nix --bind "$t/ms" /nix/var/mujo-store \
  "$sign" install --system x86_64-linux "$t/system-1-link"

# A writable copy of linux-pam (pam_unix.so: what an attacker would patch).
pam=$(nix-store -qR "$top" | grep -m1 -- '-linux-pam-')
copy() { cp -r "$pam" "$t/$1" && chmod -R u+w "$t/$1"; }
so() { find "$t/$1" -name pam_unix.so | head -n1; }

fails=0
check() { # <name> <expected result prefix> [bwrap args]
  local name=$1 want=$2 got
  shift 2
  mkdir -p "$t/run-$name"
  "$bwrap" --ro-bind /nix /nix --ro-bind / /sysroot --tmpfs /sysroot/nix/var \
    --bind "$t/ms" /sysroot/nix/var/mujo-store --ro-bind "$t/pub" /etc/mujo-store.pub \
    --bind "$t/run-$name" /run --dev /dev --proc /proc --symlink "$top" /nixos-closure \
    "$@" "$verify" 2>/dev/null || true
  got=$(head -n1 "$t/run-$name/mujo-store-verify" 2>/dev/null || echo none)
  if [[ $got == "$want"* ]]; then echo "PASS $name"; else echo "FAIL $name: $got"; fails=1; fi
}

check clean ok
copy mod && echo x >> "$(so mod)"
check modified-file "TAMPERED: Changed" --bind "$t/mod" "/sysroot$pam"
copy add && touch "$t/add/evil"
check added-file "TAMPERED: Changed" --bind "$t/add" "/sysroot$pam"
copy mode && chmod 755 "$(so mode)"
check changed-mode "TAMPERED: Changed" --bind "$t/mode" "/sysroot$pam"
cp -r "$t/ms" "$t/forged" && sed -i '2s/^./0/' "$t/forged/${top##*/}"
check forged-manifest "TAMPERED: No valid" --bind "$t/forged" /sysroot/nix/var/mujo-store
check no-manifest "TAMPERED: No valid" --bind "$t/empty" /sysroot/nix/var/mujo-store
"$openssl" genpkey -algorithm ed25519 2>/dev/null | "$openssl" pkey -pubout -out "$t/otherpub"
check other-key "TAMPERED: No valid" --ro-bind "$t/otherpub" /etc/mujo-store.pub

chmod -R u+w "$t" && rm -r "$t"
exit "$fails"
