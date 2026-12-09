{inputs, ...}: {
  flake.nixosModules.hjem = {
    config,
    pkgs,
    ...
  }: let
    user = config.preferences.user.name;
    gitName = config.preferences.git.userName;
    gitEmail = config.preferences.git.userEmail;

    gitconfig = pkgs.writeText "gitconfig" ''
      [user]
        name = ${gitName}
        email = ${gitEmail}

      [init]
        defaultBranch = main

      [pull]
        rebase = true

      [push]
        autoSetupRemote = true

      [rebase]
        autoStash = true

      [merge]
        conflictstyle = zdiff3

      [diff]
        algorithm = histogram
        colorMoved = plain
        mnemonicPrefix = true
        renames = true

      [fetch]
        prune = true
        pruneTags = true
        all = true

      [core]
        autocrlf = input

      # No [safe] directory = *: it switched off git's owner check, so a
      # repo the guest (uid 1001) leaves in /tmp could run its
      # core.fsmonitor/hooks as this user the moment a prompt ran git there.

      [include]
        path = ~/.gitconfig.local
    '';

    gpgconf = pkgs.writeText "gpg.conf" ''
      no-emit-version
      no-comments
      throw-keyids
      keyid-format 0xlong
    '';
  in {
    imports = [
      inputs.hjem.nixosModules.default
    ];

    config = {
      persistence.data = {
        directories = [
          {
            directory = ".gnupg";
            mode = "0700";
          }
        ];
        files = [
          ".gitconfig.local"
        ];
      };

      programs.ssh.extraConfig = ''
        Host *
          VisualHostKey yes
          KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,curve25519-sha256
          HashKnownHosts yes
      '';

      environment.systemPackages = with pkgs; [
        mat2
        exiftool
      ];

      hjem = {
        users."${user}" = {
          enable = true;
          directory = config.preferences.user.home;
          user = "${user}";

          files = {
            ".gitconfig".source = gitconfig;
            ".gnupg/gpg.conf".source = gpgconf;
          };
        };

        clobberByDefault = true;
      };
    };
  };
}
