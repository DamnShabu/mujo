{...}: {
  flake.nixosModules.mullvad = {
    config,
    lib,
    pkgs,
    ...
  }: let
    # Login prompt helper (`foot` + `mullvad account login`) invoked by the
    # native `mullvad` yami bar module's popup (`~/.config/yami/scripts/mullvad login`)
    # when no account is logged in. Status, controls, and location switching
    # live natively in yami (`yami-mullvad.patch`).
    mullvadLogin = pkgs.writeShellScript "yami-mullvad" ''
      PATH=${pkgs.mullvad}/bin:${pkgs.coreutils}/bin:$PATH
      case $1 in
        login)
          exec foot --app-id=mullvad-popup -W 48x8 -T "Mullvad login" "$0" login-ui ;;
        login-ui)
          trap 'stty echo 2>/dev/null || true' EXIT
          printf 'Mullvad account number: '
          stty -echo
          IFS= read -r acct || exit 1
          stty echo
          printf '\n'
          acct=''${acct//[[:space:]]/}
          [ -z "$acct" ] && exit 0
          # Pass via stdin (unwrap_or_from_stdin) so argv/ps never sees the account number.
          if printf '%s\n' "$acct" | mullvad account login; then
            mullvad auto-connect set on >/dev/null 2>&1 || true
            mullvad lockdown-mode set on >/dev/null 2>&1 || true
            mullvad connect >/dev/null 2>&1 || true
          else
            printf '\nPress Enter to close...'
            IFS= read -r _ || true
            exit 1
          fi
          exit 0 ;;
      esac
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
    # On by default; the generic installer can turn it off (_machine.nix).
    config = lib.mkMerge [
      {services.mullvad-vpn.enable = lib.mkDefault true;}
      (lib.mkIf config.services.mullvad-vpn.enable {
        # Requires the impermanence module (defines persistence.*): the settings
        # dir below is only persisted across reboots when it is active.
        # Daemon + CLI only (no Electron GUI); the native `mullvad` yami bar
        # module handles status and controls, calling mullvadLogin below when
        # logged out.
        services.mullvad-vpn = {
          package = pkgs.mullvad;
          # setuid mullvad-exclude: any user (the guest) runs anything outside
          # the tunnel, around lockdown mode. Nothing here uses split tunnelling.
          enableExcludeWrapper = false;
          enableEarlyBootBlocking = true;
        };
        # The management socket is 0766 by default: any user, the guest too,
        # could disconnect, turn lockdown mode off or log the account out.
        # Wheel only (the GUI and the yami widget run as this user).
        systemd.services."mullvad-daemon".environment.MULLVAD_MANAGEMENT_SOCKET_GROUP = "wheel";
        # DNS is Mullvad's (on its tunnel link). The router's from DHCP/RA, and
        # resolved's built-in public fallbacks, are servers queries could leak
        # to beside it (lan sharing lets the router's through lockdown).
        systemd.network.networks =
          lib.genAttrs ["99-ethernet-default-dhcp" "99-wireless-client-dhcp"]
          (_: {
            dhcpV4Config.UseDNS = false;
            dhcpV6Config.UseDNS = false;
            ipv6AcceptRAConfig.UseDNS = false;
          });
        services.resolved.settings.Resolve = {
          FallbackDNS = [];
          # Mullvad's DNS blocker (100.64.0.7) sinks blocked domains unsigned, failing DNSSEC.
          DNSSEC = "no";
        };
        # The daemon writes account/device/settings state to MULLVAD_SETTINGS_DIR
        # (default /etc/mullvad-vpn), but /etc is tmpfs. Redirect it to a
        # root-owned dir persisted at system level so the account survives reboot.
        systemd.services."mullvad-daemon".environment.MULLVAD_SETTINGS_DIR = "/var/lib/mullvad-vpn";
        systemd.services."mullvad-early-boot-blocking".environment.MULLVAD_SETTINGS_DIR = "/var/lib/mullvad-vpn";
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
          {directory = "/var/cache/mullvad-vpn";}
        ];

        # Login prompt helper called by yami's native `mullvad` popup when logged out.
        hjem.users.${config.preferences.user.name}.files.".config/yami/scripts/mullvad" = {
          source = mullvadLogin;
          type = "copy";
          permissions = "0755";
        };
      })
    ];
  };
}
