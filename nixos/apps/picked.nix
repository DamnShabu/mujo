{
  # Apps picked in the welcome wizard. catalog.json lists what it offers (the
  # wizard reads it too); picked.json is the ids it wrote. `included` entries
  # are installed by their own modules and only shown, never installed here.
  flake.nixosModules.picked = {
    lib,
    pkgs,
    ...
  }: let
    catalog = lib.importJSON ./catalog.json;
    picked = map (id: catalog.${id}) (lib.importJSON ./picked.json);
  in {
    environment.systemPackages = map (a: lib.getAttrFromPath (lib.splitString "." a.nix) pkgs) (lib.filter (a: a ? nix) picked);
    services.flatpak.packages = map (a: a.flatpak) (lib.filter (a: a ? flatpak) picked);
    # Flatpak data is already persisted as a whole (~/.var/app, general.nix).
    persistence.data.directories = lib.concatMap (a: a.persist or []) picked;
  };
}
