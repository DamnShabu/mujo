#!/usr/bin/env bash
# Red-team privilege boundary tests (docs/security-tests.md §3).
#
# Probes the running system as the normal user (uid 1000).
# Polarity: a crossed boundary is FAIL, never SKIP.
set -euo pipefail
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

echo "=== Running Red-Team Privilege Boundary Tests ==="

denied() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    fail "$label — the boundary was crossed"
  else
    pass "$label"
  fi
}

# ── 1. uid 1000 group membership ─────────────────────────────────────────
# video/render grant raw DRM/GPU device access; input grants raw keystrokes
# (threat-model.md A3); kvm/libvirtd/docker/podman/disk are root-equivalent.
FORBIDDEN_GROUPS="input kvm libvirtd docker podman disk video render"
ALLOWED_USER_GROUPS="wheel systemd-journal gamemode users"

user_groups="$(id -nG 1000)"
forbidden_hit=""
unexpected_hit=""
for g in $user_groups; do
  case " $FORBIDDEN_GROUPS " in
    *" $g "*) forbidden_hit="$forbidden_hit $g" ;;
  esac
  case " $ALLOWED_USER_GROUPS " in
    *" $g "*) ;;
    *) unexpected_hit="$unexpected_hit $g" ;;
  esac
done

if [ -n "$forbidden_hit" ]; then
  fail "uid 1000 in forbidden group(s):$forbidden_hit"
elif [ -n "$unexpected_hit" ]; then
  fail "uid 1000 in unexpected group(s):$unexpected_hit"
else
  pass "uid 1000 groups ($user_groups) within allowlist"
fi

# ── 2. guest (uid 1001) isolation ────────────────────────────────────────
if id 1001 >/dev/null 2>&1; then
  guest_groups="$(id -nG 1001)"
  guest_bad=""
  for g in $guest_groups; do
    case "$g" in
      guest|users) ;;
      *) guest_bad="$guest_bad $g" ;;
    esac
  done
  if [ -n "$guest_bad" ]; then
    fail "guest (uid 1001) has disallowed group(s):$guest_bad"
  else
    pass "guest (uid 1001) groups ($guest_groups) isolated"
  fi
else
  skip "guest (uid 1001) account not present"
fi

# ── 3. setuid/setgid inventory ───────────────────────────────────────────
ALLOWED_WRAPPERS="fusermount3 mount passwd pkexec qemu-bridge-helper su sudo sudoedit umount unix_chkpwd"
unexpected_wrappers=""
while IFS= read -r path; do
  [ -z "$path" ] && continue
  name="$(basename "$path")"
  case " $ALLOWED_WRAPPERS " in
    *" $name "*) ;;
    *) unexpected_wrappers="$unexpected_wrappers $name" ;;
  esac
done < <(find /run/wrappers/bin/ -maxdepth 1 -perm /6000 -type f 2>/dev/null)

if [ -n "$unexpected_wrappers" ]; then
  fail "unexpected setuid/setgid in /run/wrappers/bin:$unexpected_wrappers"
else
  pass "/run/wrappers/bin setuid/setgid inventory matches allowlist"
fi

removed_present=""
for bin in newgrp sg chsh; do
  if [ -e "/run/wrappers/bin/$bin" ]; then
    removed_present="$removed_present $bin"
  fi
done
if [ -n "$removed_present" ]; then
  fail "removed wrapper(s) still present:$removed_present"
else
  pass "newgrp, sg, chsh absent from /run/wrappers/bin"
fi

rogue_suid=""
for dir in /usr /bin /sbin /opt /home /persist; do
  [ -d "$dir" ] || continue
  found="$(find "$dir" -xdev -perm /6000 -type f 2>/dev/null || true)"
  if [ -n "$found" ]; then
    rogue_suid="$rogue_suid $found"
  fi
done
if [ -n "$rogue_suid" ]; then
  fail "setuid/setgid file(s) outside /run/wrappers:$rogue_suid"
else
  pass "no setuid/setgid files in /usr /bin /sbin /opt /home /persist"
fi

# ── 4. sudo requires password ────────────────────────────────────────────
denied "sudo without a password (sudo -k -n true)" sudo -k -n true

sudo_cfg_checked=0
sudo_cfg_found=0
for cfg in /etc/sudoers.d/* /etc/sudoers; do
  [ -r "$cfg" ] || continue
  sudo_cfg_checked=1
  if grep -q 'timestamp_timeout=5' "$cfg"; then
    pass "sudo timestamp_timeout=5 in $cfg"
    sudo_cfg_found=1
    break
  fi
done
if [ "$sudo_cfg_checked" -eq 0 ]; then
  skip "sudoers config not readable as uid $(id -u) (timestamp_timeout=5 unchecked)"
elif [ "$sudo_cfg_found" -eq 0 ]; then
  fail "timestamp_timeout=5 not found in readable sudoers config"
fi

# ── 5. polkit rules ──────────────────────────────────────────────────────
polkit_dir="/etc/polkit-1/rules.d"
if ls "$polkit_dir"/*.rules >/dev/null 2>&1; then
  if grep -q 'org.freedesktop.login1.set-self-linger' "$polkit_dir"/*.rules \
    && grep -q 'org.freedesktop.udisks2.loop-setup' "$polkit_dir"/*.rules \
    && grep -q 'org.freedesktop.Flatpak\.' "$polkit_dir"/*.rules \
    && grep -q 'org.freedesktop.bolt\.' "$polkit_dir"/*.rules \
    && grep -q 'polkit.Result.AUTH_ADMIN' "$polkit_dir"/*.rules; then
    pass "polkit AUTH_ADMIN rules for login1/udisks2/Flatpak/bolt present"
  else
    fail "polkit AUTH_ADMIN rules for login1/udisks2/Flatpak/bolt missing"
  fi
  # Live check: pkcheck exits 0 only when the action is allowed without a password.
  # AUTH_ADMIN_KEEP: a mount authorized in the last 5 min would pass, so drop it first.
  pkcheck --revoke-temp >/dev/null 2>&1 || true
  if [ "$(id -u)" -eq 0 ]; then
    skip "USB mount password check needs a non-root user"
  elif pkcheck --action-id org.freedesktop.udisks2.filesystem-mount --process $$ >/dev/null 2>&1; then
    fail "USB filesystem mount allowed without a password"
  else
    pass "USB filesystem mount needs a password"
  fi

  # Check for polkit.Result.YES outside root (or libvirtd, which is blocked in check 1).
  yes_bad=0
  for f in "$polkit_dir"/*.rules; do
    if grep -q 'polkit\.Result\.YES' "$f"; then
      if ! grep -B3 'polkit\.Result\.YES' "$f" | grep -qE 'subject\.user == "root"|subject\.isInGroup\("libvirtd"\)'; then
        yes_bad=1
      fi
    fi
  done
  if [ "$yes_bad" -eq 1 ]; then
    fail "polkit.Result.YES found for non-root subject in $polkit_dir"
  else
    pass "no unexpected polkit.Result.YES rules in $polkit_dir"
  fi
else
  fail "no polkit rules found in $polkit_dir"
fi

# ── 6. Mullvad management socket ─────────────────────────────────────────
mullvad_sock=""
for s in /run/mullvad-vpn /var/run/mullvad-vpn; do
  if [ -S "$s" ]; then
    mullvad_sock="$s"
    break
  fi
done
if [ -n "$mullvad_sock" ]; then
  sock_grp="$(stat -c '%G' "$mullvad_sock")"
  sock_mode="$(stat -c '%a' "$mullvad_sock")"
  world_bit="$(( 8#${sock_mode: -1} & 2 ))"
  if [ "$sock_grp" = "wheel" ] && [ "$world_bit" -eq 0 ]; then
    pass "Mullvad socket $mullvad_sock owned by group wheel, mode $sock_mode"
  else
    fail "Mullvad socket $mullvad_sock has group=$sock_grp mode=$sock_mode (expected wheel, not world-writable)"
  fi
else
  skip "Mullvad management socket not present"
fi

report
