#!/usr/bin/env bash
# SEC-011: recovery and boot-tampering bypass attempts (plan Phases 27-28).
#
# The guarantee under test: an attacker at the keyboard must not be able to
# reach a root shell or an unauthenticated recovery path, and a recovery path
# must still exist for the owner. Both halves matter -- removing recovery
# entirely turns a failed mount into an unrecoverable machine.
set -euo pipefail
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

echo "=== Running Recovery & Boot Tampering Bypass Tests ==="

# 1. The single setting that decides whether the emergency console hands out a
#    root shell without asking. Its *absence* is the fix.
if grep -rqs 'SYSTEMD_SULOGIN_FORCE' /etc/systemd/ 2>/dev/null; then
  fail "SYSTEMD_SULOGIN_FORCE is set — the emergency console would skip authentication"
else
  pass "SYSTEMD_SULOGIN_FORCE is not set — emergency console demands the root password"
fi

# 2. ...and the recovery path still has to be there to demand it.
if systemctl cat emergency.service >/dev/null 2>&1; then
  pass "emergency.target is available (recovery path not removed)"
else
  fail "emergency.service is missing — a failed mount would have no console to diagnose from"
fi

# 3. Hibernation writes the contents of RAM, unlocked keyring included, to swap.
if grep -qw nohibernate /proc/cmdline; then
  pass "hibernation is disabled on the kernel command line"
else
  fail "'nohibernate' is absent from /proc/cmdline — RAM could be written to swap on suspend"
fi

# 4. Bootloader state. systemd-boot (lanzaboote) sets LoaderInfo, readable
#    without root; bootctl needs root, and lanzaboote writes no
#    loader/entries, so neither can tell which loader is live.
efi=/sys/firmware/efi/efivars
gv=8be4df61-93ca-11d2-aa0d-00e098032b8c
if ls "$efi"/LoaderInfo-* >/dev/null 2>&1; then
  if [ ! -r /boot/loader/loader.conf ]; then
    skip "/boot is root-only (umask=0077); re-run as root to check loader.conf's editor setting"
  elif grep -Eqs '^editor[[:space:]]+(no|false|0)' /boot/loader/loader.conf; then
    pass "systemd-boot kernel command-line editing is disabled"
  else
    fail "systemd-boot allows command-line editing — 'e' then init=/bin/sh is a root shell"
  fi

  # SecureBoot/SetupMode efivars: 4 attribute bytes, then the value.
  sb=$(od -An -tu1 -j4 -N1 "$efi/SecureBoot-$gv" 2>/dev/null | tr -d ' ')
  setup=$(od -An -tu1 -j4 -N1 "$efi/SetupMode-$gv" 2>/dev/null | tr -d ' ')
  if [ "$sb" = 1 ] && [ "$setup" = 0 ]; then
    pass "Secure Boot is enforced (user mode)"
  else
    fail "Secure Boot is not enforced (SecureBoot=${sb:-?}, SetupMode=${setup:-?}; docs/physical-security.md §2a)"
  fi
else
  skip "systemd-boot is not the active loader — GRUB is live, so physical access is root access (AGENTS.md)"
fi

# 5. Kernel lockdown, when the boot chain is signed, is what stops root from
#    reading keys straight out of kernel memory.
if [ -r /sys/kernel/security/lockdown ]; then
  mode=$(sed -n 's/.*\[\(.*\)\].*/\1/p' /sys/kernel/security/lockdown)
  case "$mode" in
    integrity | confidentiality) pass "kernel lockdown is active ($mode)" ;;
    *) skip "kernel lockdown is '$mode' — known gap: modules are unsigned until their certificates are in the kernel, so lockdown would refuse them (docs/physical-security.md)" ;;
  esac
else
  skip "kernel lockdown is not exposed by this kernel"
fi

# 6. An older generation is a legitimate rollback for the owner and an
#    unauthenticated downgrade path for an attacker. It must exist; the
#    protection against abusing it is Secure Boot plus a firmware password,
#    not removing it.
if [ -d /nix/var/nix/profiles ] && [ -e /nix/var/nix/profiles/system ]; then
  gens=$(find /nix/var/nix/profiles -maxdepth 1 -name 'system-*-link' | wc -l)
  pass "$gens bootable generations available for rollback"
else
  fail "no system profile generations found — rollback would be impossible"
fi

report
