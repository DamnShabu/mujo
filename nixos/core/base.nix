{
  flake.nixosModules.base = {lib, ...}: {
    options = {
      # Optional parts of hostCommon, all on by default (main); the generic
      # installer writes `false` for the ones declined into _machine.nix.
      mujo.features = lib.genAttrs ["gaming" "minecraft" "searxng" "agents" "discord"] (name: {
        enable = lib.mkEnableOption "the ${name} feature (nixos/README.md)" // {default = true;};
      });
      preferences = {
        user = {
          name = lib.mkOption {
            type = lib.types.str;
            description = ''
              The login name of the account (uid 1000). Interchangeable: it is
              only a label, so never build paths from it -- use `home`.

              Deliberately has no default. `nixos/core/user.nix` is the single
              place that resolves it, from the tracked `nixos/core/username`.
              If this ever fails to evaluate, the fix is to import
              `self.nixosModules.user`, not to reintroduce a default.
            '';
          };

          home = lib.mkOption {
            type = lib.types.str;
            default = "/home/user";
            description = ''
              The account's home, fixed so that renaming `name` keeps the same
              files: impermanence persists it as /persist/{userdata,usercache}<home>.
            '';
          };
        };

        locale = {
          timeZone = lib.mkOption {
            type = lib.types.str;
            default = "Europe/Berlin";
          };
          default = lib.mkOption {
            type = lib.types.str;
            default = "en_US.UTF-8";
          };
        };

        git = {
          userName = lib.mkOption {
            type = lib.types.str;
            default = "DamnShabu";
            description = "Default Git author name";
          };
          userEmail = lib.mkOption {
            type = lib.types.str;
            default = "69096212+DamnShabu@users.noreply.github.com";
            description = "Default Git author email";
          };
        };
      };

      persistence = {
        enable = lib.mkEnableOption "enable persistence";

        user = lib.mkOption {
          type = lib.types.str;
          description = ''
            The account whose home is bind-mounted out of /persist/userdata and
            /persist/usercache. No default for the same reason as
            `preferences.user.name`: `nixos/core/impermanence/impermanence.nix` sets it from
            that option, and a literal here would silently keep pointing at the
            old account when someone changes `nixos/core/username`.
          '';
        };

        directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        files = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        data.directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        data.files = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        cache.directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        cache.files = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };

        # data and cache live on the encrypted volume and appear only once the
        # lock screen unlocks it (nixos/security/data-lock/data-lock.nix). plain is the
        # little the session needs before that, unencrypted: the shell's look.
        plain.directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str lib.types.anything);
          default = [];
        };
      };
    };
  };
}
