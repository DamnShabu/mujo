# installer/

Standalone single-input flake for the `mujo-install` TUI so `nix run` starts fast on a live USB instead of evaluating the main flake's full input graph. The script itself fetches the main repository in the background while the user answers prompts.

## Contents

| File | What it does |
| :--- | :--- |
| `flake.nix` | Defines `packages.x86_64-linux.default` and `apps.x86_64-linux.default` wrapping `nixos/hosts/generic/install.sh` with `disko`, `sbctl`, `jq`, `openssl`, `gitMinimal`, and `mkpasswd`. |
| `flake.lock` | Pins the single `nixpkgs` input revision used by the bootstrap installer. |

## Running

```bash
sudo nix --extra-experimental-features 'nix-command flakes' run --accept-flake-config 'github:DamnShabu/mujo?dir=installer'
```

## See also

- [Repository guide](../docs/repo-guide.md)
- [Development guide](../docs/development.md)
