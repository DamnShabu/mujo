# The unencrypted wallpaper copy for the lock and login screens, and starting the shell locked.
# Imported by data-lock.nix.
{
  config,
  pkgs,
  ...
}: let
  user = config.persistence.user;
in {
  # The wallpaper is in the data, so the lock screen, the guest and the
  # login screen of the next boot have only this unencrypted copy of it
  # (mujo-lock-at-start puts it back at the path yami's config names, and
  # yami recolours and publishes the login screen's look from it). Kept in
  # step with every wallpaper change, not just each unlock: a stale copy
  # gave them the old wallpaper and the palette yami drew from it.
  systemd.user.paths.mujo-lock-wallpaper = {
    wantedBy = ["default.target"];
    unitConfig.ConditionUser = user;
    pathConfig.PathChanged = "%h/.config/yami/shell.json";
  };
  systemd.user.services.mujo-lock-wallpaper = {
    description = "keep the unencrypted copy of the wallpaper current";
    unitConfig = {
      ConditionUser = user;
      # the home's wallpaper is the copy itself then
      ConditionPathExists = "!/run/mujo/data-locked";
    };
    path = [pkgs.jq pkgs.diffutils pkgs.file];
    serviceConfig.Type = "oneshot";
    # shell.json is unencrypted and writable before the unlock (a guest,
    # the SSD offline): pointed at any file in the data, this copied it to
    # plain disk. Only an image under ~/Pictures is copied.
    # ponytail: an image elsewhere in ~/Pictures can still be pointed at;
    # a separate guest account removes the writer.
    script = ''
      wall=$(jq -r '.wallpaper // empty' ~/.config/yami/shell.json)
      copy=~/.local/state/yami/lock-wallpaper
      wall=$(realpath -e -- "$wall" 2>/dev/null) || exit 0
      case $wall in "$HOME"/Pictures/*) ;; *) exit 0 ;; esac
      case $(file -b --mime-type -- "$wall") in image/*) ;; *) exit 0 ;; esac
      cmp -s "$wall" "$copy" && exit 0
      cp -f "$wall" "$copy.new"
      mv -f "$copy.new" "$copy"
    '';
  };

  # Locked from the first frame: yami locks at start when this file is
  # there (its crash recovery). And its wallpaper, from the copy above, at
  # the path its config names, in the still-empty home.
  systemd.user.services.mujo-lock-at-start = {
    description = "start the shell locked while the data is encrypted";
    wantedBy = ["niri.service"];
    before = ["niri.service"];
    unitConfig = {
      ConditionUser = user;
      ConditionPathExists = "/run/mujo/data-locked";
    };
    path = [pkgs.jq];
    serviceConfig.Type = "oneshot";
    script = ''
      : > "$XDG_RUNTIME_DIR/yami-locked"
      wall=$(jq -r '.wallpaper // empty' ~/.config/yami/shell.json 2>/dev/null || true)
      copy=~/.local/state/yami/lock-wallpaper
      case $wall in
        "$HOME"/*)
          if [ -f "$copy" ] && [ ! -e "$wall" ]; then
            mkdir -p "$(dirname "$wall")"
            cp "$copy" "$wall"
          fi
          ;;
      esac
    '';
  };
}
