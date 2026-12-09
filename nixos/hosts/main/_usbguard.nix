{
  config,
  lib,
  pkgs,
  ...
}: {
  # USB: what is plugged in at boot works as before (presentDevicePolicy);
  # a device plugged in later must be one of these, a plain USB stick or a
  # plain keyboard/mouse (HID only: always works, the lock screen included,
  # where no "Allow" can be clicked). Anything else (a USB network adapter,
  # a keyboard that is also something else) stays blocked, and a
  # notification offers "Allow" (until it is unplugged; usbguard-notify
  # below). To add one for good, copy its `usbguard list-devices` line here
  # as an allow rule.
  # ponytail: a keystroke injector is a plain keyboard and gets in too;
  # drop the 03 rule and allow your keyboards by id if that matters.
  # The rest by id, descriptor hash and interfaces (`usbguard generate-policy`,
  # 2026-11-23): a device copying an id still needs the same descriptors.
  # A firmware update changes a hash: the device is then blocked and
  # "Allow" offered; copy its new line from `usbguard list-devices`.
  # At boot too (apply-policy): "allow" there admitted anything plugged in
  # before power-on. Hubs, plain keyboards/mice and sticks match the class
  # rules, so the lock screen's keyboard never depends on a hash.
  services.usbguard = {
    enable = true;
    presentDevicePolicy = "apply-policy";
    insertedDevicePolicy = "apply-policy";
    implicitPolicyTarget = "block";
    # Bluetooth adapters (class e0) only when Bluetooth is on (generic installer).
    rules =
      lib.optionalString config.hardware.bluetooth.enable "allow with-interface match-all { e0:*:* }\n"
      + ''
        allow with-interface match-all { 09:*:* }
        allow with-interface match-all { 08:*:* }
        allow with-interface match-all { 03:*:* }
        allow id 0b05:19af hash "ivD4BdPa74ISz19OCKpiZy4RrkpyARqnN3oBXm49dnA=" with-interface equals { ff:ff:ff 03:00:00 }
        allow id 18d1:2d04 hash "k/0bjVNEqhJWz3M6XtKX+ORxzyxQVLxA//B178bp5IU=" with-interface equals { 02:02:01 0a:00:00 ff:42:01 }
        allow id 258a:010c hash "yIvq5btwk5v+JnBoa7s461MLETTMj0XpswdBh2bTTvY=" with-interface equals { 03:01:01 03:00:00 }
        allow id 046d:c54d hash "vop2YIu+6y+hSMF9Rin7dwrDDf5Png+KexFe0m4s7Y0=" with-interface equals { 03:01:02 03:01:01 03:00:00 }
        allow id 3554:fa09 hash "qrdhK54TwFaT/u6ozq2EsmXzLxu3sWNfFWtzuUdswpY=" with-interface equals { 03:01:01 03:01:02 }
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
        # Only the policy's verdict: an Insert always says "block" (the
        # state before the rules run), allowed sticks included.
        [ "''${USBGUARD_IPC_SIGNAL:-}" = Device.PolicyApplied ] &&
          [ "''${USBGUARD_DEVICE_TARGET_NEW:-}" = block ] || exit 0
        id=$USBGUARD_DEVICE_ID
        rule=$USBGUARD_DEVICE_RULE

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
      ExecStart = "${usbguard}/bin/usbguard watch --exec ${lib.getExe ask}";
      Restart = "always";
      RestartSec = 5;
    };
  };
}
