# Local overrides

Drop-in NixOS modules for machine-specific tweaks, kept out of the main module tree. Each override is an ordinary NixOS module — start from `template.nix.example`.

## How it works

- `nixos/core/ui-overrides.nix` imports every `*.nix` here at rebuild time.
- Disabling renames `*.nix` → `*.disabled`, so the loader stops matching it.
- A broken override fails the rebuild — disable it to recover.
- **A flake only sees git-tracked files**, so `git add` (or `git add -N`) a new override before rebuilding.

## Manage

```bash
cp nixos/overrides/template.nix.example nixos/overrides/my-tweak.nix && git add -N nixos/overrides/my-tweak.nix
mv nixos/overrides/my-tweak.nix nixos/overrides/my-tweak.disabled   # disable
mv nixos/overrides/my-tweak.disabled nixos/overrides/my-tweak.nix   # enable
```

Changes apply on the next rebuild.
