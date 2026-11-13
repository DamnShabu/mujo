#!/usr/bin/env bash
# Red-team matrix (docs/security-tests.md §1, plan Phase 41).
#
# Every check below is an attempt to *violate* a guarantee Mujo makes. The
# expected result is always DENIED. A check that cannot run says so; a check
# that succeeds in breaking out is a failure, never a skip.
set -euo pipefail
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

echo "=== Running Red-Team Boundary Violation Tests ==="

# denied <label> <command...> — the command is the attack; it must not succeed.
denied() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    fail "$label — the boundary was crossed"
  else
    pass "$label"
  fi
}

# ── kernel surface ───────────────────────────────────────────────────────
# kexec is how a local root turns "I own this boot" into "I own the next one"
# without touching the bootloader.
if [ -r /proc/sys/kernel/kexec_load_disabled ]; then
  if [ "$(cat /proc/sys/kernel/kexec_load_disabled)" = "1" ]; then
    pass "kexec -> replace the running kernel (disabled)"
  else
    fail "kexec -> replace the running kernel — kexec_load_disabled is 0"
  fi
else
  skip "kernel.kexec_load_disabled is not exposed by this kernel"
fi

# kernel.dmesg_restrict gates on CAP_SYSLOG, which root holds. Running this as
# root would report a breach on a correctly configured system, so say what could
# not be tested instead of failing the invariant.
if [ "$(id -u)" -eq 0 ]; then
  skip "kernel ring buffer read — running as root, which holds CAP_SYSLOG; re-run as the user"
else
  denied "unprivileged read of the kernel ring buffer" sh -c 'dmesg'
fi

report
