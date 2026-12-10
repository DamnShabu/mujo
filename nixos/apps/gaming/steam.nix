{
  flake.nixosModules.steam = {
    config,
    lib,
    pkgs,
    ...
  }: let
    user = config.preferences.user.name;
  in {
    config = lib.mkIf config.mujo.features.gaming.enable {
      services.flatpak.packages = [
        "com.valvesoftware.Steam"
        # Host gamescope/MangoHud are invisible inside the sandbox; these are
        # what `gamescope -- %command%` and MANGOHUD=1 find there. The branch
        # tracks Steam's runtime (org.freedesktop.Platform).
        "org.freedesktop.Platform.VulkanLayer.gamescope//26.08"
        "org.freedesktop.Platform.VulkanLayer.MangoHud//26.08"
      ];

      # Amethyst Mod Manager's staging (catalog.json): its deployed mods are
      # symlinks into here. Granted whole, because Amethyst's own per-game
      # grant breaks on a ':' in the name ("Hollow Knight: Silksong" is cut
      # to "Hollow Knight", flatpak's mode separator) and re-asked every launch.
      services.flatpak.overrides."com.valvesoftware.Steam".Context.filesystems = ["~/Games/Amethyst"];

      # No org.freedesktop.Flatpak bus access (`flatpak-spawn --host`, a full
      # sandbox escape). The Context.talk-names line that tried to grant it was
      # never applied (bus names belong under "Session Bus Policy"), so the
      # Warframe launch option `flatpak-spawn --host wfhelper` never worked
      # either: start wfhelper on the host yourself.

      # hardware.steam-hardware's rules minus /dev/uinput: that one gave the
      # seat user (every Flatpak with devices=all) a virtual keyboard to type
      # into the session. It is a static node, so a later TAG-= cannot undo it.
      # Costs Steam Input's virtual devices (controller to keyboard/mouse);
      # controllers themselves (hidraw, input) still work.
      services.udev.packages = [
        (pkgs.runCommand "steam-devices-udev-rules-no-uinput" {} ''
          mkdir -p $out/lib/udev/rules.d
          for f in ${pkgs.steam-devices-udev-rules}/lib/udev/rules.d/*.rules; do
            grep -v 'KERNEL=="uinput"' "$f" > $out/lib/udev/rules.d/$(basename "$f")
          done
        '')
      ];

      # Flatpak isolates Steam into ~/.var/app/com.valvesoftware.Steam/.steam.
      # Host tools using the Steamworks SDK
      # locate the running client via ~/.steam/sdk64/steamclient.so and ~/.steam/steam.pipe.
      system.activationScripts.steamFlatpakCompat = lib.stringAfter ["users"] ''
        USER_HOME="${config.preferences.user.home}"
        STEAM_FLATPAK="$USER_HOME/.var/app/com.valvesoftware.Steam/.steam"
        # As the user, never root: the sandbox can write these directories, and
        # a symlink planted there made root's mkdir/chown follow it anywhere.
        ${pkgs.util-linux}/bin/runuser -u ${user} -- mkdir -p "$STEAM_FLATPAK"
        if [ -L "$USER_HOME/.steam" ]; then
          if [ ! -e "$USER_HOME/.steam" ]; then
            ln -sfn "$STEAM_FLATPAK" "$USER_HOME/.steam"
            chown -h ${user}:users "$USER_HOME/.steam"
          fi
        elif [ ! -e "$USER_HOME/.steam" ]; then
          ln -s "$STEAM_FLATPAK" "$USER_HOME/.steam"
          chown -h ${user}:users "$USER_HOME/.steam"
        fi
      '';
    };
  };
}
