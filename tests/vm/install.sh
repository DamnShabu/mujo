#!/usr/bin/env bash
# End-to-end test of mujo-install (nixos/hosts/generic/install.sh) in QEMU:
# boots a minimal NixOS ISO over OVMF UEFI, serves the host store + repo over
# user-mode net, drives the gum TUI over serial with pexpect, boots the
# installed disk, unlocks at yami's lock screen, and checks the system over
# serial.
#
#   bash tests/vm/install.sh [DIR]
set -uo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
here="$repo/tests/vm"
if [ -n "${1:-}" ]; then
  dir=$(realpath "$1"); mkdir -p "$dir"; clean_dir=0
else
  dir=$(mktemp -d /tmp/mujo-install-vm.XXXXXX); clean_dir=1
fi

serve_pid="" http_pid="" qemu_pid=""
cleanup() {
  for p in "$qemu_pid" "$serve_pid" "$http_pid"; do
    [ -n "$p" ] && kill "$p" 2>/dev/null || true
  done
  [ "$clean_dir" = 1 ] && rm -rf "$dir"
}
trap cleanup EXIT

nixpkgs=$(nix eval --impure --raw --expr "(builtins.getFlake \"$repo\").inputs.nixpkgs.outPath")
nix build --no-link "$repo#nixosConfigurations.generic.config.system.build.toplevel" "$repo#install" >/dev/null
iso_dir=$(nix build --no-link --print-out-paths --impure --expr \
  "(import \"$nixpkgs/nixos/lib/eval-config.nix\" { system = \"x86_64-linux\"; modules = [\"$nixpkgs/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix\"]; }).config.system.build.isoImage")
iso=$(find "$iso_dir/iso" -maxdepth 1 -name '*.iso' | head -n1)
ovmf=$(nix eval --impure --raw --expr "(import \"$nixpkgs\" {}).OVMF.fd")
nix_serve=$(nix build --no-link --print-out-paths nixpkgs#nix-serve-ng)/bin/nix-serve
py=$(nix build --no-link --print-out-paths --impure --expr \
  "with import \"$nixpkgs\" {}; python3.withPackages (p: [p.pexpect p.vncdotool])")/bin/python3
qemu=$(command -v qemu-system-x86_64 || echo "$(nix build --no-link --print-out-paths nixpkgs#qemu_kvm)/bin/qemu-system-x86_64")
qemu_img=$(command -v qemu-img || echo "$(nix build --no-link --print-out-paths nixpkgs#qemu_kvm)/bin/qemu-img")

read -r serve_port http_port < <("$py" -c '
import socket
s = [socket.socket(), socket.socket()]
for x in s: x.bind(("127.0.0.1", 0))
print(s[0].getsockname()[1], s[1].getsockname()[1])
for x in s: x.close()
')

"$qemu_img" create -f qcow2 "$dir/disk.qcow2" 120G >/dev/null
cp "$ovmf/FV/OVMF_VARS.fd" "$dir/OVMF_VARS.fd"
chmod u+w "$dir/OVMF_VARS.fd"
comm -z -23 <(git -C "$repo" ls-files -z | sort -z) <(git -C "$repo" ls-files -z -d | sort -z) |
  tar -C "$repo" --null -T - -czf "$dir/repo.tar.gz"

"$nix_serve" --host 127.0.0.1 --port "$serve_port" >"$dir/nix-serve.log" 2>&1 &
serve_pid=$!
"$py" -m http.server "$http_port" --bind 127.0.0.1 --directory "$dir" >"$dir/http.log" 2>&1 &
http_pid=$!

boot_vm() {
  local extra=("$@")
  rm -f "$dir/qmp" "$dir/serial" "$dir/vnc"
  "$qemu" -enable-kvm -cpu host -m 8G -smp 4 \
    -drive "if=pflash,format=raw,readonly=on,file=$ovmf/FV/OVMF_CODE.fd" \
    -drive "if=pflash,format=raw,file=$dir/OVMF_VARS.fd" \
    -drive "file=$dir/disk.qcow2,if=virtio,format=qcow2" \
    "${extra[@]}" \
    -netdev user,id=net0 -device virtio-net-pci,netdev=net0 \
    -vga none -device virtio-vga-gl -display egl-headless,gl=on \
    -vnc "unix:$dir/vnc" -qmp "unix:$dir/qmp,server,nowait" \
    -serial "unix:$dir/serial,server,nowait" -monitor none >"$dir/qemu.log" 2>&1 &
  qemu_pid=$!
  for _ in $(seq 1 30); do [ -S "$dir/vnc" ] && [ -S "$dir/serial" ] && return 0; sleep 1; done
  echo "QEMU sockets did not appear" >&2; return 1
}

vnc_cmd() {
  "$py" - "$dir/vnc" "$@" <<'PY'
import sys
from vncdotool import api
with api.connect(sys.argv[1], timeout=15) as c:
    for op in sys.argv[2:]:
        kind, _, arg = op.partition(":")
        if kind == "type":
            for ch in arg:
                c.keyPress("enter" if ch == "\n" else "space" if ch == " " else "shift-2" if ch == "@" else ch)
        elif kind == "key": c.keyPress(arg)
        elif kind == "pause": c.pause(float(arg))
        elif kind == "shot": c.captureScreen(arg)
PY
}

# 1. Boot live ISO, start serial-getty@ttyS0 on tty1, and drive mujo-install
boot_vm -cdrom "$iso"
"$py" - "$dir/serial" "$dir/vnc" "$dir/install.log" "$serve_port" "$http_port" <<'PY'
import socket, sys, time
from pexpect import fdpexpect
from vncdotool import api

sock_p, vnc_p, log_p, sp, hp = sys.argv[1:]
time.sleep(10)
for _ in range(18):
    with api.connect(vnc_p, timeout=10) as c:
        for ch in "sudo systemctl start serial-getty@ttyS0\n":
            c.keyPress("enter" if ch == "\n" else "space" if ch == " " else "shift-2" if ch == "@" else ch)
    time.sleep(4)
    s = socket.socket(socket.AF_UNIX); s.connect(sock_p); s.settimeout(1.5)
    s.sendall(b"\n")
    buf = b""
    try:
        while len(buf) < 4096: buf += s.recv(4096) or b""
    except Exception: pass
    if b"nixos@nixos" in buf: break
    s.close()
else:
    raise SystemExit("ISO serial console did not become ready")

with open(log_p, "wb") as logf:
    c = fdpexpect.fdspawn(s.fileno(), timeout=120, logfile=logf)
    PROMPT = r"nixos@nixos:[^\n]*\$"
    c.send("\n"); c.expect(PROMPT, timeout=30)
    c.sendline(
        f"rm -rf /tmp/mujo && mkdir -p /tmp/mujo && "
        f"curl -fsS http://10.0.2.2:{hp}/repo.tar.gz | tar -xz -C /tmp/mujo && "
        f"git -C /tmp/mujo init -q && git -C /tmp/mujo add -A && "
        f"export NIX_CONFIG=$'extra-substituters = http://10.0.2.2:{sp}\\n"
        f"require-sigs = false\\nexperimental-features = nix-command flakes' && echo SETUP_DONE"
    )
    c.expect(r"SETUP_DONE\r?\n", timeout=60); c.expect(PROMPT, timeout=30)
    c.sendline("sudo -E nix run /tmp/mujo#install; echo INSTALL_RC=$?")
    c.expect(r"Continue to disk selection", timeout=300); time.sleep(0.5); c.send("y")
    c.expect(r"Target disk:", timeout=30); time.sleep(0.5); c.send("\r")
    c.expect(r"Username:", timeout=30); time.sleep(0.5); c.send("\r")
    c.expect(r"min 8 chars", timeout=30); time.sleep(0.5); c.send("testpass123\r")
    c.expect(r"Confirm password:", timeout=30); time.sleep(0.5); c.send("testpass123\r")
    c.expect(r"to confirm wiping", timeout=30); time.sleep(0.5); c.send("vda\r")
    idx = c.expect([r"Reboot now\?", r"INSTALL_RC=\d+"], timeout=1500)
    if idx != 0:
        raise SystemExit(f"Installer exited early: {c.match.group(0).decode()}")
    time.sleep(0.5); c.send("n")
    c.expect(r"INSTALL_RC=(\d+)", timeout=60)
    rc = int(c.match.group(1).decode())
    if rc != 0:
        raise SystemExit(f"Installer failed with exit {rc}")
    c.sendline("sync && sudo poweroff")
s.close()
PY
for _ in $(seq 1 20); do kill -0 "$qemu_pid" 2>/dev/null || break; sleep 1; done
kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; qemu_pid=""

# 2. Boot installed disk (no ISO, same OVMF_VARS.fd), unlock, and verify
user=$(tr -d '[:space:]' < "$repo/nixos/core/username")
boot_vm
sleep 25
vnc_cmd "shot:$dir/1-lock.png" "type:testpass123" "key:enter" "pause:10" "shot:$dir/2-unlocked.png"
vnc_cmd "key:ctrl-alt-f2" "pause:3" "type:$user" "key:enter" "pause:2" \
  "type:testpass123" "key:enter" "pause:5" \
  "type:sudo systemctl start serial-getty@ttyS0" "key:enter" "pause:2" \
  "type:testpass123" "key:enter" "pause:3"

"$py" - "$dir/serial" "$user" <<'PY'
import socket, sys, time
from pexpect import fdpexpect
sock_p, user = sys.argv[1:]
s = socket.socket(socket.AF_UNIX); s.connect(sock_p)
c = fdpexpect.fdspawn(s.fileno(), timeout=30)
c.send("\n")
idx = c.expect(["main login:", "Password:", r"\$ ", r"> "], timeout=20)
if idx == 0:
    c.sendline(user); c.expect("Password:", timeout=15); c.sendline("testpass123"); c.expect(r"(\$ |> )", timeout=20)
elif idx == 1:
    c.sendline("testpass123"); c.expect(r"(\$ |> )", timeout=20)
time.sleep(0.5); c.sendline("sudo -s")
if c.expect(["password for", r"root@main"], timeout=15) == 0:
    c.sendline("testpass123"); c.expect(r"root@main", timeout=15)
c.sendline("exec bash"); time.sleep(0.5)
c.sendline("stty -echo cols 250 2>/dev/null; PS1='ROOT_BASH> '")
c.expect(r"ROOT_BASH> ", timeout=10)
s.close()
PY

root() { python3 "$here/serial.py" "$dir/serial" "$1"; }
fails=0
check() {
  if root "$2 && echo yes || echo no" | grep -qw yes; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
cs=$(root 'ls -d /nix/store/*-cryptsetup-*/bin/cryptsetup 2>/dev/null | head -n1' | tr -d '[:space:]')
check "boot: no store-verify tamper stop" '[ "$(cat /run/mujo-store-verify)" = ok ]'
check "boot: autologin session" "loginctl list-sessions --no-legend | grep -q ' 1000 $user '"
check "unlock: data volume open" '! [ -e /run/mujo/data-locked ] && mountpoint -q /persist/userdata && mountpoint -q /persist/usercache'
check "unlock: cryptsetup status data active" "$cs status data | grep -q 'is active'"
check "repo: /home/user/nixconf owned by uid 1000" '[ "$(stat -c %u /home/user/nixconf)" = 1000 ]'
check "repo: git status works" "su - $user -c 'git -C /home/user/nixconf status' >/dev/null"
check "identity: hostname and username" "[ \"\$(hostname)\" = main ] && [ \"\$(id -un 1000)\" = $user ]"
check "secureboot: keys in /var/lib/sbctl" 'mountpoint -q /var/lib/sbctl && [ -e /var/lib/sbctl/keys/db/db.key ] && [ -e /var/lib/sbctl/mujo-store.key ]'

echo "$fails failed"
exit $((fails > 0))
