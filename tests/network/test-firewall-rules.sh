#!/usr/bin/env bash
# SEC-008: network stack hardening sysctls and anti-spoofing.
set -euo pipefail
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

echo "=== Running Network Stack Security Tests ==="

check_sysctl "net.ipv4.conf.all.rp_filter" "1"
check_sysctl "net.ipv4.conf.all.accept_redirects" "0"
check_sysctl "net.ipv4.conf.all.send_redirects" "0"
check_sysctl "net.ipv4.conf.all.accept_source_route" "0"
check_sysctl "net.ipv4.tcp_syncookies" "1"
check_sysctl "net.ipv4.tcp_rfc1337" "1"
check_sysctl "net.ipv6.conf.all.addr_gen_mode" "2"

# The firewall must actually be loaded, not merely declared in the module.
if [[ $EUID -eq 0 ]]; then
  for t in iptables ip6tables; do
    if ! rules="$("${t}-save" -t filter 2>/dev/null)"; then
      fail "${t}: ${t}-save -t filter failed"
      continue
    fi

    if ! grep -qx -- '-A INPUT -j nixos-fw' <<<"$rules"; then
      fail "${t}: INPUT does not jump to nixos-fw"
      continue
    fi

    early_accept="$(awk '/^-A INPUT -j nixos-fw$/{exit} /^-A INPUT( .*)? -j ACCEPT$/{print; exit}' <<<"$rules")"
    if [[ -n "$early_accept" ]]; then
      fail "${t}: INPUT accepts before nixos-fw: ${early_accept}"
      continue
    fi

    last_fw_rule="$(grep -E '^-A nixos-fw ' <<<"$rules" | tail -n 1 || true)"
    if [[ "$last_fw_rule" != "-A nixos-fw -j nixos-fw-log-refuse" && "$last_fw_rule" != "-A nixos-fw -j nixos-fw-refuse" ]] || \
       ! grep -qE '^-A nixos-fw-refuse .*-j (DROP|REJECT)' <<<"$rules"; then
      fail "${t}: default is not refuse"
      continue
    fi

    # the allowlist pins inbound exposure; opening a port means updating it here on purpose.
    fw_bad=0
    while IFS= read -r line; do
      [[ "$line" == *" -i lo "* ]] && continue
      [[ "$line" == *"--ctstate "* && "$line" == *"ESTABLISHED"* ]] && continue

      proto="any"
      dport="any"
      iface="any"
      read -ra tokens <<<"$line"
      for ((i = 0; i < ${#tokens[@]}; i++)); do
        case "${tokens[i]}" in
          -p) proto="${tokens[i + 1]:-any}" ;;
          --dport) dport="${tokens[i + 1]:-any}" ;;
          -i) iface="${tokens[i + 1]:-any}" ;;
        esac
      done
      key="${proto}:${dport}:${iface}"

      case "$key" in
        tcp:25565:eno1|tcp:25566:eno1|tcp:53:podman+|udp:53:podman+) ;;
        udp:546:any|ipv6-icmp:any:any|icmpv6:any:any)
          if [[ "$t" != "ip6tables" ]]; then
            fail "${t}: unexpected open port (${key}): ${line}"
            fw_bad=1
          fi
          ;;
        *)
          fail "${t}: unexpected open port (${key}): ${line}"
          fw_bad=1
          ;;
      esac
    done < <(grep -E '^-A nixos-fw .* -j nixos-fw-accept$' <<<"$rules" || true)

    if [[ $fw_bad -eq 0 ]]; then
      pass "${t}: nixos-fw default refuse and inbound ports match allowlist"
    fi
  done
else
  skip "Firewall ruleset unreadable as $(id -un); re-run as root"
fi

# Mullvad VPN killswitch and DNS leak checks (socket is group wheel).
if ! command -v mullvad >/dev/null 2>&1; then
  skip "mullvad CLI not installed"
else
  lockdown="$(mullvad lockdown-mode get 2>/dev/null || true)"
  logged_in=1
  if [[ "$lockdown" == *": on" ]]; then
    pass "mullvad lockdown-mode is on"
  else
    acct_out="$(mullvad account get 2>&1 || true)"
    if grep -qi 'not logged in' <<<"$acct_out"; then
      skip "mullvad lockdown-mode is off (logged out by design)"
      logged_in=0
    else
      fail "mullvad lockdown-mode is not on: ${lockdown}"
    fi
  fi

  if [[ $logged_in -eq 1 ]]; then
    autoconnect="$(mullvad auto-connect get 2>/dev/null || true)"
    if [[ "$autoconnect" == *": on" ]]; then
      pass "mullvad auto-connect is on"
    else
      fail "mullvad auto-connect is not on: ${autoconnect}"
    fi

    status_line="$(mullvad status 2>/dev/null | head -n 1 || true)"
    if [[ "$status_line" == "Connected" ]]; then
      pass "mullvad status is Connected"
    else
      fail "mullvad status is '${status_line}' — traffic is blocked or leaking"
    fi
  fi
fi

if command -v resolvectl >/dev/null 2>&1; then
  dns_leak=0
  link_re='^Link[[:space:]]+[0-9]+[[:space:]]+\(([^)]+)\):[[:space:]]*(.+)$'
  while IFS= read -r line; do
    if [[ "$line" =~ ^Global:[[:space:]]*(.+)$ ]]; then
      fail "DNS leak: Global has DNS servers (${BASH_REMATCH[1]})"
      dns_leak=1
    elif [[ "$line" =~ $link_re ]]; then
      link_name="${BASH_REMATCH[1]}"
      servers="${BASH_REMATCH[2]}"
      if [[ "$link_name" != "wg0-mullvad" ]]; then
        fail "DNS leak: ${link_name} has DNS servers (${servers})"
        dns_leak=1
      fi
    fi
  done < <(resolvectl dns 2>/dev/null || true)

  if [[ $dns_leak -eq 0 ]]; then
    pass "resolvectl dns has no servers outside wg0-mullvad"
  fi

  if resolvectl status 2>/dev/null | grep -qi 'Fallback DNS'; then
    fail "DNS leak: resolvectl status reports Fallback DNS servers"
  else
    pass "resolvectl status has no Fallback DNS servers"
  fi
fi

report
