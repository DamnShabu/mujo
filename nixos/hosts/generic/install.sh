#!/usr/bin/env bash
set -euo pipefail

DEMO=0
if [ "${1:-}" = "--demo" ]; then
  DEMO=1
  shift
fi
[ "$#" -eq 0 ] || {
  echo "Usage: mujo-install [--demo]" >&2
  exit 2
}

if [ "${TERM:-}" = "linux" ] && command -v setfont >/dev/null 2>&1; then
  setfont "${MUJO_CONSOLE_FONT:-ter-v16b}" 2>/dev/null || true
fi

MUJO_FLAKE="${MUJO_FLAKE:-}"
MUJO_BG="${MUJO_BG:-#0F1419}"
MUJO_MUTED="${MUJO_MUTED:-#3E4B59}"
MUJO_DIM="${MUJO_DIM:-#BFBDB6}"
MUJO_FG="${MUJO_FG:-#E6E1CF}"
MUJO_RED="${MUJO_RED:-#F07178}"
MUJO_YELLOW="${MUJO_YELLOW:-#FFB454}"
MUJO_GREEN="${MUJO_GREEN:-#B8CC52}"
MUJO_CYAN="${MUJO_CYAN:-#95E6CB}"
MUJO_ACCENT="${MUJO_ACCENT:-#59C2FF}"

# This repo's own builds (nixos/core/nix.nix); set both empty to skip.
MUJO_SUBSTITUTER="${MUJO_SUBSTITUTER-https://mujo-cache.cachix.org}"
MUJO_SUBSTITUTER_KEY="${MUJO_SUBSTITUTER_KEY-mujo-cache.cachix.org-1:pvCCwbg/5/Q9rk21HuDABa+X+jApd/4Rm47f74MJvhs=}"

# The live USB's nix has flakes off; only the outer `nix run` got them on its command line.
nix_cfg="extra-experimental-features = nix-command flakes
max-jobs = auto
cores = 0
http-connections = 128
max-substitution-jobs = 64
download-buffer-size = 268435456"
[ -n "$MUJO_SUBSTITUTER" ] && nix_cfg+=$'\n'"extra-substituters = $MUJO_SUBSTITUTER"
[ -n "$MUJO_SUBSTITUTER_KEY" ] && nix_cfg+=$'\n'"extra-trusted-public-keys = $MUJO_SUBSTITUTER_KEY"
[ -n "${NIX_CONFIG:-}" ] && nix_cfg="$NIX_CONFIG"$'\n'"$nix_cfg"
export NIX_CONFIG="$nix_cfg"

LOG_FILE="/tmp/mujo-install.log"
# demo runs unprivileged: a root-owned log from a real run must not stop it
[ "$DEMO" = 1 ] && LOG_FILE=$(mktemp /tmp/mujo-demo-log.XXXXXX)
: > "$LOG_FILE"

step="startup"
pwfile=""
workdir=""
ud=""
sbctl_conf=""
demo_mnt=""

if [ "$DEMO" = 1 ]; then
  demo_mnt=$(mktemp -d /tmp/mujo-demo-mnt.XXXXXX)
  # Safety assertion: demo writes only to a temp dir and never touches /mnt or block devices, even as root.
  [[ "$demo_mnt" == /tmp/mujo-demo-mnt.* ]] || exit 99
  MNT_ROOT="$demo_mnt"
else
  MNT_ROOT="/mnt"
fi

write_passwd() {
  local src_pw="$1" dst_file="$2"
  (
    umask 077
    mkpasswd -m yescrypt -R 11 -s < "$src_pw" > "$dst_file"
  )
}

gen_store_key() {
  local key_out="$1" pub_out="$2"
  (
    umask 077
    openssl genpkey -algorithm ed25519 -out "$key_out"
  )
  openssl pkey -in "$key_out" -pubout > "$pub_out"
}

demo_sim() {
  local cmd="$1"
  shift
  case "$cmd" in
    curl)
      return 0
      ;;
    nixos-generate-config)
      cat <<'EOF'
{ config, lib, pkgs, modulesPath, ... }: {
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ahci" "usb_storage" "sd_mod" ];
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
EOF
      ;;
    disko)
      echo "[demo] Checking partition layout for target device..."
      sleep 0.3
      echo "[demo] Creating GPT partition table (ESP 1G + LVM PV)"
      sleep 0.3
      echo "[demo] Formatting EFI system partition (vfat)"
      sleep 0.3
      echo "[demo] Creating VG btrfs_vg and LVs (system 40%VG, data)"
      sleep 0.3
      echo "[demo] Formatting LUKS2 container on /dev/btrfs_vg/data"
      sleep 0.4
      echo "[demo] Creating btrfs subvolumes (@persist, @nix, @log)"
      sleep 0.3
      echo "[demo] Mounting target filesystems under $MNT_ROOT"
      sleep 0.2
      ;;
    install)
      local d="${*: -1}"
      [[ "$d" == /tmp/* ]] || die "demo guard: refused install target '$d'"
      mkdir -p "$d"
      ;;
    write_passwd)
      local dst="$2"
      [[ "$dst" == /tmp/* ]] || die "demo guard: refused passwd target '$dst'"
      echo "[demo] Simulated yescrypt hash written to $dst" >> "$LOG_FILE"
      printf '%s\n' "user:\$y\$j9T\$demo\$simulatedhash" > "$dst"
      ;;
    chmod | chown)
      local target="${*: -1}"
      [[ "$target" == /tmp/* ]] || die "demo guard: refused $cmd target '$target'"
      ;;
    cryptsetup)
      echo "[demo] cryptsetup $1 simulated (no block device touched)" >> "$LOG_FILE"
      sleep 0.2
      ;;
    mount | umount)
      echo "[demo] $cmd $* simulated" >> "$LOG_FILE"
      sleep 0.1
      ;;
    sbctl)
      echo "[demo] sbctl create-keys simulated inside $ud/sbctl"
      sleep 0.2
      ;;
    gen_store_key)
      local key_out="$1" pub_out="$2"
      [[ "$key_out" == /tmp/* ]] && [[ "$pub_out" == /tmp/* ]] || die "demo guard: refused key target"
      printf '# demo ed25519 private key placeholder\n' > "$key_out"
      printf -- '-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEADemoKeyPlaceholder000000000000000=\n-----END PUBLIC KEY-----\n' > "$pub_out"
      ;;
    nixos-install)
      echo "[demo] setting up /etc..."
      sleep 0.4
      echo "[demo] updating systemd-boot / lanzaboote EFI entries..."
      sleep 0.5
      echo "[demo] signing the store closure (mujo-store.key)..."
      sleep 0.4
      echo "[demo] installation finished!"
      sleep 0.2
      ;;
    vgchange | systemctl)
      echo "[demo] $cmd $* simulated" >> "$LOG_FILE"
      ;;
    *)
      die "demo guard: refused unmocked command '$cmd $*'"
      ;;
  esac
}

# --demo: the same internal-json events `nix build` emits, so the real progress view
# runs on believable data without building anything.
demo_build_stream() {
  local names=(glibc-2.44 systemd-262 mesa-26.3.1 linux-6.18.64 linux-firmware-20261019 niri-26.04
    yami-shell-3.0.0 pipewire-1.6.11 brave-origin-1.99.57 python3-3.14.10 gtk4-4.20.1 qtbase-6.12.0
    llvm-21.1.8-lib noto-fonts-2026.11.01 fish-4.2.0 podman-6.1.4 steam-devices-udev-rules
    xwayland-24.1.15 ffmpeg-8.0 wireplumber-0.5.19 mullvad-2026.6 lanzaboote-1.1.0)
  local builds=(mujo-data-dirs unit-niri.service initrd-linux-6.18.64 etc system-path nixos-system-mujo)
  local np=${#names[@]} nb=${#builds[@]} id=10 i sz
  ev() { printf '@nix %s\n' "$1" >&2; }
  ev '{"action":"start","id":1,"level":0,"parent":0,"text":"","type":104,"fields":[]}'
  ev "{\"action\":\"result\",\"id\":1,\"type\":105,\"fields\":[0,$nb,0,0]}"
  ev '{"action":"start","id":2,"level":0,"parent":0,"text":"","type":103,"fields":[]}'
  ev "{\"action\":\"result\",\"id\":2,\"type\":106,\"fields\":[100,$((np * 180000000))]}"
  ev "{\"action\":\"result\",\"id\":2,\"type\":105,\"fields\":[0,$np,0,0]}"
  for i in "${!names[@]}"; do
    sz=$((RANDOM * 8000 + 20000000))
    ev "{\"action\":\"start\",\"id\":$id,\"level\":3,\"parent\":2,\"text\":\"\",\"type\":100,\"fields\":[\"/nix/store/0000000000000000000000000000000$((i % 10))-${names[i]}\",\"https://mujo-cache.cachix.org\",\"local\"]}"
    ev "{\"action\":\"result\",\"id\":$id,\"type\":105,\"fields\":[$((sz / 2)),$sz,0,0]}"
    sleep 0.12
    ev "{\"action\":\"result\",\"id\":$id,\"type\":105,\"fields\":[$sz,$sz,0,0]}"
    ev "{\"action\":\"stop\",\"id\":$id}"
    ev "{\"action\":\"result\",\"id\":2,\"type\":105,\"fields\":[$((i + 1)),$np,0,0]}"
    id=$((id + 1))
  done
  for i in "${!builds[@]}"; do
    ev "{\"action\":\"start\",\"id\":$id,\"level\":3,\"parent\":1,\"text\":\"\",\"type\":105,\"fields\":[\"/nix/store/0000000000000000000000000000000$i-${builds[i]}.drv\",\"\",1,1]}"
    sleep 0.45
    ev "{\"action\":\"stop\",\"id\":$id}"
    ev "{\"action\":\"result\",\"id\":1,\"type\":105,\"fields\":[$((i + 1)),$nb,0,0]}"
    id=$((id + 1))
  done
  ev '{"action":"stop","id":2}'
  ev '{"action":"stop","id":1}'
}

# Live view of `nix build --log-format internal-json` inside the card, like nh/nom but
# in the installer's own frame: counts from nix's progress events (Realise: expected
# builds/paths, CopyPath: bytes), a gradient bar, and what is building right now.
# The same line as run_logged's scanner: a muted track with a bright cyan run,
# here filled from the left to the build's progress.
draw_bar() {
  local permille="$1" n="$2" full track
  full=$((permille * n / 1000))
  printf -v track '%*s' "$n" ''
  track=${track// /─}
  local fill="${SCAN:0:1}"
  local filled
  printf -v filled '%*s' "$full" ''
  filled=${filled// /$fill}
  printf '%s%s%s%s%s%s' "$ANSI_CYAN" "$ANSI_BOLD" "$filled" "$ANSI_RST$ANSI_MUTED" "${track:full}" "$ANSI_RST"
}

human_gib() { awk -v b="$1" 'BEGIN { if (b >= 1073741824) printf "%.1f GiB", b / 1073741824; else printf "%.0f MiB", b / 1048576 }'; }

# Reads internal-json on stdin; draws below the saved cursor; nix's error lines go to the log.
build_view() {
  local -A atype aname abytes xbytes pd pe bd be
  local -a running=()
  local exp_builds=0 exp_paths=0 exp_bytes=0 done_builds=0 done_paths=0 bytes=0 last="" frame=0
  local t0 next_draw=0 now kind id a b c
  t0=$(date +%s)
  local bar_n=$((INNER_W - 6))
  printf '\033[?25l\033[s' >&2
  status_bar u

  render() {
    local el pct=0 permille=0 total=$((exp_builds + exp_paths)) ch
    if ((total > 0)); then
      permille=$(((done_builds + done_paths) * 1000 / total))
    elif ((exp_bytes > 0)); then
      permille=$((bytes * 1000 / exp_bytes))
    fi
    ((permille > 1000)) && permille=1000
    pct=$((permille / 10))
    el=$(fmt_elapsed "$t0")
    ch="${SPIN_FRAMES[frame % ${#SPIN_FRAMES[@]}]}"
    frame=$((frame + 1))
    printf '\033[?2026h\033[u' >&2 # one frame, shown whole (sync output)
    local head="$ch BUILDING SYSTEM" gap
    gap=$((INNER_W - ${#head} - ${#el}))
    card_row "$ANSI_ACCENT" "$head$(printf '%*s' "$gap" '')$el" \
      "${ANSI_ACCENT}${ANSI_BOLD}${head}${ANSI_RST}$(printf '%*s' "$gap" '')${ANSI_DIM}${el}${ANSI_RST}"
    local pct_s
    pct_s=$(printf '%4s%%' "$pct")
    card_row "$ANSI_ACCENT" "$(printf '%*s' $((INNER_W - 6)) '') $pct_s" "$(draw_bar "$permille" "$bar_n") ${ANSI_FG}${ANSI_BOLD}${pct_s}${ANSI_RST}"
    local stats="↓ $done_paths/$exp_paths paths"
    ((exp_bytes > 0)) && stats+=" · $(human_gib "$bytes")/$(human_gib "$exp_bytes")"
    stats+=" · ⚙ $done_builds/$exp_builds builds"
    card_row "$ANSI_ACCENT" "$stats" "${ANSI_DIM}${stats}${ANSI_RST}"
    card_rule "$ANSI_ACCENT"
    local shown=0 r
    for r in "${running[@]}"; do
      [ -z "$r" ] && continue
      ((shown >= 3)) && break
      card_row "$ANSI_ACCENT" "⏵ $r" "${ANSI_YELLOW}⏵${ANSI_RST} ${ANSI_FG}${r}${ANSI_RST}"
      shown=$((shown + 1))
    done
    if ((shown == 0)); then
      local l="${last:-preparing…}"
      card_row "$ANSI_ACCENT" "$CHK $l" "${ANSI_GREEN}${CHK}${ANSI_RST} ${ANSI_DIM}${l}${ANSI_RST}"
      shown=1
    fi
    for (( ; shown < 3; shown++)); do card_row "$ANSI_ACCENT" ""; done
    card_bottom "$ANSI_ACCENT"
    printf '\033[?2026l' >&2
  }

  # store path or .drv -> "name-version"
  pname() {
    local p="${1##*/}"
    p="${p#*-}"
    printf '%s' "${p%.drv}"
  }

  while IFS=' ' read -r kind id a b c; do
    case "$kind" in
      S)
        atype[$id]=$a
        if [ "$a" = 105 ]; then
          aname[$id]=$(pname "$b")
          running+=("${aname[$id]}")
        elif [ "$a" = 100 ]; then
          aname[$id]=$(pname "$b")
        fi
        ;;
      E)
        case "${atype[$id]:-}" in
          105)
            last="${aname[$id]}"
            local k
            for k in "${!running[@]}"; do [ "${running[k]}" = "${aname[$id]}" ] && unset 'running[k]' && break; done
            running=("${running[@]}")
            ;;
          100) last="${aname[$id]}" ;;
        esac
        ;;
      X)
        # SetExpected [type, n]: for type 100 (CopyPath) n is bytes, per parent activity.
        if [ "$a" = 100 ]; then
          exp_bytes=$((exp_bytes + b - ${xbytes[$id]:-0}))
          xbytes[$id]=$b
        fi
        ;;
      P)
        # Progress [done, expected, …]: CopyPaths (103) counts paths, Builds (104)
        # counts builds, CopyPath (100) counts one path's bytes. Summed per activity.
        case "${atype[$id]:-}" in
          100)
            bytes=$((bytes + a - ${abytes[$id]:-0}))
            abytes[$id]=$a
            ;;
          103)
            done_paths=$((done_paths + a - ${pd[$id]:-0})) exp_paths=$((exp_paths + b - ${pe[$id]:-0}))
            pd[$id]=$a pe[$id]=$b
            ;;
          104)
            done_builds=$((done_builds + a - ${bd[$id]:-0})) exp_builds=$((exp_builds + b - ${be[$id]:-0}))
            bd[$id]=$a be[$id]=$b
            ;;
        esac
        ;;
      M) printf '%s %s %s %s\n' "$id" "$a" "$b" "$c" >> "$LOG_FILE" ;;
    esac
    now=${EPOCHREALTIME//[.,]/}
    if ((now >= next_draw)); then
      render
      next_draw=$((now + 120000))
    fi
  done
  render
  printf '\033[?25h' >&2
}

# internal-json -> one short token line per event that build_view cares about.
build_events() {
  jq -R --unbuffered -r '
    ltrimstr("@nix ") | fromjson? |
    if .action == "start" then "S \(.id) \(.type) \(.fields[0]? // "-")"
    elif .action == "stop" then "E \(.id)"
    elif .action == "result" and .type == 106 then "X \(.id) \(.fields[0]) \(.fields[1])"
    elif .action == "result" and .type == 105 then "P \(.id) \(.fields[0]) \(.fields[1])"
    elif .action == "msg" and .level <= 1 then "M \(.msg | gsub("\u001b\\[[0-9;]*m"; "") | gsub("\n"; " "))"
    else empty end'
}

# Single guard wrapper for all destructive/privileged commands.
priv() {
  if [ "$DEMO" = 1 ]; then
    [[ "$MNT_ROOT" == /tmp/mujo-demo-mnt.* ]] || {
      echo "FATAL: unsafe demo MNT_ROOT: $MNT_ROOT" >&2
      exit 99
    }
    demo_sim "$@"
    return $?
  fi
  "$@"
}

CARD_W=66
INNER_W=62
LEFT_PAD=0
PAD_STR=""
TERM_ROWS=25
TERM_COLS=80

# Let terminal emulators (e.g. foot under tiling WMs) settle initial configure before reading stty size.
[ "${TERM:-}" != "linux" ] && [ -t 0 ] && sleep 0.15

hex_fg() {
  local h="${1#\#}"
  printf '\033[38;2;%d;%d;%dm' "0x${h:0:2}" "0x${h:2:2}" "0x${h:4:2}"
}

hex_bg() {
  local h="${1#\#}"
  printf '\033[48;2;%d;%d;%dm' "0x${h:0:2}" "0x${h:2:2}" "0x${h:4:2}"
}

ANSI_RST=$'\033[0m'
ANSI_BOLD=$'\033[1m'
ANSI_FAINT=$'\033[2m'
ANSI_MUTED=$(hex_fg "$MUJO_MUTED")
ANSI_DIM=$(hex_fg "$MUJO_DIM")
ANSI_ACCENT=$(hex_fg "$MUJO_ACCENT")
ANSI_FG=$(hex_fg "$MUJO_FG")
ANSI_RED=$(hex_fg "$MUJO_RED")
ANSI_YELLOW=$(hex_fg "$MUJO_YELLOW")
ANSI_GREEN=$(hex_fg "$MUJO_GREEN")
ANSI_CYAN=$(hex_fg "$MUJO_CYAN")
ANSI_BG_ACCENT=$(hex_bg "$MUJO_ACCENT")
ANSI_BG_BTN=$(hex_bg "#272D38")
ANSI_FG_BG=$(hex_fg "$MUJO_BG")

# The Linux VT has no braille glyphs; everything else gets the smoother spinner.
if [ "${TERM:-}" = linux ]; then
  SPIN_FRAMES=('-' "\\" '|' '/') CHK="OK" SCAN="========"
else
  SPIN_FRAMES=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏') CHK="✓" SCAN="━━━━━━━━"
fi
START_TS=$(date +%s)

fmt_elapsed() {
  local s=$(($(date +%s) - $1))
  printf '%02d:%02d' $((s / 60)) $((s % 60))
}

# Pixel logo: '#' lit, two bitmap rows per text row (half blocks), so pixels are square.
LOGO_BITMAP=(
  "........................####.."
  ".............................."
  "#....#..#....#.......#..####.."
  "##..##..#....#.......#.#....#."
  "#.##.#..#....#.......#.#....#."
  "#....#..#....#.......#.#....#."
  "#....#..#....#..#....#.#....#."
  "#....#...####....####...####.."
)
LOGO_H=6 # text rows: 5 logo (8 pixel rows + shadow) + tagline
LOGO_DRAWN=0

# Channel-wise blend of two #rrggbb colours, step $3 of $4.
mix_hex() {
  local a="${1#\#}" b="${2#\#}" i="$3" n="$4" out="" k x y
  for k in 0 2 4; do
    x=$((16#${a:k:2})) y=$((16#${b:k:2}))
    out+=$(printf '%02X' $((x + (y - x) * i / n)))
  done
  printf '#%s' "$out"
}

LOGO_LINES=()
# The finish screen's art: same height as the logo, so the layout maths holds.
CHECK_BITMAP=(
  "............##"
  "...........##."
  "..........##.."
  ".........##..."
  "##......##...."
  ".##....##....."
  "..##..##......"
  "...####......."
)
CHECK_LINES=()
CHECK_TAG="A L L   S E T"
ART=logo

# Built once: one fork per colour, none per pixel, so redraws stay instant.
build_logo() {
  local -n bm="$1" out="$2"
  local from="$3" to="$4"
  local rows=${#bm[@]} w=${#bm[0]} r c t
  local -a fg bg st
  for ((r = 0; r <= rows + 1; r++)); do
    local hx
    hx=$(mix_hex "$from" "$to" "$r" "$rows")
    fg[r]=$(hex_fg "$hx") bg[r]=$(hex_bg "$hx")
  done
  local sh_hex sh_fg sh_bg
  sh_hex=$(mix_hex "$MUJO_BG" "$MUJO_MUTED" 1 2)
  sh_fg=$(hex_fg "$sh_hex") sh_bg=$(hex_bg "$sh_hex")
  # Pixel state: 1 lit, 2 shadow (a lit pixel up-left of it), 0 empty.
  for ((r = 0; r <= rows + 1; r++)); do
    for ((c = 0; c <= w; c++)); do
      local v=0
      if ((r < rows && c < w)) && [ "${bm[r]:c:1}" = "#" ]; then
        v=1
      elif ((r >= 1 && c >= 1 && r - 1 < rows && c - 1 < w)) && [ "${bm[r - 1]:c-1:1}" = "#" ]; then
        v=2
      fi
      st[r * (w + 1) + c]=$v
    done
  done
  for ((t = 0; t * 2 < rows + 1; t++)); do
    local line="" top bot tf bf
    for ((c = 0; c <= w; c++)); do
      top=${st[2 * t * (w + 1) + c]} bot=${st[(2 * t + 1) * (w + 1) + c]:-0}
      tf=${fg[2 * t]} bf=${bg[2 * t + 1]}
      [ "$top" = 2 ] && tf=$sh_fg
      [ "$bot" = 2 ] && bf=$sh_bg
      if [ "$top" = 0 ] && [ "$bot" = 0 ]; then
        line+=" "
      elif [ "$bot" = 0 ]; then
        line+="${tf}▀${ANSI_RST}"
      elif [ "$top" = 0 ]; then
        if [ "$bot" = 2 ]; then line+="${sh_fg}▄${ANSI_RST}"; else line+="${fg[2 * t + 1]}▄${ANSI_RST}"; fi
      else
        line+="${tf}${bf}▀${ANSI_RST}"
      fi
    done
    out+=("$line")
  done
}

CHECK_DRAWN=0
render_logo() {
  local animate="$1" line c ch w tag
  if [ "$ART" = check ]; then
    [ "${#CHECK_LINES[@]}" -eq 0 ] && build_logo CHECK_BITMAP CHECK_LINES "$MUJO_GREEN" "$MUJO_CYAN"
    w=${#CHECK_BITMAP[0]} tag=$CHECK_TAG
    animate=$((CHECK_DRAWN == 0))
    CHECK_DRAWN=1
    set -- "${CHECK_LINES[@]}"
  else
    [ "${#LOGO_LINES[@]}" -eq 0 ] && build_logo LOGO_BITMAP LOGO_LINES "$MUJO_ACCENT" "$MUJO_CYAN"
    w=${#LOGO_BITMAP[0]} tag="" # no tagline: its row stays as spacing under the logo
    set -- "${LOGO_LINES[@]}"
  fi
  local pad=$(((TERM_COLS - w - 1) / 2))
  for line in "$@"; do
    printf '%*s%s\n' "$pad" '' "$line" >&2
    [ "$animate" = 1 ] && sleep 0.06
  done
  local tpad=$(((TERM_COLS - ${#tag}) / 2))
  printf '%*s%s' "$tpad" '' "$ANSI_DIM" >&2
  if [ "$animate" = 1 ]; then
    for ((c = 0; c < ${#tag}; c++)); do
      ch="${tag:c:1}"
      printf '%s' "$ch" >&2
      [ "$ch" != " " ] && sleep 0.012
    done
  else
    printf '%s' "$tag" >&2
  fi
  printf '%s\n' "$ANSI_RST" >&2
}

# Pinned to the last terminal row, drawn without moving the cursor.
# $1 = "u": a prompt owns the saved cursor (ESC[s), so go back with ESC[u
# instead of overwriting that slot with ESC 7 (one slot in most terminals).
status_bar() {
  local back="${1:-}" mode="UEFI"
  [ "${bios:-0}" = 1 ] && mode="LEGACY BIOS"
  [ "$DEMO" = 1 ] && mode+=" · DEMO"
  local left=" MUJŌ · NIXOS INSTALLER" right="$mode · LOG $LOG_FILE "
  local gap=$((TERM_COLS - ${#left} - ${#right}))
  ((gap < 1)) && return 0
  if [ "$back" = u ]; then
    printf '\033[%d;1H%s%s%s%*s%s%s\033[u' "$TERM_ROWS" "$ANSI_MUTED" "$left" "$ANSI_RST" "$gap" '' "${ANSI_MUTED}${right}" "$ANSI_RST" >&2
  else
    printf '\0337\033[%d;1H%s%s%s%*s%s%s\0338' "$TERM_ROWS" "$ANSI_MUTED" "$left" "$ANSI_RST" "$gap" '' "${ANSI_MUTED}${right}" "$ANSI_RST" >&2
  fi
}

term_size() {
  local rows="" cols=""
  if read -r rows cols < <(stty size </dev/tty 2>/dev/null); then
    TERM_ROWS=$rows
    TERM_COLS=$cols
  else
    TERM_ROWS=${LINES:-25}
    TERM_COLS=${COLUMNS:-80}
  fi
  if [ "$TERM_COLS" -lt 66 ]; then
    CARD_W=$TERM_COLS
    INNER_W=$((CARD_W > 4 ? CARD_W - 4 : 1))
    LEFT_PAD=0
  else
    CARD_W=66
    INNER_W=62
    LEFT_PAD=$(((TERM_COLS - CARD_W) / 2))
  fi
  PAD_STR=$(printf '%*s' "$LEFT_PAD" '')
}

draw_top_margin() {
  local est_rows="${1:-14}" logo=0
  # The logo only where it fits with room to spare (never squeezes the card).
  [ "$TERM_COLS" -ge 40 ] && [ "$TERM_ROWS" -ge $((est_rows + LOGO_H + 4)) ] && logo=1
  local block=$((est_rows + (logo ? LOGO_H + 1 : 0)))
  local top_pad=$((TERM_ROWS > block ? (TERM_ROWS - block) / 2 : 1))
  [ "$top_pad" -lt 1 ] && top_pad=1
  local i
  for ((i = 0; i < top_pad; i++)); do printf '\n' >&2; done
  if [ "$logo" = 1 ]; then
    render_logo $((LOGO_DRAWN == 0))
    LOGO_DRAWN=1
    printf '\n' >&2
  fi
  status_bar
}

card_top_lines() {
  local num="$1" title="$2" border_ansi="$3"
  local left_plain="MUJŌ · INSTALLER" left_styled right_plain right_styled
  left_styled="${ANSI_ACCENT}${ANSI_BOLD}${left_plain}${ANSI_RST}"
  local left_len=16
  if [ "$DEMO" = 1 ]; then
    left_plain+=" · DEMO"
    left_styled+="${ANSI_MUTED} · ${ANSI_YELLOW}${ANSI_BOLD}DEMO${ANSI_RST}"
    left_len=$((left_len + 7))
  fi
  right_plain=$(printf '%02d/12 %s' "$num" "${title^^}")
  right_styled="${ANSI_FG}${ANSI_BOLD}${right_plain}${ANSI_RST}"
  local gap=$((INNER_W - left_len - ${#right_plain}))
  [ "$gap" -lt 1 ] && gap=1
  local hdr_pad
  hdr_pad=$(printf '%*s' "$gap" '')

  # Done steps accent, the current one cyan, the rest muted.
  local done_seg="" todo_seg="" i
  for ((i = 1; i <= 11; i++)); do
    if [ "$i" -lt "$num" ]; then
      done_seg+="■ "
    elif [ "$i" -eq "$num" ]; then
      done_seg+="${ANSI_CYAN}${ANSI_BOLD}■${ANSI_RST}${ANSI_ACCENT} "
    else
      todo_seg+="■ "
    fi
  done
  todo_seg="${todo_seg% }"
  [ -z "$todo_seg" ] && done_seg="${done_seg% }"
  local bar_vis_len=21
  local bar_pad
  bar_pad=$(printf '%*s' "$((INNER_W > bar_vis_len ? INNER_W - bar_vis_len : 0))" '')

  local rule_box=""
  printf -v rule_box '%*s' "$((CARD_W - 2))" ''
  rule_box=${rule_box// /─}

  printf '%s%s┌%s┐%s\n' "$PAD_STR" "$border_ansi" "$rule_box" "$ANSI_RST" >&2
  printf '%s%s│%s %s%s%s %s│%s\n' "$PAD_STR" "$border_ansi" "$ANSI_RST" "$left_styled" "$hdr_pad" "$right_styled" "$border_ansi" "$ANSI_RST" >&2
  printf '%s%s│%s %s%s%s%s%s%s %s│%s\n' "$PAD_STR" "$border_ansi" "$ANSI_RST" "$ANSI_ACCENT" "$done_seg" "$ANSI_MUTED" "$todo_seg" "$ANSI_RST" "$bar_pad" "$border_ansi" "$ANSI_RST" >&2
  printf '%s%s├%s┤%s\n' "$PAD_STR" "$border_ansi" "$rule_box" "$ANSI_RST" >&2
}

card_bottom() {
  local border_ansi="$1"
  local rule_box=""
  printf -v rule_box '%*s' "$((CARD_W - 2))" ''
  rule_box=${rule_box// /─}
  printf '%s%s└%s┘%s\n' "$PAD_STR" "$border_ansi" "$rule_box" "$ANSI_RST" >&2
}

card_row() {
  local border_ansi="$1" plain="$2" styled="${3:-$2}"
  local vis_len
  vis_len=$(printf '%s' "$plain" | wc -L)
  local pad_len=$((INNER_W > vis_len ? INNER_W - vis_len : 0))
  printf '%s%s│%s %s%*s %s│%s\n' "$PAD_STR" "$border_ansi" "$ANSI_RST" "$styled" "$pad_len" '' "$border_ansi" "$ANSI_RST" >&2
}

card_rule() {
  local border_ansi="$1"
  local rule_inner=""
  printf -v rule_inner '%*s' "$INNER_W" ''
  rule_inner=${rule_inner// /─}
  card_row "$border_ansi" "$rule_inner" "${ANSI_MUTED}${rule_inner}${ANSI_RST}"
}

card_footer() {
  local border_ansi="$1" hint="$2"
  card_rule "$border_ansi"
  card_row "$border_ansi" "$hint" "${ANSI_DIM}${ANSI_FAINT}${hint}${ANSI_RST}"
  card_bottom "$border_ansi"
}

card_body_lines() {
  local border_ansi="$1"
  shift
  local line
  for line in "$@"; do
    if [[ "$line" == *$'\x1f'* ]]; then
      card_row "$border_ansi" "${line%%$'\x1f'*}" "${line#*$'\x1f'}"
    elif [ "${#line}" -gt "$INNER_W" ]; then
      local wrapped
      while IFS= read -r wrapped; do
        card_row "$border_ansi" "$wrapped"
      done < <(printf '%s\n' "$line" | fold -s -w "$INNER_W")
    else
      card_row "$border_ansi" "$line"
    fi
  done
}

begin_step() {
  local num="$1" title="$2" subtitle="${3:-}"
  term_size
  step="STEP ${num}/12 · ${title^^}"
  printf '\033[2J\033[H' >&2
  draw_top_margin 13
  card_top_lines "$num" "$title" "$ANSI_ACCENT"
  if [ -n "$subtitle" ]; then
    card_row "$ANSI_ACCENT" "$subtitle" "${ANSI_FG}${subtitle}${ANSI_RST}"
    card_bottom "$ANSI_ACCENT"
  fi
}

# The open card is state, not just output: every prompt redraws the whole
# screen from it on each keypress, so a prompt asked again (a failed password
# confirm) replaces the old one instead of stacking under it.
CARD_NUM=0 CARD_TITLE="" CARD_COLOR="" CARD_EST=14
CARD_BODY=()
open_card() {
  CARD_NUM="$1" CARD_TITLE="$2" CARD_COLOR="$3" CARD_EST="$4"
  shift 4
  CARD_BODY=("$@")
  step="STEP ${CARD_NUM}/12 · ${CARD_TITLE^^}"
  redraw_card
}

redraw_card() {
  term_size
  CARD_BORDER_ANSI=$(hex_fg "$CARD_COLOR")
  printf '\033[2J\033[H' >&2
  draw_top_margin "$CARD_EST"
  card_top_lines "$CARD_NUM" "$CARD_TITLE" "$CARD_BORDER_ANSI"
  [ "${#CARD_BODY[@]}" -gt 0 ] && card_body_lines "$CARD_BORDER_ANSI" "${CARD_BODY[@]}"
  return 0
}

read_key() {
  local ch="" seq=""
  IFS= read -rsn1 ch || return 1
  if [ "$ch" = $'\033' ]; then
    IFS= read -rsn2 -t 0.05 seq || true
    printf '%s%s' "$ch" "$seq"
  else
    printf '%s' "$ch"
  fi
}

ui_confirm() {
  local border_ansi="$1" prompt="$2"
  local sel="${3:-0}" key="" # 3rd arg 1: No preselected
  printf '\033[?25l' >&2
  while true; do
    printf '\033[?2026h' >&2 # one frame, shown whole (sync output)
    redraw_card
    card_row "$border_ansi" ""
    card_row "$border_ansi" "$prompt" "${ANSI_FG}${ANSI_BOLD}${prompt}${ANSI_RST}"
    local b_yes b_no
    if [ "$sel" -eq 0 ]; then
      b_yes="${ANSI_BG_ACCENT}${ANSI_FG_BG}${ANSI_BOLD}  Yes  ${ANSI_RST}"
      b_no="${ANSI_BG_BTN}${ANSI_FG}  No  ${ANSI_RST}"
    else
      b_yes="${ANSI_BG_BTN}${ANSI_FG}  Yes  ${ANSI_RST}"
      b_no="${ANSI_BG_ACCENT}${ANSI_FG_BG}${ANSI_BOLD}  No  ${ANSI_RST}"
    fi
    card_row "$border_ansi" "  Yes      No  " "${b_yes}  ${b_no}"
    card_footer "$border_ansi" "←/→ toggle · enter submit · y Yes · n No"
    printf '\033[?2026l' >&2

    key=$(read_key) || { printf '\033[?25h' >&2; return 1; }
    case "$key" in
      y|Y) printf '\033[?25h' >&2; return 0 ;;
      n|N) printf '\033[?25h' >&2; return 1 ;;
      $'\033[C'|$'\033[D'|h|l|$'\t') sel=$((1 - sel)) ;;
      ""|$'\r'|$'\n') printf '\033[?25h' >&2; return "$sel" ;;
    esac
  done
}

ui_choose() {
  local border_ansi="$1" header="$2"
  shift 2
  local items=("$@") sel=0 count=$# key="" i
  printf '\033[?25l' >&2
  while true; do
    printf '\033[?2026h' >&2 # one frame, shown whole (sync output)
    redraw_card
    card_row "$border_ansi" ""
    card_row "$border_ansi" "$header" "${ANSI_FG}${ANSI_BOLD}${header}${ANSI_RST}"
    for ((i = 0; i < count; i++)); do
      local item="${items[$i]:0:$((INNER_W - 2))}"
      if [ "$i" -eq "$sel" ]; then
        card_row "$border_ansi" "■ $item" "${ANSI_ACCENT}■ ${ANSI_CYAN}${item}${ANSI_RST}"
      else
        card_row "$border_ansi" "  $item" "${ANSI_FG}  ${item}${ANSI_RST}"
      fi
    done
    card_footer "$border_ansi" "↑/↓ navigate · enter submit"
    printf '\033[?2026l' >&2

    key=$(read_key) || { printf '\033[?25h' >&2; return 1; }
    case "$key" in
      $'\033[A'|k) sel=$(((sel - 1 + count) % count)) ;;
      $'\033[B'|j) sel=$(((sel + 1) % count)) ;;
      ""|$'\r'|$'\n')
        printf '\033[?25h' >&2
        UI_RESULT="${items[$sel]}"
        return 0
        ;;
    esac
  done
}

ui_input() {
  local border_ansi="$1" header="$2" prompt="$3" mode="$4" init="$5" err="${6:-}"
  local val="" placeholder=""
  [ "$mode" = "text" ] && val="$init"
  [ "$mode" = "placeholder" ] && placeholder="$init"

  printf '\033[?25l' >&2
  while true; do
    printf '\033[?2026h' >&2 # one frame, shown whole (sync output)
    redraw_card
    card_row "$border_ansi" ""
    [ -n "$err" ] && card_body_lines "$border_ansi" "${err}"$'\x1f'"${ANSI_RED}${err}${ANSI_RST}"
    [ -n "$header" ] && card_body_lines "$border_ansi" "$header"

    local shown="" plain_line="" styled_line=""
    local max_val=$((INNER_W - ${#prompt} - 1))
    [ "$max_val" -lt 4 ] && max_val=4
    if [ "$mode" = "password" ]; then
      printf -v shown '%*s' "${#val}" ''
      shown=${shown// /•}
    else
      shown="$val"
    fi
    if [ "${#shown}" -gt "$max_val" ]; then
      shown="${shown:$((${#shown} - max_val))}"
    fi
    if [ -z "$val" ] && [ -n "$placeholder" ]; then
      local ph="${placeholder:0:$((max_val > 1 ? max_val - 1 : 1))}"
      plain_line="${prompt}█${ph}"
      styled_line="${ANSI_ACCENT}${prompt}${ANSI_RST}${ANSI_ACCENT}█${ANSI_RST}${ANSI_DIM}${ANSI_FAINT}${ph}${ANSI_RST}"
    else
      plain_line="${prompt}${shown}█"
      styled_line="${ANSI_ACCENT}${prompt}${ANSI_RST}${ANSI_FG}${shown}${ANSI_ACCENT}█${ANSI_RST}"
    fi
    card_row "$border_ansi" "$plain_line" "$styled_line"
    card_footer "$border_ansi" "enter submit · backspace delete"
    printf '\033[?2026l' >&2

    local ch=""
    IFS= read -rsn1 ch || { printf '\033[?25h' >&2; return 1; }
    case "$ch" in
      ""|$'\r'|$'\n')
        printf '\033[?25h' >&2
        UI_RESULT="$val"
        return 0
        ;;
      $'\x7f'|$'\b') val="${val%?}" ;;
      $'\x15') val="" ;;
      $'\033')
        IFS= read -rsn2 -t 0.05 _ || true
        ;;
      *)
        [[ "$ch" == [[:print:]] ]] && val+="$ch"
        ;;
    esac
  done
}

show_log_tail() {
  if [ -s "$LOG_FILE" ]; then
    echo "" >&2
    printf '%s  %sFULL LOG: %s (LAST 30 LINES)%s\n' "$PAD_STR" "$ANSI_YELLOW" "$LOG_FILE" "$ANSI_RST" >&2
    tail -n 30 "$LOG_FILE" | sed "s/^/${PAD_STR}  /" >&2
  fi
}

die() {
  printf '\n%s  %s%sERROR (%s): %s%s\n' "$PAD_STR" "$ANSI_RED" "$ANSI_BOLD" "$step" "$1" "$ANSI_RST" >&2
  show_log_tail
  exit 1
}

run_logged() {
  local title="$1"
  shift
  printf '\n=== %s ===\n' "$title" >> "$LOG_FILE"

  "$@" >> "$LOG_FILE" 2>&1 &
  local cmd_pid=$!
  local i=0 t0
  t0=$(date +%s)

  printf '\033[?25l\033[s' >&2
  while kill -0 "$cmd_pid" 2>/dev/null; do
    local ch="${SPIN_FRAMES[i % ${#SPIN_FRAMES[@]}]}"
    i=$((i + 1))
    local el
    el=$(fmt_elapsed "$t0")
    local status_plain="$ch ${title^^}"
    local gap=$((INNER_W - ${#status_plain} - ${#el}))
    ((gap < 1)) && gap=1
    local status_styled
    status_styled="${ANSI_ACCENT}${ANSI_BOLD}${status_plain}${ANSI_RST}$(printf '%*s' "$gap" '')${ANSI_DIM}${el}${ANSI_RST}"
    status_plain+="$(printf '%*s' "$gap" '')$el"
    printf '\033[?2026h\033[u' >&2 # one frame, shown whole (sync output)
    card_row "$ANSI_ACCENT" "$status_plain" "$status_styled"
    # A segment bouncing across the card: something is alive even when the log is quiet.
    local span=$((INNER_W - 8)) pos
    pos=$((i % (2 * span)))
    ((pos > span)) && pos=$((2 * span - pos))
    local bar_plain bar_styled
    bar_plain=$(printf '%*s' "$INNER_W" '')
    bar_plain=${bar_plain// /─}
    bar_styled="${ANSI_MUTED}${bar_plain:0:pos}${ANSI_CYAN}${ANSI_BOLD}${SCAN}${ANSI_RST}${ANSI_MUTED}${bar_plain:pos+8}${ANSI_RST}"
    card_row "$ANSI_ACCENT" "$bar_plain" "$bar_styled"
    local tail_out
    tail_out=$(tail -n 8 "$LOG_FILE" 2>/dev/null | tr -d '\r' | cut -c1-"$INNER_W" || true)
    if [ -n "$tail_out" ]; then
      card_rule "$ANSI_ACCENT"
      local tline
      while IFS= read -r tline; do
        card_row "$ANSI_ACCENT" "$tline" "${ANSI_DIM}${tline}${ANSI_RST}"
      done <<< "$tail_out"
    fi
    card_bottom "$ANSI_ACCENT"
    printf '\033[?2026l' >&2
    sleep 0.1
  done

  local rc=0
  wait "$cmd_pid" || rc=$?
  printf '\033[u\033[J\033[?25h' >&2
  status_bar u
  if [ "$rc" -eq 0 ]; then
    local ok_plain
    ok_plain="$CHK ${title^^} · $(fmt_elapsed "$t0")"
    card_row "$ANSI_ACCENT" "$ok_plain" "${ANSI_GREEN}${ANSI_BOLD}${ok_plain}${ANSI_RST}"
    card_bottom "$ANSI_ACCENT"
  fi
  return "$rc"
}

# Started from installer/flake.nix, not this flake: this repo, the few
# tools the live USB lacks and the flake inputs step 10 evaluates (two nixpkgs
# among them) come in the background while the questions are answered. Steps 4
# and 6 wait for them only if they are still running.
MUJO_REF="${MUJO_REF:-github:DamnShabu/mujo}"
BG_DIR=$(mktemp -d /tmp/mujo-bg.XXXXXX)
BG_PID=""
bg_start() {
  (
    set +e
    src=$MUJO_FLAKE
    if [ -z "$src" ]; then
      src=$(nix flake prefetch --json "$MUJO_REF" 2>>"$LOG_FILE" | sed -n 's/.*"storePath":"\([^"]*\)".*/\1/p')
    fi
    printf '%s\n' "$src" > "$BG_DIR/src.new" && mv "$BG_DIR/src.new" "$BG_DIR/src"
    if [ -n "$src" ] && ! command -v disko >/dev/null; then
      nix build --no-link --print-out-paths "path:$src#install-tools" > "$BG_DIR/tools.new" 2>>"$LOG_FILE" &&
        mv "$BG_DIR/tools.new" "$BG_DIR/tools"
    fi
    : > "$BG_DIR/tools-done"
    [ -n "$src" ] && [ "$DEMO" = 0 ] && nix flake archive "path:$src" >>"$LOG_FILE" 2>&1
  ) &
  BG_PID=$!
}

# Waits for $BG_DIR/$1, a spinner row in the open card meanwhile.
bg_wait() {
  local f="$1" what="$2" i=0 ch
  [ -e "$BG_DIR/$f" ] && return 0
  printf '\033[?25l\033[s' >&2
  while [ ! -e "$BG_DIR/$f" ] && kill -0 "$BG_PID" 2>/dev/null; do
    ch="${SPIN_FRAMES[i % ${#SPIN_FRAMES[@]}]}"
    printf '\033[?2026h\033[u' >&2
    card_row "$ANSI_ACCENT" "$ch $what" "${ANSI_ACCENT}${ANSI_BOLD}${ch} ${what}${ANSI_RST}"
    card_bottom "$ANSI_ACCENT"
    printf '\033[?2026l' >&2
    i=$((i + 1))
    sleep 0.1
  done
  printf '\033[u\033[J\033[?25h' >&2
  status_bar u
  [ -e "$BG_DIR/$f" ]
}

cleanup() {
  trap - ERR
  set +e
  [ -t 2 ] && printf '\033[r\033[?25h' >&2
  if [ -n "$BG_PID" ]; then
    pkill -P "$BG_PID" 2>/dev/null
    kill "$BG_PID" 2>/dev/null
  fi
  rm -rf "$BG_DIR"
  [ -n "$sbctl_conf" ] && rm -f "$sbctl_conf"
  if [ -n "$ud" ]; then
    if [ "$DEMO" = 0 ]; then
      mountpoint -q "$MNT_ROOT/var/lib/sbctl" 2>/dev/null && umount "$MNT_ROOT/var/lib/sbctl" 2>/dev/null
      mountpoint -q "$ud" 2>/dev/null && umount "$ud" 2>/dev/null
      rmdir "$ud" 2>/dev/null
      [ -e /dev/mapper/data ] && cryptsetup close data 2>/dev/null
    else
      rm -rf "$ud" 2>/dev/null
    fi
  fi
  [ -n "$pwfile" ] && rm -f "$pwfile"
  [ -n "$workdir" ] && rm -rf "$workdir"
  [ -n "$demo_mnt" ] && rm -rf "$demo_mnt"
  return 0
}

on_err() {
  local rc=$?
  printf '\n%s  %s%sFAILED DURING [%s] (EXIT %s)%s\n' "$PAD_STR" "$ANSI_RED" "$ANSI_BOLD" "$step" "$rc" "$ANSI_RST" >&2
  show_log_tail
  exit "$rc"
}

trap cleanup EXIT
trap on_err ERR
bg_start

# 1. Preflight checks
begin_step 1 "Preflight checks" "Verifying environment and network..."
[ "$DEMO" = 1 ] || [ "$(id -u)" -eq 0 ] || die "Run as root (with sudo)."
[ "$(uname -m)" = "x86_64" ] || die "x86_64 architecture is required."
[ -z "$MUJO_FLAKE" ] || [ -d "$MUJO_FLAKE" ] || die "Flake source path is missing."
priv curl -fsSIL --max-time 5 https://cache.nixos.org >/dev/null ||
  die "Network unreachable (cannot reach cache.nixos.org). Connect to the internet first."

bios=0
if [ ! -d /sys/firmware/efi ]; then
  bios=1
  bios_hdr="LEGACY BIOS MODE DETECTED (/sys/firmware/efi not found)"
  open_card 1 "Preflight checks" "$MUJO_YELLOW" 16 \
    "${bios_hdr}"$'\x1f'"${ANSI_YELLOW}${ANSI_BOLD}${bios_hdr}${ANSI_RST}" \
    "GRUB boot works, but Secure Boot and store-verify are disabled." \
    "UEFI is recommended — switch your firmware to UEFI if available."
  if ! ui_confirm "$CARD_BORDER_ANSI" "Continue in legacy BIOS mode anyway?"; then
    exit 0
  fi
fi

# 2. Welcome
welcome_warn="Warning: the target disk you choose will be completely wiped."
open_card 2 "Welcome" "$MUJO_ACCENT" 14 \
  "Installs mujō: tmpfs /, btrfs /persist, LUKS2, lanzaboote." \
  "${welcome_warn}"$'\x1f'"${ANSI_YELLOW}${welcome_warn}${ANSI_RST}"
if ! ui_confirm "$CARD_BORDER_ANSI" "Continue to disk selection?"; then
  exit 0
fi

# 3. Disk selection
disk_note="Live boot medium and disks under 64G are hidden."
open_card 3 "Disk" "$MUJO_ACCENT" 14 \
  "${disk_note}"$'\x1f'"${ANSI_DIM}${disk_note}${ANSI_RST}"

choices=()
if [ "$DEMO" = 1 ]; then
  choices=(
    "/dev/nvme0n1  1.8T  WD_BLACK SN850X 2000GB"
    "/dev/sda      931.5G  Samsung SSD 870 EVO 1TB"
  )
else
  live_disks=" "
  for mp in / /iso /nix/.ro-store /nix/store /run/initramfs/live; do
    src_dev=$(findmnt -n -o SOURCE "$mp" 2>/dev/null || true)
    src_dev="${src_dev%%\[*}"
    [ -b "$src_dev" ] || continue
    if [[ "$src_dev" == /dev/loop* ]]; then
      bf=$(losetup -n -O BACK-FILE "$src_dev" 2>/dev/null || true)
      [ -n "$bf" ] && src_dev=$(findmnt -n -o SOURCE -T "$bf" 2>/dev/null || true)
      src_dev="${src_dev%%\[*}"
    fi
    [ -b "$src_dev" ] || continue
    while read -r anc; do
      [ -b "/dev/$anc" ] && live_disks="${live_disks}/dev/${anc} "
    done < <(lsblk -s -n -o KNAME "$src_dev" 2>/dev/null || true)
  done

  while read -r dev bytes type; do
    [ "$type" = "disk" ] || continue
    case "$dev" in /dev/zram* | /dev/loop* | /dev/sr* | /dev/fd*) continue ;; esac
    case "$live_disks" in *" $dev "*) continue ;; esac
    [ "$bytes" -ge 64000000000 ] || continue
    # awk, not xargs: xargs parses quotes, and some drive models contain one.
    size_h=$(lsblk -dnpo SIZE "$dev" | awk '{$1=$1; print}')
    model=$(lsblk -dnpo MODEL "$dev" 2>/dev/null | awk '{$1=$1; print}' || true)
    choices+=("$dev  $size_h  ${model:-unknown}")
  done < <(lsblk -bdnpo NAME,SIZE,TYPE)
fi

[ "${#choices[@]}" -gt 0 ] || die "No eligible disks >= 64G found (excluding live boot medium)."
ui_choose "$CARD_BORDER_ANSI" "Target disk:" "${choices[@]}"
picked="$UI_RESULT"
disk_dev=$(awk '{print $1}' <<<"$picked")

if [ "$DEMO" = 1 ]; then
  target_dev="/dev/disk/by-id/demo-$(basename "$disk_dev")"
else
  by_id=""
  for link in /dev/disk/by-id/*; do
    [ -e "$link" ] || continue
    case "$link" in *-part[0-9]*) continue ;; esac
    if [ "$(readlink -f "$link")" = "$disk_dev" ]; then
      case "$link" in
        */wwn-* | */nvme-eui.*) [ -n "$by_id" ] || by_id="$link" ;;
        *) by_id="$link"; break ;;
      esac
    fi
  done
  target_dev="${by_id:-$disk_dev}"
fi

# 4. Username & Password
acct_note="Login name (home is always /home/user) & encryption password."
acct_pw_note="Password unlocks login and data (unrecoverable if lost)."
open_card 4 "Account" "$MUJO_ACCENT" 15 \
  "$acct_note" \
  "${acct_pw_note}"$'\x1f'"${ANSI_DIM}${acct_pw_note}${ANSI_RST}"
bg_wait src "Downloading mujo..." || true
[ -n "$MUJO_FLAKE" ] || MUJO_FLAKE=$(cat "$BG_DIR/src" 2>/dev/null || true)
[ -n "$MUJO_FLAKE" ] && [ -d "$MUJO_FLAKE" ] || die "Could not download mujo from $MUJO_REF (see $LOG_FILE)."
default_user=$(tr -d '[:space:]' < "$MUJO_FLAKE/nixos/core/username")
err_msg=""
while true; do
  ui_input "$CARD_BORDER_ANSI" "" "Username: " "text" "$default_user" "$err_msg"
  username="$UI_RESULT"
  if [[ "$username" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] && [ "$username" != "root" ] && [ "$username" != "guest" ]; then
    break
  fi
  err_msg="Invalid username (a-z/0-9/_/-, max 32; not root/guest)."
done

open_card 4 "Account" "$MUJO_ACCENT" 15 \
  "$acct_note" \
  "${acct_pw_note}"$'\x1f'"${ANSI_DIM}${acct_pw_note}${ANSI_RST}" \
  "Username: $username"$'\x1f'"${ANSI_DIM}Username: ${ANSI_FG}${username}${ANSI_RST}"
err_msg=""
while true; do
  ui_input "$CARD_BORDER_ANSI" "" "Password (min 8 chars): " "password" "" "$err_msg"
  pw="$UI_RESULT"
  if [ "${#pw}" -lt 8 ]; then
    err_msg="Password must be at least 8 characters."
    continue
  fi
  open_card 4 "Account" "$MUJO_ACCENT" 15 \
    "$acct_note" \
    "${acct_pw_note}"$'\x1f'"${ANSI_DIM}${acct_pw_note}${ANSI_RST}" \
    "Username: $username"$'\x1f'"${ANSI_DIM}Username: ${ANSI_FG}${username}${ANSI_RST}" \
    "Password: ••••••••"$'\x1f'"${ANSI_DIM}Password: ••••••••${ANSI_RST}"
  ui_input "$CARD_BORDER_ANSI" "" "Confirm password: " "password" "" ""
  pw2="$UI_RESULT"
  if [ "$pw" != "$pw2" ]; then
    open_card 4 "Account" "$MUJO_ACCENT" 15 \
      "$acct_note" \
      "${acct_pw_note}"$'\x1f'"${ANSI_DIM}${acct_pw_note}${ANSI_RST}" \
      "Username: $username"$'\x1f'"${ANSI_DIM}Username: ${ANSI_FG}${username}${ANSI_RST}"
    err_msg="Passwords do not match. Try again."
    continue
  fi
  break
done

umask_old=$(umask)
umask 077
pwfile=$(mktemp /tmp/mujo-pw.XXXXXX)
printf '%s' "$pw" > "$pwfile"
umask "$umask_old"
unset pw pw2

# 5. Features (defaults match the generic host: Wi-Fi + Mullvad on, Bluetooth off)
feat_note="Hardware and services for the installed system."
open_card 5 "Features" "$MUJO_ACCENT" 15 "$feat_note"
wifi=0 ssid="" wifi_pass="" bt=0 mullvad=0
# NVIDIA (PCI vendor 10de, display class 03xx): NVIDIA's driver by generation,
# from the device id: Turing (0x1e00) and newer the open module (595), Maxwell
# to Volta the closed 580 (nixos/desktop/nvidia.nix), older stays on nouveau.
nvidia=0 nv_open="" nv_note=""
for d in "${MUJO_PCI_ROOT:-/sys/bus/pci/devices}"/*; do
  [ "$(cat "$d/vendor" 2>/dev/null)" = 0x10de ] || continue
  case "$(cat "$d/class" 2>/dev/null)" in 0x03*) ;; *) continue ;; esac
  nv_dev=$(cat "$d/device") nv_slot=${d##*/}
  if ((nv_dev >= 0x1e00)); then
    nv_open=true nv_note="Turing or newer, open module"
  elif ((nv_dev >= 0x1340)); then
    nv_open=false nv_note="Maxwell to Volta, driver 580"
  else
    nv_note="too old for NVIDIA's driver"
  fi
  break
done
if [ -n "$nv_open" ] && ui_confirm "$CARD_BORDER_ANSI" "NVIDIA GPU ($nv_note): use NVIDIA's driver?"; then
  nvidia=1
fi
# A laptop (a battery) with a built-in Intel/AMD GPU too: PRIME offload
# (nixos/desktop/nvidia.nix) from their bus ids, "0000:01:00.0" -> "PCI:1:0:0".
# shortcut: PCI domain 0 assumed; a dGPU behind another domain needs PCI:bus@domain:dev:fn by hand.
nv_prime=""
pci_id() {
  local _dom bus dev fn
  IFS=':.' read -r _dom bus dev fn <<<"$1"
  echo "PCI:$((16#$bus)):$((16#$dev)):$((16#$fn))"
}
if [ "$nvidia" = 1 ] && compgen -G "${MUJO_POWER_ROOT:-/sys/class/power_supply}/BAT*" >/dev/null; then
  for d in "${MUJO_PCI_ROOT:-/sys/bus/pci/devices}"/*; do
    case "$(cat "$d/class" 2>/dev/null)" in 0x03*) ;; *) continue ;; esac
    case "$(cat "$d/vendor" 2>/dev/null)" in
      0x8086) nv_prime="intelBusId" ;;
      0x1002) nv_prime="amdgpuBusId" ;;
      *) continue ;;
    esac
    nv_prime+=" $(pci_id "${d##*/}") $(pci_id "$nv_slot")"
    break
  done
fi
ui_confirm "$CARD_BORDER_ANSI" "Enable Wi-Fi (iwd)?" && wifi=1
ask_wifi_pass() {
  err_msg=""
  while true; do
    ui_input "$CARD_BORDER_ANSI" "Empty for an open network." "Wi-Fi password for $ssid: " "password" "" "$err_msg"
    wifi_pass="$UI_RESULT"
    [ -z "$wifi_pass" ] || { [ "${#wifi_pass}" -ge 8 ] && [ "${#wifi_pass}" -le 63 ]; } || [[ "$wifi_pass" =~ ^[0-9a-fA-F]{64}$ ]] && break
    err_msg="WPA password must be 8-63 characters."
  done
}
# The Wi-Fi this live USB is on (NixOS ISOs use NetworkManager). Root reads
# system-stored secrets; a desktop-keyring one (psk-flags=1) comes back empty
# and is asked for. Only open and WPA/SAE-PSK networks: iwd has no WEP, and
# enterprise (802.1X) needs certificates this doesn't copy.
live_ssid="" live_pass="" live_open=0
if [ "$wifi" = 1 ] && command -v nmcli >/dev/null; then
  live_uuid=$(nmcli -g UUID,TYPE connection show --active 2>/dev/null | awk -F: '$2 == "802-11-wireless" {print $1; exit}') || true
  if [ -n "$live_uuid" ]; then
    live_km=$(nmcli --escape no -g 802-11-wireless-security.key-mgmt connection show "$live_uuid" 2>/dev/null) || true
    case "$live_km" in
      "") live_open=1 ;;
      wpa-psk | sae) live_pass=$(nmcli --escape no -s -g 802-11-wireless-security.psk connection show "$live_uuid" 2>/dev/null) || true ;;
      *) live_uuid="" ;;
    esac
    [ -z "$live_uuid" ] || live_ssid=$(nmcli --escape no -g 802-11-wireless.ssid connection show "$live_uuid" 2>/dev/null) || true
  fi
fi
if [ -n "$live_ssid" ] && ui_confirm "$CARD_BORDER_ANSI" "Copy Wi-Fi \"$live_ssid\" from this USB?"; then
  ssid="$live_ssid" wifi_pass="$live_pass"
  [ "$live_open" = 1 ] || [ -n "$wifi_pass" ] || ask_wifi_pass
elif [ "$wifi" = 1 ] && ui_confirm "$CARD_BORDER_ANSI" "Set up a Wi-Fi network now?" 1; then
  err_msg=""
  while true; do
    ui_input "$CARD_BORDER_ANSI" "" "Network name (SSID): " "text" "" "$err_msg"
    ssid="$UI_RESULT"
    [ -n "$ssid" ] && [ "$(printf %s "$ssid" | wc -c)" -le 32 ] && break
    err_msg="SSID must be 1-32 bytes."
  done
  ask_wifi_pass
fi
unset live_pass
ui_confirm "$CARD_BORDER_ANSI" "Enable Bluetooth?" 1 && bt=1
ui_confirm "$CARD_BORDER_ANSI" "Enable Mullvad VPN?" && mullvad=1
# mujo.features.* (nixos/core/base.nix), all on unless declined one by one.
feats=(gaming minecraft searxng agents discord)
feat_names=("Gaming (Steam, GameMode)" "Minecraft server" "SearXNG search" "AI agents (pi, herdr, vm-mcp)" "Discord (Vesktop)")
feat_on=(1 1 1 1 1)
if ! ui_confirm "$CARD_BORDER_ANSI" "Install all apps (gaming, Minecraft, SearXNG, AI agents, Discord)?"; then
  for i in "${!feats[@]}"; do
    ui_confirm "$CARD_BORDER_ANSI" "Enable ${feat_names[i]}?" || feat_on[i]=0
  done
fi
feat_off=""
for i in "${!feats[@]}"; do [ "${feat_on[i]}" = 1 ] || feat_off+="${feat_off:+, }${feats[i]}"; done
gpu_line="Mesa"
if [ "$nvidia" = 1 ]; then gpu_line="NVIDIA driver ($nv_note)${nv_prime:+, PRIME offload}"; elif [ -n "$nv_note" ]; then gpu_line="NVIDIA on nouveau${nv_open:-, $nv_note}"; fi
onoff() { if [ "$1" = 1 ]; then echo on; else echo off; fi; }

# 6. Summary + typed confirmation
disk_base=$(basename "$disk_dev")
confirm_warn="ALL DATA ON $disk_dev WILL BE DESTROYED."
summary_lines=(
  "Disk:     $picked"
  "By-ID:    $target_dev"
  "Username: $username (home: /home/user)"
  "Layout:   tmpfs /, 40%VG system, LUKS2 encrypted data"
  "Features: Wi-Fi $(onoff "$wifi")${ssid:+ ($ssid)}, Bluetooth $(onoff "$bt"), Mullvad $(onoff "$mullvad")"
  "Apps:     ${feat_off:+all but }${feat_off:-all}"
  "GPU:      $gpu_line"
)
[ "$bios" = 1 ] && summary_lines+=("Boot:     Legacy BIOS (GRUB; Secure Boot & store-verify off)")
summary_lines+=("${confirm_warn}"$'\x1f'"${ANSI_RED}${ANSI_BOLD}${confirm_warn}${ANSI_RST}")
open_card 6 "Confirm" "$MUJO_YELLOW" 17 "${summary_lines[@]}"
ui_input "$CARD_BORDER_ANSI" "Type '$disk_base' to confirm wiping $disk_dev:" "> " "placeholder" "$disk_base"
confirm="$UI_RESULT"
if [ "$confirm" != "$disk_base" ]; then
  die "Confirmation '$confirm' did not match '$disk_base'. Nothing was modified."
fi

# 7. Prepare writable flake copy
if ! command -v disko >/dev/null; then
  open_card 7 "Prepare flake" "$MUJO_ACCENT" 10 "Fetching the installer's tools (disko, sbctl, ...)."
  bg_wait tools-done "Downloading..." || true
  [ -s "$BG_DIR/tools" ] && PATH="$(cat "$BG_DIR/tools")/bin:$PATH"
  if ! command -v disko >/dev/null || ! command -v jq >/dev/null; then
    die "Could not download the installer's tools (see $LOG_FILE)."
  fi
fi
begin_step 7 "Prepare flake" "Generating hardware configuration for this machine..."
workdir=$(mktemp -d /tmp/mujo-install.XXXXXX)
cp -a "$MUJO_FLAKE"/. "$workdir"/
chmod -R u+w "$workdir"
printf '%s\n' "$username" > "$workdir/nixos/core/username"

hwcfg=$(priv nixos-generate-config --no-filesystems --show-hardware-config)
machine_header="{...}: {"
machine_boot=""
if [ "$bios" = 1 ]; then
  machine_header="{lib, ...}: {"
  machine_boot="  security.mujo.boot.secureBoot = lib.mkForce false;
  boot.loader.grub.devices = lib.mkForce [\"$target_dev\"];
  boot.loader.grub.efiSupport = lib.mkForce false;
  boot.loader.grub.efiInstallAsRemovable = lib.mkForce false;
"
fi
# Only non-defaults (nixos/hosts/generic/configuration.nix, services/mullvad.nix).
[ "$wifi" = 1 ] || machine_boot+="  networking.wireless.iwd.enable = false;
"
[ "$bt" = 0 ] || machine_boot+="  hardware.bluetooth.enable = true;
"
[ "$mullvad" = 1 ] || machine_boot+="  services.mullvad-vpn.enable = false;
"
[ "$nvidia" = 0 ] || machine_boot+="  services.xserver.videoDrivers = [\"nvidia\"];
  hardware.nvidia.open = $nv_open;
"
if [ -n "$nv_prime" ]; then
  read -r k igpu dgpu <<<"$nv_prime"
  machine_boot+="  hardware.nvidia.prime.$k = \"$igpu\";
  hardware.nvidia.prime.nvidiaBusId = \"$dgpu\";
"
fi
for i in "${!feats[@]}"; do
  [ "${feat_on[i]}" = 1 ] || machine_boot+="  mujo.features.${feats[i]}.enable = false;
"
done
cat > "$workdir/nixos/hosts/generic/_machine.nix" <<EOF
$machine_header
  imports = [
    (
$hwcfg
    )
  ];
  disko.devices.disk.main.device = "$target_dev";
  disko.devices.lvm_vg.btrfs_vg.lvs.data.content.passwordFile = "$pwfile";
$machine_boot}
EOF
git -C "$workdir" init -q
git -C "$workdir" add -A

# 8. Partition, format, mount
begin_step 8 "Partition & format"
run_logged "Running disko (destroy, format, mount)" \
  priv disko --mode destroy,format,mount --yes-wipe-all-disks --flake "$workdir#generic"

# Strip format-time passwordFile before nixos-install and copying to ~/nixconf.
grep -v 'lvs\.data\.content\.passwordFile' "$workdir/nixos/hosts/generic/_machine.nix" > "$workdir/nixos/hosts/generic/_machine.nix.tmp"
mv "$workdir/nixos/hosts/generic/_machine.nix.tmp" "$workdir/nixos/hosts/generic/_machine.nix"
git -C "$workdir" add -A

# 9. Login password hash
begin_step 9 "Password hash" "Writing yescrypt password hash to $MNT_ROOT/persist/passwd..."
priv install -d -m 755 "$MNT_ROOT/persist"
priv write_passwd "$pwfile" "$MNT_ROOT/persist/passwd"
priv chmod 600 "$MNT_ROOT/persist/passwd"

# iwd profile on the plain system persist (/var/lib/iwd): Wi-Fi works before unlock.
# Root writes it in real mode; in demo MNT_ROOT is a /tmp dir. printf is a builtin: the password never hits argv.
if [ -n "$ssid" ]; then
  iwd_dir="$MNT_ROOT/persist/system/var/lib/iwd"
  if [[ "$ssid" =~ ^[A-Za-z0-9_-]+$ ]]; then iwd_name="$ssid"; else iwd_name="=$(printf %s "$ssid" | od -An -tx1 | tr -d ' \n')"; fi
  install -d -m 700 "$iwd_dir"
  (
    umask 077
    if [ -n "$wifi_pass" ]; then
      # A 64-hex key is the raw PSK (NetworkManager may store that), not a passphrase.
      iwd_key=Passphrase
      [[ "$wifi_pass" =~ ^[0-9a-fA-F]{64}$ ]] && iwd_key=PreSharedKey
      printf '[Security]\n%s=%s\n' "$iwd_key" "$wifi_pass" > "$iwd_dir/$iwd_name.psk"
    else
      : > "$iwd_dir/$iwd_name.open"
    fi
  )
fi
unset wifi_pass

# 10. Encrypted userdata: signing keys + repo copy
begin_step 10 "Encrypted userdata" "Preparing signing keys and copying repo..."
if [ "$DEMO" = 1 ] || [ ! -e /dev/mapper/data ]; then
  priv cryptsetup open --allow-discards --key-file="$pwfile" /dev/btrfs_vg/data data >> "$LOG_FILE" 2>&1
fi
ud=$(mktemp -d /tmp/mujo-userdata.XXXXXX)
priv mount -t btrfs -o subvol=userdata,noatime,compress=zstd:1 /dev/mapper/data "$ud"

if [ "$bios" = 0 ]; then
  install -d -m 700 "$ud/sbctl"
  sbctl_conf=$(mktemp /tmp/mujo-sbctl.XXXXXX)
  printf 'keydir: %s/sbctl/keys\nguid: %s/sbctl/GUID\n' "$ud" "$ud" > "$sbctl_conf"
  priv sbctl --disable-landlock --config "$sbctl_conf" create-keys >> "$LOG_FILE" 2>&1
  rm -f "$sbctl_conf"
  sbctl_conf=""

  priv gen_store_key "$ud/sbctl/mujo-store.key" "$workdir/nixos/security/store-verify/store-verify.pub"
else
  rm -f "$workdir/nixos/security/store-verify/store-verify.pub"
fi
git -C "$workdir" add -A

priv install -d -o 1000 -g 100 -m 700 "$ud/home/user"
priv install -d -o 1000 -g 100 -m 755 "$ud/home/user/nixconf"
cp -a "$workdir"/. "$ud/home/user/nixconf"/
priv chown -R 1000:100 "$ud/home/user/nixconf"

if [ "$bios" = 0 ]; then
  # Expose the encrypted sbctl keys during nixos-install so lzbt + mujoStoreSign sign the boot chain and store closure.
  priv install -d -m 700 "$MNT_ROOT/var/lib/sbctl"
  priv mount --bind "$ud/sbctl" "$MNT_ROOT/var/lib/sbctl"
fi

# 11. Install NixOS
# Built here first, the way nixos-install builds a flake (--store, auto?trusted=1),
# so its progress shows in the card (build_view); nixos-install then only sets the
# profile and installs the bootloader.
build_t0=$(date +%s)
begin_step 11 "Install NixOS"
if [ "$DEMO" = 1 ]; then
  demo_build_stream 2>&1 >/dev/null | build_events | build_view
  system=/nix/store/demo-nixos-system
else
  sys_link="$(mktemp -d -p "$MNT_ROOT")/system"
  nix build "$workdir#nixosConfigurations.generic.config.system.build.toplevel" \
    --store "$MNT_ROOT" --extra-substituters 'auto?trusted=1' --out-link "$sys_link" \
    --log-format internal-json -v 2>&1 >/dev/null | tee -a "$LOG_FILE" | build_events | build_view
  system=$(readlink -f "$sys_link")
fi
built_in=$(fmt_elapsed "$build_t0")
begin_step 11 "Install NixOS"
built_plain="$CHK SYSTEM BUILT · $built_in"
card_row "$ANSI_ACCENT" "$built_plain" "${ANSI_GREEN}${ANSI_BOLD}${built_plain}${ANSI_RST}"
run_logged "Installing bootloader" \
  priv nixos-install --system "$system" --root "$MNT_ROOT" --no-root-passwd --no-channel-copy

# 12. Unmount & Done
begin_step 12 "Finish" "Unmounting filesystems and locking encrypted volume..."
if [ "$DEMO" = 1 ]; then
  priv umount "$MNT_ROOT/var/lib/sbctl"
else
  mountpoint -q "$MNT_ROOT/var/lib/sbctl" && priv umount "$MNT_ROOT/var/lib/sbctl"
fi
priv umount "$ud"
if [ "$DEMO" = 1 ]; then
  rm -rf "$ud"
else
  rmdir "$ud"
fi
ud=""
priv umount -R "$MNT_ROOT"
priv cryptsetup close data
priv vgchange -an btrfs_vg >> "$LOG_FILE" 2>&1 || true

ART=check
done_hdr="INSTALLATION COMPLETE · $(fmt_elapsed "$START_TS")"
done_lines=(
  "${done_hdr}"$'\x1f'"${ANSI_GREEN}${ANSI_BOLD}${done_hdr}${ANSI_RST}"
  "1. Remove the USB stick and restart."
  "2. Enter your password at the lock screen: it unlocks your data."
)
open_card 12 "Finish" "$MUJO_GREEN" $((${#done_lines[@]} + 9)) "${done_lines[@]}"
if ui_confirm "$CARD_BORDER_ANSI" "Reboot now?"; then
  priv systemctl reboot
fi

