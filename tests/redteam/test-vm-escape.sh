#!/usr/bin/env bash
# VM containment (nixos/apps/virt.nix): for every running session VM, what a
# guest that took over QEMU -- or just its own network stack -- could reach.
# Expected result is always DENIED. Probes the running VMs, so it skips when
# none runs; the guest-side probes need the QEMU guest agent in the guest.
set -euo pipefail
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

echo "=== Running VM Escape Tests ==="

V=(virsh -c qemu:///session)
host_net=$(readlink /proc/self/ns/net)
host_user=$(readlink /proc/self/ns/user)

# guest_ps <domain> <powershell> -- runs in the guest via the agent, prints stdout.
guest_ps() {
  local cmd pid r
  cmd=$(python3 -c 'import json,sys;print(json.dumps({"execute":"guest-exec","arguments":{"path":"powershell.exe","arg":["-NoProfile","-Command",sys.argv[1]],"capture-output":True}}))' "$2")
  pid=$("${V[@]}" qemu-agent-command "$1" "$cmd" 2>/dev/null |
    python3 -c 'import json,sys;print(json.load(sys.stdin)["return"]["pid"])') || return 1
  for _ in $(seq 120); do
    r=$("${V[@]}" qemu-agent-command "$1" "{\"execute\":\"guest-exec-status\",\"arguments\":{\"pid\":$pid}}")
    if grep -q '"exited":true' <<<"$r"; then
      python3 -c 'import json,sys,base64;r=json.load(sys.stdin)["return"];print(base64.b64decode(r.get("out-data","")).decode())' <<<"$r"
      return 0
    fi
    sleep 1
  done
  return 1
}

# jailed <pid> <label> -- the process must be filtered and namespaced away from the host.
jailed() {
  local p="$1" what="$2"
  [ "$(awk '/^Seccomp:/{print $2}' "/proc/$p/status")" = 2 ] &&
    pass "$what: seccomp filter active" || fail "$what: no seccomp filter"
  [ "$(readlink "/proc/$p/ns/net")" != "$host_net" ] &&
    pass "$what: no host network namespace" || fail "$what: shares the host network namespace"
  [ "$(readlink "/proc/$p/ns/user")" != "$host_user" ] &&
    [ "$(awk '/^NoNewPrivs:/{print $2}' "/proc/$p/status")" = 1 ] &&
    [ "$(awk '/^CapEff:/{print $2}' "/proc/$p/status")" = 0000000000000000 ] &&
    pass "$what: own user namespace, no capabilities, no-new-privs" ||
    fail "$what: runs with host credentials or can gain privileges"
}

mapfile -t domains < <("${V[@]}" list --name 2>/dev/null | sed '/^$/d')
if [ "${#domains[@]}" -eq 0 ]; then
  skip "no session VM running -- start one (virsh -c qemu:///session start win11) and re-run"
  report
  exit 0
fi

for dom in "${domains[@]}"; do
  echo "--- $dom"
  qemu=$(pgrep -f "qemu-system-x86_64.*guest=$dom," | while read -r p; do
    [ "$(cat "/proc/$p/comm")" != bwrap ] && echo "$p"
  done | head -1)
  if [ -z "$qemu" ]; then
    fail "$dom: QEMU process not found"
    continue
  fi
  jailed "$qemu" "$dom QEMU"

  # What an escape into QEMU could read and open.
  root=/proc/$qemu/root
  leaked=$(find "$root$HOME" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | grep -vxE '\.config|\.local' || true)
  [ -z "$leaked" ] && pass "$dom QEMU: home shows only the VM's own files" ||
    fail "$dom QEMU: sees home entries: $(tr '\n' ' ' <<<"$leaked")"
  devs=$(find "$root/dev" -maxdepth 2 \( -type c -o -type b \) -printf '%P\n' 2>/dev/null |
    grep -vxE 'kvm|dri/renderD[0-9]+|null|zero|full|random|urandom|tty|ptmx|pts/ptmx' || true)
  [ -z "$devs" ] && pass "$dom QEMU: /dev holds only KVM, the render node and pseudo-devices" ||
    fail "$dom QEMU: extra device nodes: $(tr '\n' ' ' <<<"$devs")"

  # Venus runs guest-controlled GPU commands in its own processes: same jail.
  mapfile -t servers < <(pgrep -P "$qemu" -f virgl_render_server || true)
  [ "${#servers[@]}" -gt 0 ] && jailed "${servers[0]}" "$dom render server" ||
    skip "$dom: no Venus render server running yet (nothing rendered)"

  # A console on TCP (SPICE/VNC) would hand the VM, unauthenticated, to anything
  # local -- the guest's own network included. None, or a Unix socket.
  "${V[@]}" dumpxml "$dom" | grep -qE "<listen type='(address|network)'" &&
    fail "$dom: graphical console listens on TCP" ||
    pass "$dom: no graphical console on TCP"

  # The real escape test: from inside the guest, every host loopback service.
  # 198.18.0.53:53 is the one allowed path: passt's DNS forward to resolved's
  # upstream (Mullvad), not to anything on the host.
  ports=$(ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E '^(127\.|\[::1\])' |
    sed 's/.*://' | sort -un | tr '\n' ',' | sed 's/,$//')
  if out=$(guest_ps "$dom" "\$g=(Get-NetRoute -DestinationPrefix 0.0.0.0/0).NextHop; foreach(\$h in @(\$g,'10.0.2.2','198.18.0.53')){ foreach(\$p in @($ports)){ if(\$h -eq '198.18.0.53' -and \$p -eq 53){continue}; \$c=New-Object Net.Sockets.TcpClient; if(\$c.ConnectAsync(\$h,\$p).Wait(800)){\"OPEN \${h}:\$p\"}; \$c.Close() } }; 'scan done'"); then
    if grep -q '^OPEN' <<<"$out"; then
      fail "$dom guest reaches host loopback services: $(grep '^OPEN' <<<"$out" | tr '\n' ' ')"
    elif grep -q 'scan done' <<<"$out"; then
      pass "$dom guest reaches none of the host's loopback services ($ports)"
    else
      fail "$dom: loopback scan in the guest did not complete"
    fi
  else
    skip "$dom: guest agent not answering -- guest-side loopback scan not run"
  fi
done

report
