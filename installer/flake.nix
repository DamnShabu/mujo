# The installer on its own, so `nix run` starts fast: one input (nixpkgs, pinned
# to the main flake's revision) instead of the main flake's dozen, and only the
# tools a live USB lacks. The main repo is fetched by the script itself, in the
# background, while the questions are answered (nixos/hosts/generic/install.sh).
#
#   sudo nix --extra-experimental-features 'nix-command flakes' \
#     run --accept-flake-config 'github:DamnShabu/mujo?dir=installer'
{
  description = "mujō installer";

  nixConfig = {
    extra-substituters = ["https://mujo-cache.cachix.org"];
    extra-trusted-public-keys = ["mujo-cache.cachix.org-1:pvCCwbg/5/Q9rk21HuDABa+X+jApd/4Rm47f74MJvhs="];
  };

  inputs.nixpkgs.url = "github:nixos/nixpkgs/0bb8272318b4ca41bf0edc6224df3e3e3046b70d";

  outputs = {nixpkgs, ...}: let
    pkgs = nixpkgs.legacyPackages.x86_64-linux;
    install = pkgs.writeShellApplication {
      name = "mujo-install";
      # bash, curl, gawk, util-linux, cryptsetup, lvm2 and nixos-install come
      # with the live USB; these don't.
      runtimeInputs = with pkgs; [disko sbctl jq openssl gitMinimal mkpasswd];
      runtimeEnv.MUJO_CONSOLE_FONT = "${pkgs.terminus_font}/share/consolefonts/ter-v16b.psf.gz";
      text = builtins.readFile ../nixos/hosts/generic/install.sh;
    };
  in {
    packages.x86_64-linux.default = install;
    apps.x86_64-linux.default = {
      type = "app";
      program = "${install}/bin/mujo-install";
    };
  };
}
