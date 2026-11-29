# Local overrides

Machine-local NixOS modules. Every `*.nix` here is imported (`nixos/core/ui-overrides.nix`); start from `template.nix.example`.

```bash
cp template.nix.example my-tweak.nix && git add -N my-tweak.nix   # new (flakes only see tracked files)
mv my-tweak.nix my-tweak.disabled                                 # disable (also the fix if it breaks the rebuild)
```
