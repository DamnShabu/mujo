{
  flake.nixosModules.steam = {
    config,
    lib,
    ...
  }: let
    user = config.preferences.user.name;
  in {
    services.flatpak.packages = [
      "com.valvesoftware.Steam"
      # Host gamescope/MangoHud are invisible inside the sandbox; these are
      # what `gamescope -- %command%` and MANGOHUD=1 find there. The branch
      # tracks Steam's runtime (org.freedesktop.Platform).
      "org.freedesktop.Platform.VulkanLayer.gamescope//26.08"
      "org.freedesktop.Platform.VulkanLayer.MangoHud//26.08"
    ];

    # Lets launch options escape to the host with `flatpak-spawn --host`;
    # WFHelper has to run there (see gaming.nix). This is a full sandbox
    # escape for Steam. Warframe's launch options:
    #   flatpak-spawn --host /run/current-system/sw/bin/wfhelper & %command%
    services.flatpak.overrides."com.valvesoftware.Steam".Context.talk-names = ["org.freedesktop.Flatpak"];

    hardware.steam-hardware.enable = true;

    # Flatpak isolates Steam into ~/.var/app/com.valvesoftware.Steam/.steam.
    # Host tools using the Steamworks SDK
    # locate the running client via ~/.steam/sdk64/steamclient.so and ~/.steam/steam.pipe.
    system.activationScripts.steamFlatpakCompat = lib.stringAfter ["users"] ''
      USER_HOME="${config.preferences.user.home}"
      STEAM_FLATPAK="$USER_HOME/.var/app/com.valvesoftware.Steam/.steam"
      mkdir -p "$STEAM_FLATPAK"
      # Only the directories mkdir may just have created. This was `chown -R`
      # over all of ~/.var/app, i.e. every Flatpak's data including the Steam
      # library, walked on every boot and every rebuild.
      chown ${user}:users "$USER_HOME/.var" "$USER_HOME/.var/app" \
        "$USER_HOME/.var/app/com.valvesoftware.Steam" "$STEAM_FLATPAK"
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
}
