#!/usr/bin/env bash
# passwd changes the data volume's password with the login password
# (nixos/security/data-lock/data-lock.nix), in the VM of gui.sh, freshly booted:
#
#   bash tests/vm/gui.sh DIR &   # wait for it to boot
#   bash tests/vm/passwd-sync.sh DIR
set -uo pipefail
dir=$(realpath "${1:?usage: passwd-sync.sh DIR}")
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# cryptsetup, jq, mkpasswd and socat aren't on the system PATH: the ones the
# PAM scripts use
tools='sync=$(grep -o "/nix/store/[^ ]*mujo-passwd-sync" /etc/pam.d/passwd); unl=$(grep -o "/nix/store/[^ ]*mujo-data-unlock-pam" /etc/pam.d/greetd); PATH=$PATH:$(sed -n "s/^PATH=//p" $sync):$(dirname $(grep -o "/nix/store/[^ ]*/bin/socat" $unl))'
root() { python3 "$here/serial.py" "$dir/serial" "$tools; $1"; }
fails=0
check() {
  if root "$2 && echo yes || echo no" | grep -qw yes; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
# The user's own passwd on the serial tty, answering its prompts one by one
# (passwd flushes input typed ahead of a prompt): old, new, new.
passwd_as_user() {
  python3 - "$dir/serial" "$@" <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.settimeout(0.5)
def read(t):
    b = b""; end = time.time() + t
    while time.time() < end:
        try: b += s.recv(65536)
        except socket.timeout: pass
    return b.decode(errors="replace")
s.sendall(b"runuser -u $(id -un 1000) -- passwd; echo PASSWD-EXIT=$?\n")
end_all = time.time() + 90
out = read(3)
for a in sys.argv[2:]:
    s.sendall(a.encode() + b"\n"); out += read(4)
out += read(6)
while "PASSWD-EXIT=" not in out and time.time() < end_all: out += read(2)
print(out)
PY
}
user=$(root 'id -un 1000' | tr -d '[:space:]')
luks() { echo "printf %s '$1' | cryptsetup open --test-passphrase --key-file=- /dev/btrfs_vg/data"; }
# password slots: those no token (TPM2, FIDO2, recovery key) names
slots='[ "$(cryptsetup luksDump --dump-json-metadata /dev/btrfs_vg/data | jq "[.tokens[].keyslots[]] as \$t | .keyslots | keys - \$t | length")" = 1 ]'
perl=$(nix build --no-link --print-out-paths "nixpkgs#perl^out")/bin/perl
hashok() { # hashok PASS FILE: FILE holds a hash of PASS (checked here, the VM has no perl)
  h=$(root "cat $2" | tr -d '[:space:]')
  [ "$($perl -e 'print crypt($ARGV[0], $ARGV[1])' "$1" "$h")" = "$h" ]
}

check "boot: data closed" '! [ -e /dev/mapper/data ]'
out=$(passwd_as_user secretsecret newsecret1 newsecret1)
echo "$out" | grep -q 'the data is locked' && echo "ok   locked: passwd explains" || { echo "FAIL locked: passwd explains"; fails=$((fails + 1)); }
check "locked: passwd refused" "! { echo '$out' | grep -q PASSWD-EXIT=0; }"
check "locked: login password unchanged" "! $(luks newsecret1) && $(luks secretsecret)"

root "printf %s secretsecret | runuser -u $user -- env PATH=\$PATH socat -t 120 - UNIX-CONNECT:/run/mujo-unlock.sock" | grep -q ok \
  && echo "ok   unlock" || { echo "FAIL unlock"; fails=$((fails + 1)); }
check "unlock: key in the dm table" "! dmsetup table --showkeys data | cut -d' ' -f5 | grep -q '^:'"
# A recovery key as systemd-cryptenroll leaves one: slot 7, named by a token.
# passwd must keep it (it once killed every old slot, TPM2 and recovery too).
root "printf %s secretsecret > /run/pw && printf %s recoverykey1234 > /run/rk &&
  cryptsetup luksAddKey -q --new-key-slot 7 --key-file=/run/pw /dev/btrfs_vg/data /run/rk &&
  echo '{\"type\":\"systemd-recovery\",\"keyslots\":[\"7\"]}' | cryptsetup token import /dev/btrfs_vg/data; rm -f /run/pw /run/rk" >/dev/null
check "recovery slot added" "$(luks recoverykey1234)"

out=$(passwd_as_user secretsecret newsecret1 newsecret1)
echo "$out" | grep -q PASSWD-EXIT=0 && echo "ok   open: passwd succeeds" || { echo "FAIL open: passwd succeeds"; echo "$out" | tail -20; fails=$((fails + 1)); }
check "data opens with the new password" "$(luks newsecret1)"
check "data no longer opens with the old one" "! $(luks secretsecret)"
check "one password slot left" "$slots"
check "recovery slot kept" "$(luks recoverykey1234)"
hashok newsecret1 /persist/passwd && echo "ok   /persist/passwd has the new password" || { echo "FAIL /persist/passwd has the new password"; fails=$((fails + 1)); }
check "/persist/passwd root's only" '[ "$(stat -c %U:%G:%a /persist/passwd)" = root:root:600 ]'
check "no volume key left in /run" '! ls /run/mujo-vk.* 2>/dev/null'
check "login takes the new password" "printf 'newsecret1\\0' | runuser -u $user -- /run/wrappers/bin/unix_chkpwd $user nullok"

out=$(passwd_as_user newsecret1 secretsecret secretsecret)
echo "$out" | grep -q PASSWD-EXIT=0 && echo "ok   change back" || { echo "FAIL change back"; fails=$((fails + 1)); }
check "back: data opens with the first password" "$(luks secretsecret) && ! $(luks newsecret1) && $slots"

echo "$fails failed"
exit $((fails > 0))
