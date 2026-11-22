{
  config,
  lib,
  pkgs,
  ...
}: {
  # USB: what is plugged in at boot works as before (presentDevicePolicy);
  # a device plugged in later must be one of these, or a plain USB stick.
  # Anything else (a keystroke injector at the lock screen, a USB network
  # adapter) stays blocked, and a notification offers "Allow" (until it is
  # unplugged; usbguard-notify below). To add one for good, copy its
  # `usbguard list-devices` line here as an allow rule.
  # ponytail: vendor:product ids, which a malicious device can copy; add
  # `hash "..."` from `usbguard generate-policy` if that matters.
  services.usbguard = {
    enable = true;
    presentDevicePolicy = "allow";
    insertedDevicePolicy = "apply-policy";
    implicitPolicyTarget = "block";
    rules = ''
      allow with-interface equals { 09:*:* }
      allow with-interface equals { 08:*:* }
      allow id 258a:010c
      allow id 046d:c54d
      allow id 3554:fa09
      allow id 352f:0008
      allow id 0b05:19af
      allow id 18d1:2d04
    '';
  };

  # The session may watch devices and allow/block them, nothing more: no
  # policy or parameter changes (ImplicitPolicyTarget=allow would switch
  # USBGuard off). By uid, so the guest (1001) gets nothing. The daemon reads
  # these files only at start; this preStart change restarts it on a switch.
  systemd.services.usbguard.preStart = lib.mkAfter ''
    printf 'Devices=listen,modify\n' > /var/lib/usbguard/IPCAccessControl.d/${toString config.users.users.${config.preferences.user.name}.uid}
  '';

  # A blocked device -> a notification with "Allow". The text says what the
  # device acts as, and warns when it can type: a keystroke injector looks
  # like any keyboard, so "Allow" is for one you just plugged in yourself.
  systemd.user.services.usbguard-notify = let
    usbguard = config.services.usbguard.package;
    ask = pkgs.writeShellApplication {
      name = "usbguard-ask";
      runtimeInputs = [usbguard pkgs.libnotify pkgs.gnugrep pkgs.gnused pkgs.coreutils];
      text = ''
        case "''${USBGUARD_IPC_SIGNAL:-}" in
          Device.PresenceChanged)
            [ "$USBGUARD_DEVICE_EVENT" = Insert ] && [ "$USBGUARD_DEVICE_TARGET" = block ] || exit 0 ;;
          Device.PolicyApplied)
            [ "$USBGUARD_DEVICE_TARGET_NEW" = block ] || exit 0 ;;
          *) exit 0 ;;
        esac
        id=$USBGUARD_DEVICE_ID
        rule=$USBGUARD_DEVICE_RULE
        # both signals can come for one insert: ask once
        mkdir -p "$XDG_RUNTIME_DIR/usbguard-asked"
        mkdir "$XDG_RUNTIME_DIR/usbguard-asked/$id" 2>/dev/null || exit 0

        esc() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
        vidpid=$(grep -o ' id [0-9a-f]\{4\}:[0-9a-f]\{4\}' <<<" $rule" | head -1 | cut -d' ' -f3)
        name=$(sed -n 's/.* name "\([^"]*\)".*/\1/p' <<<"$rule" | esc)
        kinds=""
        typing=0
        while read -r c; do
          case $c in
            01) k=audio ;;
            02 | 0a) k="modem/network" ;;
            03) k="keyboard/mouse"; typing=1 ;;
            06) k="camera/scanner" ;;
            07) k=printer ;;
            08) k=storage ;;
            09) k=hub ;;
            0e) k=webcam ;;
            e0) k="wireless/bluetooth" ;;
            ff) k="vendor-specific" ;;
            *) k="class $c" ;;
          esac
          kinds="''${kinds:+$kinds, }$k"
        done < <(sed -n 's/.*with-interface \({[^}]*}\|[^ ]*\).*/\1/p' <<<"$rule" |
          grep -o '[0-9a-f]\{2\}:[0-9a-f*]\{2\}:[0-9a-f*]\{2\}' | cut -c1-2 | sort -u)
        body="''${name:-Unknown device} ($vidpid)
        Acts as: ''${kinds:-unknown}"
        if [ "$typing" = 1 ]; then
          body="$body
        <b>It can type.</b> Allow it only if you just plugged in a keyboard or mouse yourself."
        fi
        answer=$(notify-send --app-name=USBGuard --urgency=critical --icon=drive-removable-media \
          --action=allow=Allow --action=keep="Keep blocked" --wait "USB device blocked" "$body" || true)
        if [ "$answer" = allow ]; then
          usbguard allow-device "$id"
        fi
      '';
    };
  in {
    description = "offer to allow USB devices USBGuard blocked";
    wantedBy = ["graphical-session.target"];
    partOf = ["graphical-session.target"];
    after = ["graphical-session.target"];
    unitConfig.ConditionUser = config.preferences.user.name;
    serviceConfig = {
      # device ids restart from 1 with the daemon
      ExecStartPre = "${pkgs.coreutils}/bin/rm -rf %t/usbguard-asked";
      ExecStart = "${usbguard}/bin/usbguard watch --exec ${lib.getExe ask}";
      Restart = "always";
      RestartSec = 5;
    };
  };
}
