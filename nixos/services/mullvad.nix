{...}: {
  flake.nixosModules.mullvad = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # yami bar modules / desktop widgets (yami docs/CONFIG.md, "Bar modules
    # from scripts"), one script linked under three names, which picks what it
    # shows by the name it is run as:
    #   x:mullvad         overview (the bar shows only its first line): place,
    #                     relay, protection, list, device and expiry; never the
    #                     IP, as it is on screen. A click opens the Mullvad app
    #   x:mullvad-power   connect / disconnect button
    #   x:mullvad-region  the custom list in use; a click moves to the next one
    # Each streams one JSON line per tunnel state change off `mullvad status
    # listen`; when the daemon is down, listen exits and yami reruns the script
    # after `interval`.
    yamiWidget = pkgs.writeShellScript "yami-mullvad" ''
      PATH=${pkgs.mullvad}/bin:${pkgs.jq}/bin:${pkgs.gawk}/bin:${pkgs.coreutils}/bin:$PATH
      lists() { mullvad custom-list list 2>/dev/null | grep -v '^[[:space:]]'; }
      # The custom list named in the relay location constraint, if any.
      region() {
        loc=$(mullvad relay get 2>/dev/null | grep -m1 'Location:')
        lists | while read -r n; do
          case $loc in *"$n"*) echo "$n"; break ;; esac
        done
      }
      case $1 in
        toggle)
          case $(mullvad status) in
            Connected* | Connecting*) exec mullvad disconnect ;;
            *) exec mullvad connect ;;
          esac ;;
        next)
          # The list after the current one, wrapping; the first if none is set.
          next=$(lists | awk -v c="$(region)" 'NR == 1 { f = $0 } p { print; n = 1; exit } $0 == c { p = 1 } END { if (!n) print f }')
          exec mullvad relay set custom-list "$next" ;;
      esac
      mode=$(basename "$0")
      # Device and expiry change rarely and may ask the API: once per run.
      acct=
      if [ "$mode" = mullvad ]; then
        acct=$(mullvad account get 2>/dev/null | awk -F': *' '/^Device name/ { d = $2 } /^Expires at/ { e = substr($2, 1, 10) } END { if (d) print d " · until " e }')
      fi
      emit() {
        r=; [ "$mode" != mullvad-power ] && r=$(region)
        kill=$(mullvad lockdown-mode get 2>/dev/null | awk '{ print $NF }')
        mullvad status --json 2>/dev/null | jq -c --arg mode "$mode" --arg me "$0" --arg region "$r" \
          --arg acct "$acct" --arg kill "$kill" --arg app ${config.services.mullvad-vpn.gui.package}/bin/mullvad-vpn '
          (.details.location // {}) as $l
          | (.state == "connected" or .state == "connecting") as $on
          | (if $mode == "mullvad-power" then
              {text: (if $on then "disconnect" else "connect" end), icon: "power",
               color: (if $on then "dim" else "accent" end), click: "\($me) toggle"}
            elif $mode == "mullvad-region" then
              {text: (if $region == "" then "region" else $region end), icon: "net",
               color: "accent", click: "\($me) next"}
            else
              (.details.feature_indicators // []) as $f
              | (.details.endpoint // {}) as $e
              | ({
                  connected:    {text: ([$l.city, $l.country] | map(select(.)) | join(", ")), icon: "lock", color: "ok"},
                  connecting:   {text: "connecting...", icon: "lock", color: "warn"},
                  disconnecting:{text: "disconnecting...", icon: "lock", color: "warn"},
                  disconnected: {text: "vpn off", icon: "net", color: "dim"},
                  error:        {text: "blocked", icon: "lock", color: "warn"}
                }[.state] // {text: .state, icon: "net", color: "dim"})
              | .text = ([
                  .text,
                  ([$l.hostname, $e.protocol, (if $e.quantum_resistant then "quantum" else null end)]
                    | map(select(.)) | join(" · ")),
                  ([("kill switch " + (if $kill == "" then "?" else $kill end)),
                    (if $f | index("DnsContentBlockers") then "dns blocking" else null end),
                    (if $f | index("LanSharing") then "lan" else null end)]
                    | map(select(.)) | join(" · ")),
                  (if $region != "" then "list " + $region else null end),
                  (if $acct != "" then $acct else null end)
                ] | map(select(. != null and . != "")) | join("\n"))
              | . + {click: $app}
            end) + {interval: 10}'
      }
      emit || echo '{"text":"vpn?","icon":"net","color":"dim","interval":10}'
      mullvad status listen 2>/dev/null | while read -r _; do emit; done
    '';

    # Declarative daemon settings, merged into the persisted settings.json by
    # mergeSettings below. DNS content blocking = the six booleans under
    # tunnel_options.dns_options.default_options, and they only apply while
    # state = "default". "Custom lists" here are relay-location lists: the
    # daemon needs stable UUIDs, non-empty unique names, and one
    # { country = "xx"; } entry per location.
    mullvadFragment = pkgs.writeText "mullvad-settings-fragment.json" (builtins.toJSON {
      auto_connect = true;
      # Kill switch: no traffic outside the tunnel, even while disconnected
      # or with the daemon stopped. Re-asserted here so a GUI toggle, a reset
      # or any process on the 0766 management socket cannot leave it off
      # past the next daemon start.
      lockdown_mode = true;
      # LAN sharing stays on, declared: Moonlight and LAN Minecraft need
      # it. false closes 25565-25566 to the LAN.
      allow_lan = true;
      tunnel_options.dns_options = {
        state = "default";
        # Re-asserted to empty so a stale custom DNS server from the GUI is
        # not left advertised in the file while silently ignored in Default
        # state.
        custom_options.addresses = [];
        default_options = {
          block_ads = true;
          block_trackers = true;
          block_malware = true;
          block_adult_content = false;
          block_gambling = false;
          block_social_media = false;
        };
      };
      custom_lists.custom_lists = [
        {
          id = "00000000-0000-0000-0000-000000000001";
          name = "Europe";
          locations = [
            {country = "de";}
            {country = "fr";}
            {country = "nl";}
            {country = "se";}
            {country = "ch";}
            {country = "gb";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000002";
          name = "United States";
          locations = [
            {country = "us";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000003";
          name = "Canada";
          locations = [
            {country = "ca";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000004";
          name = "Asia";
          locations = [
            {country = "jp";}
            {country = "sg";}
            {country = "hk";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000005";
          name = "Oceania";
          locations = [
            {country = "au";}
            {country = "nz";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000006";
          name = "South America";
          locations = [
            {country = "br";}
            {country = "ar";}
            {country = "cl";}
          ];
        }
        {
          id = "00000000-0000-0000-0000-000000000007";
          name = "Africa";
          locations = [
            {country = "za";}
            {country = "ng";}
          ];
        }
      ];
    });

    # Merges the fragment into the persisted settings.json on every daemon
    # start. The daemon reads its settings only at startup (no file watching),
    # so ExecStartPre re-asserts these values on each start and restart, even
    # if the GUI rewrote the file while the daemon was running. jq's `*` merge
    # is key-wise for objects and replace-wholesale for arrays. jq and
    # coreutils are build-time dependencies of the script (referenced by store
    # path; the daemon unit's own PATH is otherwise minimal), so they are
    # always available here.
    mergeSettings = pkgs.writeShellScript "mullvad-merge-settings" ''
      set -euo pipefail
      export PATH=${pkgs.coreutils}/bin:${pkgs.jq}/bin:$PATH
      settings=/var/lib/mullvad-vpn/settings.json
      fragment=${mullvadFragment}
      tmp=$(mktemp)
      trap 'rm -f "$tmp"' EXIT
      # First boot: no settings.json yet, start from an empty object. A
      # corrupt existing file (the daemon tolerates it and re-saves defaults)
      # is treated the same way; `set -e` would otherwise kill the unit on
      # jq's parse error.
      if [[ -f "$settings" ]] && jq -e . "$settings" >/dev/null 2>&1; then
        existing=$(cat "$settings")
      else
        existing={}
      fi
      # auto_connect (and lockdown_mode, the same way) only once an account
      # is logged in. With no account the
      # daemon cannot build a tunnel, and auto_connect then leaves it in its
      # blocked state: a fresh install had no network at all (so no Flatpaks
      # either) until someone logged in to Mullvad. device.json holds the
      # string "logged_out" until then and an object after. Logging in takes
      # effect for auto_connect from the next daemon start.
      logged_in=false
      if jq -e 'type == "object"' /var/lib/mullvad-vpn/device.json >/dev/null 2>&1; then
        logged_in=true
      fi
      jq -s --argjson li "$logged_in" \
        'reduce .[] as $x ({}; . * $x) | .auto_connect = (.auto_connect and $li) | .lockdown_mode = (.lockdown_mode and $li)' \
        <(printf '%s' "$existing") "$fragment" > "$tmp"
      chown root:root "$tmp"
      chmod 0600 "$tmp"
      mv -f "$tmp" "$settings"
    '';
  in {
    # Requires the impermanence module (defines persistence.*): the settings
    # dir below is only persisted across reboots when it is active.
    # The GUI too (mullvad-vpn, Electron): app launcher entry, tray icon, and
    # what the yami widget opens. Its DNS/custom-list toggles are still
    # overwritten on the next daemon start, see below.
    services.mullvad-vpn = {
      enable = true;
      gui.enable = true;
      # setuid mullvad-exclude: any user (the guest) runs anything outside
      # the tunnel, around lockdown mode. Nothing here uses split tunnelling.
      enableExcludeWrapper = false;
    };
    # The management socket is 0766 by default: any user, the guest too,
    # could disconnect, turn lockdown mode off or log the account out.
    # Wheel only (the GUI and the yami widget run as this user).
    systemd.services."mullvad-daemon".environment.MULLVAD_MANAGEMENT_SOCKET_GROUP = "wheel";
    # DNS is Mullvad's (on its tunnel link). The router's from DHCP/RA, and
    # resolved's built-in public fallbacks, are servers queries could leak
    # to beside it (lan sharing lets the router's through lockdown).
    systemd.network.networks."99-ethernet-default-dhcp" = {
      dhcpV4Config.UseDNS = false;
      dhcpV6Config.UseDNS = false;
      ipv6AcceptRAConfig.UseDNS = false;
    };
    services.resolved.settings.Resolve.FallbackDNS = [];
    # The daemon writes account/device/settings state to MULLVAD_SETTINGS_DIR
    # (default /etc/mullvad-vpn), but /etc is tmpfs. Redirect it to a
    # root-owned dir persisted at system level so the account survives reboot.
    systemd.services."mullvad-daemon".environment.MULLVAD_SETTINGS_DIR = "/var/lib/mullvad-vpn";
    # Re-assert the declarative settings above before every daemon start (the
    # daemon only reads settings.json at startup). Caveats:
    # - custom_lists is replaced wholesale on every start, so lists created in
    #   the GUI are dropped; redeclare them here instead.
    # - All fragment-owned DNS settings are re-asserted on every start too:
    #   state, the six default_options booleans, and custom_options.addresses.
    #   GUI toggle changes are silently discarded, so edit them in the
    #   fragment, not the GUI.
    # - DNS blocking only applies while Mullvad DNS is active (state =
    #   "default", as enforced by the fragment).
    systemd.services."mullvad-daemon".serviceConfig.ExecStartPre = [mergeSettings];
    # No `mode` here on purpose: impermanence applies an entry's mode to the
    # backing dir (/persist/system/var/lib/mullvad-vpn) at creation with
    # mkdir --mode and chmods the ephemeral target to match, so it would be
    # visible through the bind mount. The default 0755 root:root is fine, and
    # mergeSettings writes settings.json 0600 (it holds the plaintext
    # account_number), so nothing is left world-readable.
    persistence.directories = [
      {directory = "/var/lib/mullvad-vpn";}
    ];

    persistence.data.directories = [
      ".config/Mullvad VPN"
    ];

    # Copies, not hjem's default symlinks: yami lists only regular files in
    # scripts/ (plugins.rs: DirEntry::metadata does not follow symlinks).
    hjem.users.${config.preferences.user.name}.files = lib.genAttrs (map (n: ".config/yami/scripts/${n}") ["mullvad" "mullvad-power" "mullvad-region"]) (_: {
      source = yamiWidget;
      type = "copy";
      permissions = "0755";
    });

    # The app as a tray popup: when focus leaves its window (a click on
    # another window or the desktop), close it, which hides it to the tray.
    # The app does this itself only on Windows and macOS
    # (installWindowsMenubarAppWindowHandlers skips Linux).
    # ponytail: a file picker the app opens (split tunnelling) takes focus
    # and closes it too; skip close while such a dialog is up if that bites.
    # upholds=, not wantedBy: a switch does not start new user units, this
    # starts it then too (and again if it ever stops), as with yami-shell.
    systemd.user.targets.graphical-session.upholds = ["mullvad-autohide.service"];
    systemd.user.services.mullvad-autohide = {
      description = "hide the Mullvad window when it loses focus";
      partOf = ["graphical-session.target"];
      after = ["graphical-session.target"];
      serviceConfig = {
        ExecStart = pkgs.writeShellScript "mullvad-autohide" ''
          niri=${pkgs.niri}/bin/niri
          # One line per event that matters: "m ID" (the Mullvad window),
          # "f ID|none" (focus moved), "c ID" (a window closed).
          $niri msg --json event-stream | ${pkgs.jq}/bin/jq --unbuffered -r '
            def win: (if .app_id == "mullvad-vpn" then "m \(.id)" else empty end),
                     (if .is_focused then "f \(.id)" else empty end);
            (.WindowsChanged.windows[]? | win),
            (.WindowOpenedOrChanged.window // empty | win),
            (.WindowFocusChanged // empty | "f \(.id // "none")"),
            (.WindowClosed // empty | "c \(.id)")' |
            {
              m="" prev=""
              while read -r kind id; do
                case $kind in
                  m) m=$id ;;
                  c) [ "$id" = "$m" ] && m= ;;
                  f)
                    if [ -n "$m" ] && [ "$prev" = "$m" ] && [ "$id" != "$m" ]; then
                      $niri msg action close-window --id "$m" || true
                    fi
                    prev=$id ;;
                esac
              done
            }
        '';
        Restart = "always";
        RestartSec = 2;
      };
    };
  };
}
