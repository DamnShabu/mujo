#!/usr/bin/env bash
set -euo pipefail

MUJO_BG="${MUJO_BG:-#0F1419}"
MUJO_MUTED="${MUJO_MUTED:-#3E4B59}"
MUJO_FG="${MUJO_FG:-#E6E1CF}"
MUJO_RED="${MUJO_RED:-#F07178}"
MUJO_YELLOW="${MUJO_YELLOW:-#FFB454}"
MUJO_GREEN="${MUJO_GREEN:-#B8CC52}"
MUJO_CYAN="${MUJO_CYAN:-#95E6CB}"
MUJO_ACCENT="${MUJO_ACCENT:-#59C2FF}"
MUJO_MC_PORTS="${MUJO_MC_PORTS:-25565 25566}"

SERVERS_DIR="${MUJO_MC_DIR:-$HOME/Documents/Servers}"
PLAYIT_SECRET="${MUJO_PLAYIT_SECRET:-$HOME/.config/playit/secret}"

# --- Pure file-editing helpers (exercised by --self-test) ---

props_get() {
  local file="$1" key="$2"
  [ -f "$file" ] || return 0
  MUJO_KEY="$key" awk '
    BEGIN { k = ENVIRON["MUJO_KEY"]; found = 0 }
    { sub(/\r$/, "") }
    /^[[:space:]]*(#|!|$)/ { next }
    {
      i = index($0, "=")
      if (i > 0 && substr($0, 1, i - 1) == k) {
        val = substr($0, i + 1)
        found = 1
      }
    }
    END { if (found) print val }
  ' "$file"
}

props_set() {
  local file="$1" key="$2" val="$3" tmp
  [ -f "$file" ] || : > "$file"
  tmp=$(mktemp "${file}.XXXXXX")
  MUJO_KEY="$key" MUJO_VAL="$val" awk '
    BEGIN { k = ENVIRON["MUJO_KEY"]; v = ENVIRON["MUJO_VAL"]; done = 0 }
    {
      cr = (sub(/\r$/, "") ? "\r" : "")
      if (!done && $0 !~ /^[[:space:]]*(#|!|$)/) {
        i = index($0, "=")
        if (i > 0 && substr($0, 1, i - 1) == k) {
          print k "=" v cr
          done = 1
          next
        }
      }
      print $0 cr
    }
    END { if (!done) print k "=" v }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

jvm_get_xmx() {
  local file="$1"
  [ -f "$file" ] || return 0
  awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*(#|$)/ { next }
    {
      sub(/#.*$/, "")
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^-Xmx[0-9]+[mMgGkK]?$/) val = substr($i, 5)
      }
    }
    END { if (val != "") print val }
  ' "$file"
}

jvm_set_ram() {
  local file="$1" size="$2" tmp
  [ -f "$file" ] || : > "$file"
  tmp=$(mktemp "${file}.XXXXXX")
  MUJO_RAM="$size" awk '
    BEGIN { sz = ENVIRON["MUJO_RAM"]; has_xmx = 0 }
    {
      cr = (sub(/\r$/, "") ? "\r" : "")
      if ($0 ~ /^[[:space:]]*(#|$)/) {
        print $0 cr
        next
      }
      line = $0
      if (match(line, /(^|[[:space:]])-Xmx[0-9]+[mMgGkK]?([[:space:]]|$)/)) {
        has_xmx = 1
        # Replace exact -Xmx token while preserving surrounding whitespace.
        out = ""
        rest = line
        while (match(rest, /(^|[[:space:]])-Xmx[0-9]+[mMgGkK]?([[:space:]]|$)/)) {
          pre = substr(rest, 1, RSTART - 1)
          tok = substr(rest, RSTART, RLENGTH)
          lead = (tok ~ /^[[:space:]]/) ? substr(tok, 1, 1) : ""
          trail = (tok ~ /[[:space:]]$/) ? substr(tok, length(tok), 1) : ""
          out = out pre lead "-Xmx" sz trail
          rest = substr(rest, RSTART + RLENGTH)
        }
        line = out rest
      }
      if (match(line, /(^|[[:space:]])-Xms[0-9]+[mMgGkK]?([[:space:]]|$)/)) {
        out = ""
        rest = line
        while (match(rest, /(^|[[:space:]])-Xms[0-9]+[mMgGkK]?([[:space:]]|$)/)) {
          pre = substr(rest, 1, RSTART - 1)
          tok = substr(rest, RSTART, RLENGTH)
          lead = (tok ~ /^[[:space:]]/) ? substr(tok, 1, 1) : ""
          trail = (tok ~ /[[:space:]]$/) ? substr(tok, length(tok), 1) : ""
          out = out pre lead "-Xms" sz trail
          rest = substr(rest, RSTART + RLENGTH)
        }
        line = out rest
      }
      print line cr
    }
    END { if (!has_xmx) print "-Xmx" sz }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

port_in_list() {
  local needle="$1" list="$2" p
  for p in $list; do
    [ "$p" = "$needle" ] && return 0
  done
  return 1
}

pick_rcon_port() {
  local published="${1:-$MUJO_MC_PORTS}" port=25575
  while port_in_list "$port" "$published"; do
    port=$((port + 1))
  done
  printf '%s\n' "$port"
}

# Ensures RCON is enabled with a non-published port and a generated-once
# password. Prints "changed" if server.properties was modified, "ok" otherwise.
ensure_rcon() {
  local file="$1" published="${2:-$MUJO_MC_PORTS}"
  local enabled port pw changed=0

  enabled=$(props_get "$file" "enable-rcon")
  port=$(props_get "$file" "rcon.port")
  pw=$(props_get "$file" "rcon.password")

  if [ "$enabled" != "true" ]; then
    props_set "$file" "enable-rcon" "true"
    changed=1
  fi
  if [ -z "$port" ] || port_in_list "$port" "$published"; then
    port=$(pick_rcon_port "$published")
    props_set "$file" "rcon.port" "$port"
    changed=1
  fi
  if [ -z "$pw" ]; then
    pw=$(tr -d '-' < /proc/sys/kernel/random/uuid)
    props_set "$file" "rcon.password" "$pw"
    changed=1
  fi

  if [ "$changed" -eq 1 ]; then
    echo "changed"
  else
    echo "ok"
  fi
}

playit_tunnel_addr() {
  local json="$1" port="$2"
  [ -n "$json" ] && [ -n "$port" ] || return 0
  printf '%s' "$json" | jq -r --arg port "$port" '
    [ (.data?.tunnels? // [])[]
      | select((.origin?.data?.local_port? | tostring) == $port)
      | select(.alloc?.status? == "allocated")
      | .alloc.data
      | if (.assigned_srv // "") != "" then .assigned_srv
        elif (.assigned_domain // "") != "" and .port_start != null then "\(.assigned_domain):\(.port_start)"
        else empty end
    ] | first // empty
  ' 2>/dev/null || true
}

# --- Self-test ---

self_test() {
  local tmp fails=0
  tmp=$(mktemp -d)

  assert_eq() {
    local name="$1" got="$2" want="$3"
    if [ "$got" = "$want" ]; then
      echo "PASS $name"
    else
      echo "FAIL $name: got '$got', want '$want'"
      fails=1
    fi
  }

  local props="$tmp/server.properties"
  cat > "$props" <<'EOF'
#Minecraft server properties
#enable-rcon=false
motd=A Minecraft Server
level-type=minecraft\:normal
server-port=25565
enable-rcon=false
rcon.password=
rcon.port=25575
EOF

  assert_eq "props_get motd" "$(props_get "$props" "motd")" "A Minecraft Server"
  assert_eq "props_get port" "$(props_get "$props" "server-port")" "25565"
  assert_eq "props_get missing" "$(props_get "$props" "no-such-key")" ""

  props_set "$props" "motd" "Hello & / \ World!"
  assert_eq "props_set special chars" "$(props_get "$props" "motd")" "Hello & / \\ World!"
  assert_eq "props_set preserves level-type" "$(props_get "$props" "level-type")" 'minecraft\:normal'
  assert_eq "props_set preserves comment" "$(grep -c '^#enable-rcon=false$' "$props")" "1"

  props_set "$props" "white-list" "true"
  assert_eq "props_set adds missing" "$(props_get "$props" "white-list")" "true"

  local r1 r2 pw1 pw2
  r1=$(ensure_rcon "$props" "25565 25566")
  assert_eq "ensure_rcon first changes" "$r1" "changed"
  assert_eq "ensure_rcon enables" "$(props_get "$props" "enable-rcon")" "true"
  assert_eq "ensure_rcon keeps non-published port" "$(props_get "$props" "rcon.port")" "25575"
  pw1=$(props_get "$props" "rcon.password")
  if [ -n "$pw1" ]; then
    echo "PASS ensure_rcon generated password"
  else
    echo "FAIL ensure_rcon empty password"
    fails=1
  fi

  r2=$(ensure_rcon "$props" "25565 25566")
  pw2=$(props_get "$props" "rcon.password")
  assert_eq "ensure_rcon second idempotent" "$r2" "ok"
  assert_eq "ensure_rcon keeps password" "$pw2" "$pw1"

  # Conflict: rcon.port is in published ports list -> moved off it.
  local r3
  r3=$(ensure_rcon "$props" "25565 25575")
  assert_eq "ensure_rcon avoids published port" "$r3" "changed"
  assert_eq "ensure_rcon picked 25576" "$(props_get "$props" "rcon.port")" "25576"

  # Commented enable-rcon only (no active key) -> adds active key, preserves comment.
  local props2="$tmp/server2.properties"
  printf '#enable-rcon=false\nserver-port=25566\n' > "$props2"
  ensure_rcon "$props2" "25565 25566" >/dev/null
  assert_eq "ensure_rcon keeps comment in props2" "$(grep -c '^#enable-rcon=false$' "$props2")" "1"
  assert_eq "ensure_rcon adds active in props2" "$(props_get "$props2" "enable-rcon")" "true"

  local jvm="$tmp/user_jvm_args.txt"
  cat > "$jvm" <<'EOF'
# -Xmx4G
# keep this comment
-Xms8G
-Xmx8G
-XX:+UseG1GC
EOF

  assert_eq "jvm_get_xmx" "$(jvm_get_xmx "$jvm")" "8G"
  jvm_set_ram "$jvm" "12G"
  assert_eq "jvm_set_ram updates Xmx" "$(jvm_get_xmx "$jvm")" "12G"
  assert_eq "jvm_set_ram updates Xms" "$(grep -c '^-Xms12G$' "$jvm")" "1"
  assert_eq "jvm_set_ram preserves comment" "$(grep -c '^# -Xmx4G$' "$jvm")" "1"
  assert_eq "jvm_set_ram preserves flags" "$(grep -c '^-XX:+UseG1GC$' "$jvm")" "1"

  local jvm2="$tmp/user_jvm_args2.txt"
  printf '# -Xmx4G\n-XX:+UseG1GC\n' > "$jvm2"
  jvm_set_ram "$jvm2" "6G"
  assert_eq "jvm_set_ram adds missing Xmx" "$(jvm_get_xmx "$jvm2")" "6G"
  assert_eq "jvm_set_ram keeps commented Xmx" "$(grep -c '^# -Xmx4G$' "$jvm2")" "1"

  local tunnels_sample='{"status":"success","data":{"tunnels":[
    {"id":"1","alloc":{"status":"allocated","data":{"assigned_domain":"example.gl.joinmc.link","assigned_srv":null,"port_start":12345}},"origin":{"type":"agent","data":{"local_ip":"127.0.0.1","local_port":25565}}},
    {"id":"2","alloc":{"status":"allocated","data":{"assigned_domain":"other.gl.joinmc.link","assigned_srv":"play.example.com","port_start":23456}},"origin":{"type":"agent","data":{"local_ip":"127.0.0.1","local_port":25566}}},
    {"id":"3","alloc":{"status":"pending"},"origin":{"type":"agent","data":{"local_ip":"127.0.0.1","local_port":25567}}},
    {"id":"4","alloc":{"status":"allocated","data":{"assigned_domain":"m.joinmc.link","assigned_srv":null,"port_start":34567}},"origin":null}
  ]}}'
  assert_eq "playit_tunnel_addr domain:port" "$(playit_tunnel_addr "$tunnels_sample" "25565")" "example.gl.joinmc.link:12345"
  assert_eq "playit_tunnel_addr assigned_srv" "$(playit_tunnel_addr "$tunnels_sample" "25566")" "play.example.com"
  assert_eq "playit_tunnel_addr pending" "$(playit_tunnel_addr "$tunnels_sample" "25567")" ""
  assert_eq "playit_tunnel_addr unmatched port" "$(playit_tunnel_addr "$tunnels_sample" "25568")" ""
  assert_eq "playit_tunnel_addr empty list" "$(playit_tunnel_addr '{"status":"success","data":{"tunnels":[]}}' "25565")" ""
  assert_eq "playit_tunnel_addr empty input" "$(playit_tunnel_addr "" "25565")" ""

  rm -rf "$tmp"
  return "$fails"
}

# --- TUI / Runtime helpers ---

init_theme() {
  export GUM_CHOOSE_CURSOR_FOREGROUND="$MUJO_ACCENT"
  export GUM_CHOOSE_SELECTED_FOREGROUND="$MUJO_CYAN"
  export GUM_CHOOSE_HEADER_FOREGROUND="$MUJO_FG"
  export GUM_INPUT_CURSOR_FOREGROUND="$MUJO_ACCENT"
  export GUM_INPUT_PROMPT_FOREGROUND="$MUJO_ACCENT"
  export GUM_INPUT_HEADER_FOREGROUND="$MUJO_FG"
  export GUM_CONFIRM_PROMPT_FOREGROUND="$MUJO_FG"
  export GUM_CONFIRM_SELECTED_FOREGROUND="$MUJO_BG"
  export GUM_CONFIRM_SELECTED_BACKGROUND="$MUJO_ACCENT"
  export GUM_CONFIRM_UNSELECTED_FOREGROUND="$MUJO_MUTED"
  export GUM_SPIN_SPINNER_FOREGROUND="$MUJO_ACCENT"
  export GUM_SPIN_TITLE_FOREGROUND="$MUJO_FG"
}

show_header() {
  local subtitle="${1:-}"
  printf '\033[2J\033[H'
  gum style --border rounded --border-foreground "$MUJO_ACCENT" --padding "0 2" --bold \
    --foreground "$MUJO_FG" "mujō · minecraft"
  [ -n "$subtitle" ] && gum style --foreground "$MUJO_MUTED" "$subtitle"
  echo ""
}

pause_msg() {
  local color="$1" msg="$2"
  echo ""
  gum style --foreground "$color" "$msg"
  gum input --placeholder "" --prompt "Press Enter to continue..." >/dev/null || true
}

unit_status() {
  local unit="$1" raw
  raw=$(systemctl --user is-active "$unit" 2>/dev/null || true)
  case "$raw" in
    active) echo "running" ;;
    activating) echo "starting" ;;
    deactivating) echo "stopping" ;;
    failed) echo "failed" ;;
    *) echo "stopped" ;;
  esac
}

status_color() {
  case "$1" in
    running) printf '%s' "$MUJO_GREEN" ;;
    starting | stopping) printf '%s' "$MUJO_YELLOW" ;;
    failed | unreachable) printf '%s' "$MUJO_RED" ;;
    *) printf '%s' "$MUJO_MUTED" ;;
  esac
}

container_netns() {
  local container="$1" pid
  pid=$(podman inspect -f '{{.State.Pid}}' "$container" 2>/dev/null || true)
  [ -n "$pid" ] && [ "$pid" != "0" ] || return 1
  podman unshare readlink "/proc/$pid/ns/net" 2>/dev/null || return 1
}

container_net_ok() {
  local container="$1" infra_id c_ns i_ns
  infra_id=$(podman pod inspect mc -f '{{.InfraContainerID}}' 2>/dev/null || true)
  [ -n "$infra_id" ] || return 1
  c_ns=$(container_netns "$container") || return 1
  i_ns=$(container_netns "$infra_id") || return 1
  [ "$c_ns" = "$i_ns" ]
}

rcon_send() {
  local name="$1" cmd="$2"
  local props="$SERVERS_DIR/$name/server.properties"
  local port pw pid

  port=$(props_get "$props" "rcon.port")
  pw=$(props_get "$props" "rcon.password")
  [ -n "$port" ] && [ -n "$pw" ] || { echo "RCON not configured in $props" >&2; return 1; }

  pid=$(podman inspect -f '{{.State.Pid}}' "mc-$name" 2>/dev/null || true)
  if [ -z "$pid" ] || [ "$pid" = "0" ]; then
    echo "Container mc-$name is not running." >&2
    return 1
  fi

  podman unshare nsenter --net --target "$pid" mcrcon -c -H 127.0.0.1 -P "$port" -p "$pw" "$cmd"
}

list_servers() {
  local dir
  [ -d "$SERVERS_DIR" ] || return 0
  for dir in "$SERVERS_DIR"/*/; do
    [ -f "${dir}run.sh" ] || continue
    basename "$dir"
  done
}

wait_unit_state() {
  local unit="$1" want="$2" s
  for _ in $(seq 1 120); do
    s=$(systemctl --user is-active "$unit" 2>/dev/null || true)
    if [ "$want" = "active" ]; then
      [ "$s" = "active" ] && return 0
      [ "$s" = "failed" ] && return 1
    else
      [ "$s" = "inactive" ] || [ "$s" = "failed" ] && return 0
    fi
    sleep 0.5
  done
  return 1
}

server_action_ctl() {
  local action="$1" name="$2" title="$3"
  local unit="minecraft@$name"
  echo ""
  if ! gum spin --show-error --title "$title" -- systemctl --user "$action" "$unit"; then
    pause_msg "$MUJO_RED" "systemctl --user $action $unit failed."
    return 1
  fi
  if [ "$action" = "start" ] || [ "$action" = "restart" ]; then
    gum spin --show-error --title "Waiting for $name to become active..." -- \
      bash "${BASH_SOURCE[0]}" --wait-state "$unit" active || {
        pause_msg "$MUJO_RED" "$name failed to reach active state."
        return 1
      }
  else
    gum spin --show-error --title "Waiting for $name to stop..." -- \
      bash "${BASH_SOURCE[0]}" --wait-state "$unit" inactive || true
  fi
}

view_console() {
  local unit="$1" label="$2"
  show_header "Console · $label (Ctrl-C returns to menu)"
  trap ':' INT
  journalctl --user -n 50 -fu "$unit" || true
  trap - INT
}

send_command_ui() {
  local name="$1"
  local props="$SERVERS_DIR/$name/server.properties"
  local rcon_state cmd out

  if [ "$(unit_status "minecraft@$name")" != "running" ]; then
    pause_msg "$MUJO_YELLOW" "Server $name is not running."
    return 0
  fi

  rcon_state=$(ensure_rcon "$props" "$MUJO_MC_PORTS")
  if [ "$rcon_state" = "changed" ]; then
    pause_msg "$MUJO_YELLOW" "RCON was just enabled in server.properties. Restart $name before sending commands."
    return 0
  fi

  show_header "Send command · $name"
  cmd=$(gum input --header "RCON command (Esc/Ctrl-C to cancel):" --placeholder "say hello") || return 0
  [ -n "$cmd" ] || return 0

  if out=$(rcon_send "$name" "$cmd" 2>&1); then
    echo ""
    gum style --border rounded --border-foreground "$MUJO_CYAN" --padding "0 1" --width 78 \
      "${out:-"(command sent, empty reply)"}"
    gum input --placeholder "" --prompt "Press Enter to continue..." >/dev/null || true
  else
    pause_msg "$MUJO_RED" "RCON failed (server still starting, or started before RCON was enabled): $out"
  fi
}

settings_menu() {
  local name="$1"
  local dir="$SERVERS_DIR/$name"
  local props="$dir/server.properties"
  local jvm="$dir/user_jvm_args.txt"
  local st cur_ram cur_port cur_motd choice new_ram new_port new_motd rcon_state

  while true; do
    st=$(unit_status "minecraft@$name")
    cur_ram=$(jvm_get_xmx "$jvm")
    cur_port=$(props_get "$props" "server-port")
    cur_motd=$(props_get "$props" "motd")

    show_header "Settings · $name"
    if [ "$st" = "running" ] || [ "$st" = "starting" ]; then
      gum style --foreground "$MUJO_YELLOW" "Warning: $name is $st — changes apply after restart."
      echo ""
    fi

    choice=$(gum choose --header "Edit setting (Esc to go back):" \
      "RAM (${cur_ram:-unset})" \
      "Port (${cur_port:-unset})" \
      "MOTD (${cur_motd:-unset})" \
      "Back") || return 0

    case "$choice" in
      RAM*)
        new_ram=$(gum choose --header "Select RAM (-Xmx / -Xms):" \
          "2G" "4G" "6G" "8G" "12G" "16G" "Custom" "Back") || continue
        [ "$new_ram" = "Back" ] && continue
        if [ "$new_ram" = "Custom" ]; then
          new_ram=$(gum input --header "Enter heap size (e.g. 10G or 4096M):" --value "${cur_ram:-4G}") || continue
          if [[ ! "$new_ram" =~ ^[0-9]+[GgMm]$ ]]; then
            pause_msg "$MUJO_RED" "Invalid RAM value '$new_ram' (expected e.g. 8G or 4096M)."
            continue
          fi
          new_ram="${new_ram^^}"
        fi
        jvm_set_ram "$jvm" "$new_ram"
        rcon_state=$(ensure_rcon "$props" "$MUJO_MC_PORTS")
        [ "$rcon_state" = "changed" ] && pause_msg "$MUJO_CYAN" "Saved RAM=$new_ram (also enabled RCON for next start)."
        ;;
      Port*)
        local -a port_opts=()
        local p
        for p in $MUJO_MC_PORTS; do port_opts+=("$p"); done
        port_opts+=("Back")
        new_port=$(gum choose --header "Select published port:" "${port_opts[@]}") || continue
        [ "$new_port" = "Back" ] && continue
        props_set "$props" "server-port" "$new_port"
        rcon_state=$(ensure_rcon "$props" "$MUJO_MC_PORTS")
        [ "$rcon_state" = "changed" ] && pause_msg "$MUJO_CYAN" "Saved port=$new_port (also enabled RCON for next start)."
        ;;
      MOTD*)
        new_motd=$(gum input --header "Server MOTD:" --value "$cur_motd") || continue
        props_set "$props" "motd" "$new_motd"
        rcon_state=$(ensure_rcon "$props" "$MUJO_MC_PORTS")
        [ "$rcon_state" = "changed" ] && pause_msg "$MUJO_CYAN" "Saved MOTD (also enabled RCON for next start)."
        ;;
      Back)
        return 0
        ;;
    esac
  done
}

fix_server_network() {
  local name="$1"
  gum confirm "Stop $name & playit, clean up pod mc if idle, and restart $name?" || return 0
  gum spin --show-error --title "Stopping $name and playit..." -- \
    systemctl --user stop "minecraft@$name" playit.service || {
      pause_msg "$MUJO_RED" "Failed to stop minecraft@$name or playit.service."
      return 1
    }
  if ! podman ps --filter pod=mc --format '{{.IsInfra}}' 2>/dev/null | grep -q false; then
    podman pod rm -f mc >/dev/null 2>&1 || true
  fi
  server_action_ctl start "$name" "Starting $name..." || true
}

server_menu() {
  local name="$1" tunnels_json="${2:-}"
  local props="$SERVERS_DIR/$name/server.properties"
  local jvm="$SERVERS_DIR/$name/user_jvm_args.txt"
  local st port ram pub choice

  while true; do
    st=$(unit_status "minecraft@$name")
    if [ "$st" = "running" ] && ! container_net_ok "mc-$name"; then
      st="unreachable"
    fi
    port=$(props_get "$props" "server-port")
    ram=$(jvm_get_xmx "$jvm")
    pub=$(playit_tunnel_addr "$tunnels_json" "$port")

    show_header "Server · $name"
    gum style --border rounded --border-foreground "$(status_color "$st")" --padding "0 1" --width 78 \
      "Status: $st   Port: ${port:-?}   RAM: ${ram:-?}" \
      "LAN:    localhost:${port:-?}   Public: ${pub:-no tunnel}"
    echo ""
    if [ "$st" = "unreachable" ]; then
      gum style --foreground "$MUJO_RED" \
        "Warning: mc-$name is not in pod mc's network namespace (unreachable)."
      echo ""
    fi

    local -a opts=()
    if [ "$st" = "running" ] || [ "$st" = "starting" ] || [ "$st" = "unreachable" ]; then
      [ "$st" = "unreachable" ] && opts+=("Fix network (restart server)")
      opts+=("Stop" "Restart" "Console" "Send command" "Settings" "Back")
    else
      opts+=("Start" "Console" "Settings" "Back")
    fi

    choice=$(gum choose --header "Action (Esc to go back):" "${opts[@]}") || return 0
    case "$choice" in
      "Fix network (restart server)") fix_server_network "$name" ;;
      Start) server_action_ctl start "$name" "Starting $name (may pull image on first run)..." || true ;;
      Stop) server_action_ctl stop "$name" "Stopping $name..." || true ;;
      Restart) server_action_ctl restart "$name" "Restarting $name..." || true ;;
      Console) view_console "minecraft@$name" "$name" ;;
      "Send command") send_command_ui "$name" ;;
      Settings) settings_menu "$name" ;;
      Back) return 0 ;;
    esac
  done
}

PLAYIT_API="${MUJO_PLAYIT_API:-https://api.playit.gg}"

playit_tunnels_json() {
  [ -s "$PLAYIT_SECRET" ] || return 0
  local key
  key=$(tr -d '[:space:]' < "$PLAYIT_SECRET" 2>/dev/null) || return 0
  [ -n "$key" ] || return 0
  curl -sfS --max-time 5 -X POST "$PLAYIT_API/tunnels/list" \
    -H "Authorization: Agent-Key $key" \
    -H 'Content-Type: application/json' \
    -d '{"tunnel_id":null,"agent_id":null}' 2>/dev/null || true
}

save_playit_secret() {
  local secret="$1"
  install -d -m 700 "$(dirname "$PLAYIT_SECRET")"
  (
    umask 077
    printf '%s\n' "$secret" > "$PLAYIT_SECRET"
  )
  chmod 600 "$PLAYIT_SECRET"
}

# Claim protocol: https://github.com/playit-cloud/playit-agent/blob/master/packages/api_client/src/api.rs
playit_claim_post() {
  local path="$1" body="$2"
  curl -sfS -X POST "$PLAYIT_API$path" -H 'Content-Type: application/json' -d "$body"
}

playit_claim_start() {
  local code res status
  code=$(od -An -tx1 -N5 /dev/urandom | tr -d ' \n')
  res=$(playit_claim_post "/claim/setup" "{\"code\":\"$code\",\"agent_type\":\"assignable\",\"version\":\"mujo-mc\"}") || return 1
  status=$(printf '%s' "$res" | jq -r '.status // empty')
  [ "$status" = "success" ] || { echo "Unexpected claim setup response: $res" >&2; return 1; }
  printf '%s\n' "$code"
}

playit_claim_wait() {
  local code="$1" out_file="$2" res status data key
  while true; do
    res=$(playit_claim_post "/claim/setup" "{\"code\":\"$code\",\"agent_type\":\"assignable\",\"version\":\"mujo-mc\"}") || {
      sleep 2
      continue
    }
    status=$(printf '%s' "$res" | jq -r '.status // empty')
    data=$(printf '%s' "$res" | jq -r '.data // empty')
    if [ "$status" != "success" ]; then
      echo "Claim failed: $res" >&2
      return 1
    fi
    case "$data" in
      UserAccepted) break ;;
      UserRejected) echo "Claim was rejected in the browser." >&2; return 1 ;;
      WaitingForUserVisit | WaitingForUser) sleep 1 ;;
      *) echo "Unexpected claim state: $data" >&2; return 1 ;;
    esac
  done

  res=$(playit_claim_post "/claim/exchange" "{\"code\":\"$code\"}") || return 1
  key=$(printf '%s' "$res" | jq -r '.data.secret_key // empty')
  [ -n "$key" ] || { echo "Claim exchange failed: $res" >&2; return 1; }
  (
    umask 077
    printf '%s\n' "$key" > "$out_file"
  )
}

playit_claim_ui() {
  local st="$1" code url secret_file secret svc_action
  if ! code=$(playit_claim_start); then
    pause_msg "$MUJO_RED" "Failed to start playit.gg claim."
    return 0
  fi

  url="https://playit.gg/claim/$code"
  echo ""
  gum style --foreground "$MUJO_CYAN" "Claim URL: $url"
  if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" >/dev/null 2>&1 &
  fi
  echo ""

  secret_file=$(mktemp)
  if ! gum spin --show-error --title "Waiting for approval on playit.gg (Ctrl-C to cancel)..." -- \
    bash "${BASH_SOURCE[0]}" --claim-wait "$code" "$secret_file"; then
    rm -f "$secret_file"
    pause_msg "$MUJO_YELLOW" "Claim cancelled or failed."
    return 0
  fi

  secret=$(<"$secret_file")
  rm -f "$secret_file"
  if [ -z "$secret" ]; then
    pause_msg "$MUJO_RED" "Received empty secret from playit.gg."
    return 0
  fi

  save_playit_secret "$secret"
  svc_action="start"
  [ "$st" = "running" ] || [ "$st" = "starting" ] && svc_action="restart"
  if gum confirm "Secret saved (mode 600). ${svc_action^} playit.service now?"; then
    gum spin --show-error --title "${svc_action^}ing playit.service..." -- systemctl --user "$svc_action" playit.service ||
      pause_msg "$MUJO_RED" "Failed to $svc_action playit.service."
  fi
}

playit_menu() {
  local st secret_state tunnels_json choice secret s p url

  while true; do
    st=$(unit_status "playit.service")
    if [ "$st" = "running" ] && ! container_net_ok "playit"; then
      st="unreachable"
    fi
    if [ -s "$PLAYIT_SECRET" ]; then
      secret_state="present ($PLAYIT_SECRET)"
    else
      secret_state="missing ($PLAYIT_SECRET)"
    fi
    tunnels_json=$(playit_tunnels_json)

    show_header "playit.gg tunnel"
    gum style --border rounded --border-foreground "$(status_color "$st")" --padding "0 1" --width 78 \
      "Service: $st" \
      "Secret:  $secret_state"
    if [ "$st" = "failed" ] || [ "$st" = "starting" ]; then
      local jlog err_lines=""
      jlog=$(journalctl --user -u playit.service -n 50 -o cat 2>/dev/null || true)
      if [ -n "$jlog" ]; then
        err_lines=$(printf '%s\n' "$jlog" | grep -iE 'error|fail|denied' | tail -n 8 || true)
        [ -n "$err_lines" ] || err_lines=$(printf '%s\n' "$jlog" | tail -n 8)
      fi
      if [ -n "$err_lines" ]; then
        echo ""
        gum style --border rounded --border-foreground "$MUJO_RED" --padding "0 1" --width 78 \
          "$err_lines"
      fi
    fi
    if [ ! -s "$PLAYIT_SECRET" ]; then
      echo ""
      gum style --foreground "$MUJO_YELLOW" \
        "Link this machine to your playit.gg account via \"Claim in browser\"."
    elif [ -n "$tunnels_json" ]; then
      while IFS= read -r s; do
        [ -n "$s" ] || continue
        p=$(props_get "$SERVERS_DIR/$s/server.properties" "server-port")
        [ -n "$p" ] || continue
        if [ -z "$(playit_tunnel_addr "$tunnels_json" "$p")" ]; then
          echo ""
          gum style --foreground "$MUJO_YELLOW" \
            "no playit tunnel for :$p ($s) — add one on playit.gg: Minecraft Java → 127.0.0.1:$p"
        fi
      done < <(list_servers)
    fi
    echo ""

    local -a opts=()
    if [ "$st" = "running" ] || [ "$st" = "starting" ] || [ "$st" = "unreachable" ]; then
      opts+=("Stop" "Restart")
    else
      opts+=("Start")
    fi
    opts+=("Open playit.gg tunnels" "Claim in browser" "Paste secret" "Back")

    choice=$(gum choose --header "playit action (Esc to go back):" "${opts[@]}") || return 0
    case "$choice" in
      Start)
        if [ ! -s "$PLAYIT_SECRET" ]; then
          pause_msg "$MUJO_RED" "Claim or set the playit secret first (playit.service requires it)."
          continue
        fi
        gum spin --show-error --title "Starting playit.service..." -- systemctl --user start playit.service ||
          pause_msg "$MUJO_RED" "Failed to start playit.service."
        ;;
      Stop)
        gum spin --show-error --title "Stopping playit.service..." -- systemctl --user stop playit.service ||
          pause_msg "$MUJO_RED" "Failed to stop playit.service."
        ;;
      Restart)
        gum spin --show-error --title "Restarting playit.service..." -- systemctl --user restart playit.service ||
          pause_msg "$MUJO_RED" "Failed to restart playit.service."
        ;;
      "Open playit.gg tunnels")
        url="https://playit.gg/account/tunnels"
        if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v xdg-open >/dev/null 2>&1; then
          xdg-open "$url" >/dev/null 2>&1 &
          pause_msg "$MUJO_CYAN" "Opened $url"
        else
          pause_msg "$MUJO_CYAN" "Open in browser: $url"
        fi
        ;;
      "Claim in browser")
        playit_claim_ui "$st"
        ;;
      "Paste secret")
        secret=$(gum input --password --prompt "Secret: " --header "Paste playit.gg Docker agent secret (Esc to cancel):") || continue
        secret=$(printf '%s' "$secret" | tr -d '[:space:]')
        [ -n "$secret" ] || { pause_msg "$MUJO_YELLOW" "Empty secret — nothing written."; continue; }
        save_playit_secret "$secret"
        pause_msg "$MUJO_GREEN" "Secret saved (mode 600)."
        ;;
      Back)
        return 0
        ;;
    esac
  done
}

main() {
  case "${1:-}" in
    --self-test)
      self_test
      exit $?
      ;;
    --wait-state)
      wait_unit_state "$2" "$3"
      exit $?
      ;;
    --claim-wait)
      playit_claim_wait "$2" "$3"
      exit $?
      ;;
  esac

  init_theme

  while true; do
    local -a items=()
    local s st port ram pub tunnels_json playit_st choice

    tunnels_json=$(playit_tunnels_json)
    show_header "Servers in $SERVERS_DIR"

    while IFS= read -r s; do
      [ -n "$s" ] || continue
      st=$(unit_status "minecraft@$s")
      if [ "$st" = "running" ] && ! container_net_ok "mc-$s"; then
        st="unreachable"
      fi
      port=$(props_get "$SERVERS_DIR/$s/server.properties" "server-port")
      ram=$(jvm_get_xmx "$SERVERS_DIR/$s/user_jvm_args.txt")
      pub=$(playit_tunnel_addr "$tunnels_json" "$port")
      items+=("$(printf '%-22s  %-11s  %-4s  localhost:%-5s  %s' "$s" "$st" "${ram:-?}" "${port:-?}" "${pub:-no tunnel}")")
    done < <(list_servers)

    if [ "${#items[@]}" -eq 0 ]; then
      gum style --foreground "$MUJO_MUTED" "No servers with run.sh found in $SERVERS_DIR."
      echo ""
    fi

    playit_st=$(unit_status "playit.service")
    if [ "$playit_st" = "running" ] && ! container_net_ok "playit"; then
      playit_st="unreachable"
    fi
    items+=("playit ($playit_st)" "Quit")

    choice=$(gum choose --header "Select server or tool:" "${items[@]}") || break
    case "$choice" in
      Quit)
        break
        ;;
      playit\ *)
        playit_menu
        ;;
      *)
        server_menu "${choice%% *}" "$tunnels_json"
        ;;
    esac
  done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
