# Local overrides

Local overrides let you add machine-specific NixOS tweaks without modifying tracked host modules. Every active override file in this directory is imported automatically on rebuild.

## At a glance

- **Auto-imported:** Any `*.nix` file in this directory is loaded automatically.
- **Git-tracked:** Nix flakes ignore untracked files, so stage new overrides before rebuilding.
- **Easy rollback:** Rename a broken override to `*.disabled` to exclude it from the next build.

## Adding or disabling an override

1. Copy the starter template to a new `.nix` file and stage it with git so the flake sees it:

   ```bash
   cp template.nix.example my-tweak.nix && git add -N my-tweak.nix
   ```

2. Edit `my-tweak.nix` with your local NixOS options and rebuild.
3. To disable an override (including if it breaks a rebuild), rename it to `.disabled`:

   ```bash
   mv my-tweak.nix my-tweak.disabled
   ```

## Reference

- Override loader: `nixos/core/ui-overrides.nix`
- Starter template: `nixos/overrides/template.nix.example`
