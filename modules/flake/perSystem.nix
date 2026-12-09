{
  inputs,
  self,
  ...
}: {
  imports = [
    inputs.wrapper-modules.flakeModules.wrappers
  ];

  config = {
    systems = [
      "aarch64-linux"
      "x86_64-linux"
    ];

    perSystem = {
      pkgs,
      system,
      ...
    }: let
      unstable = import inputs.unstable {
        inherit system;
        config.allowUnfree = true;
      };
    in {
      # `formatter` (`nix fmt`) is treefmt, from modules/flake/dev.nix.

      # Prune monorepo siblings (gondolin, discord, elanor, react, esbuild, …)
      # from pi-coding-agent's hoisted node_modules; keeps only pi-coding-agent's
      # own runtime dependency closure (bundle requires + jiti extension aliases).
      # shortcut: explicit keep list for pi-coding-agent 1.5.2, re-check on pi updates.
      packages.pi-coding-agent = let
        src = unstable.pi-coding-agent;
        keep = [
          "@anthropic-ai/sdk"
          "@aws-sdk/client-bedrock-runtime"
          "@aws-sdk/core"
          "@aws-sdk/credential-provider-env"
          "@aws-sdk/credential-provider-http"
          "@aws-sdk/credential-provider-ini"
          "@aws-sdk/credential-provider-login"
          "@aws-sdk/credential-provider-node"
          "@aws-sdk/credential-provider-process"
          "@aws-sdk/credential-provider-sso"
          "@aws-sdk/credential-provider-web-identity"
          "@aws-sdk/eventstream-handler-node"
          "@aws-sdk/middleware-eventstream"
          "@aws-sdk/middleware-websocket"
          "@aws-sdk/nested-clients"
          "@aws-sdk/signature-v4-multi-region"
          "@aws-sdk/token-providers"
          "@aws-sdk/types"
          "@aws-sdk/xml-builder"
          "@aws/lambda-invoke-store"
          "@babel/runtime"
          "@earendil-works/pi-agent-core"
          "@earendil-works/pi-ai"
          "@earendil-works/pi-codemode"
          "@earendil-works/pi-mcp"
          "@earendil-works/pi-schema"
          "@earendil-works/pi-telemetry"
          "@earendil-works/pi-tui"
          "@google/genai"
          "@isaacs/nonrecursive-glob-match"
          "@protobufjs/aspromise"
          "@protobufjs/base64"
          "@protobufjs/codegen"
          "@protobufjs/eventemitter"
          "@protobufjs/fetch"
          "@protobufjs/float"
          "@protobufjs/path"
          "@protobufjs/pool"
          "@protobufjs/utf8"
          "@silvia-odwyer/photon-node"
          "@smithy/core"
          "@smithy/credential-provider-imds"
          "@smithy/fetch-http-handler"
          "@smithy/node-http-handler"
          "@smithy/signature-v4"
          "@smithy/types"
          "@stablelib/base64"
          "@types/node"
          "agent-base"
          "balanced-match"
          "base64-js"
          "bignumber.js"
          "bowser"
          "brace-expansion"
          "buffer-equal-constant-time"
          "chalk"
          "cross-spawn"
          "data-uri-to-buffer"
          "debug"
          "diff"
          "ecdsa-sig-formatter"
          "extend"
          "fast-sha256"
          "fetch-blob"
          "formdata-polyfill"
          "gaxios"
          "gcp-metadata"
          "get-east-asian-width"
          "google-auth-library"
          "google-logging-utils"
          "graceful-fs"
          "highlight.js"
          "hosted-git-info"
          "http-proxy-agent"
          "https-proxy-agent"
          "ignore"
          "isexe"
          "jiti"
          "json-bigint"
          "json-schema-to-ts"
          "jwa"
          "jws"
          "long"
          "lovely-mermaid"
          "lru-cache"
          "marked"
          "marked-cjk-friendly"
          "minimatch"
          "ms"
          "node-domexception"
          "node-fetch"
          "p-retry"
          "partial-json"
          "path-key"
          "proper-lockfile"
          "protobufjs"
          "proxy-agent-negotiate"
          "quickjs-wasi"
          "retry"
          "safe-buffer"
          "semver"
          "shebang-command"
          "shebang-regex"
          "signal-exit"
          "standardwebhooks"
          "ts-algebra"
          "tslib"
          "typebox"
          "undici"
          "undici-types"
          "web-streams-polyfill"
          "which"
          "ws"
          "yaml"
          "zod"
        ];
      in
        pkgs.runCommand "pi-coding-agent-${src.version}" {} ''
          cp -a ${src} $out
          chmod -R u+w $out
          for f in $out/bin/pi $out/bin/.pi-wrapped; do
            substituteInPlace "$f" --replace-fail "${src}" "$out"
          done
          nm="$out/lib/node_modules/pi-monorepo/node_modules"
          keep_file="$TMPDIR/keep"
          printf '%s\n' ${pkgs.lib.escapeShellArgs keep} > "$keep_file"
          for entry in "$nm"/* "$nm"/.[!.]*; do
            [ -e "$entry" ] || continue
            name="''${entry#"$nm"/}"
            case "$name" in
              @*)
                for sub in "$entry"/*; do
                  [ -e "$sub" ] || continue
                  subname="''${sub#"$nm"/}"
                  if ! grep -Fxq "$subname" "$keep_file"; then
                    rm -rf "$sub"
                  fi
                done
                rmdir "$entry" 2>/dev/null || true
                ;;
              *)
                if ! grep -Fxq "$name" "$keep_file"; then
                  rm -rf "$entry"
                fi
                ;;
            esac
          done
        '';

      # nvd.nist.gov stalls mid-download for >10 s (behind Mullvad, 2026-11),
      # and vulnix gives every feed a hard 10 s read timeout, so it never
      # gets past the 2021 feed.
      packages.vulnix = pkgs.vulnix.overridePythonAttrs (o: {
        postPatch =
          (o.postPatch or "")
          + ''
            substituteInPlace src/vulnix/nvd.py --replace-fail "timeout=10" "timeout=300"
          '';
      });

      # git 2.56.0 runs code from a hostile repo cloned with
      # --recurse-submodules (CVE-2026-111760) and overflows in merge
      # (CVE-2026-105437). Only the git on PATH: an overlay would rebuild
      # everything that builds with git.
      # ponytail: drop once nixpkgs' git is >= 2.56.1 (nixpkgs PR 586339).
      packages.git = let
        gitNoDoc = pkgs.git.override {withManual = false;};
      in
        if pkgs.lib.versionAtLeast pkgs.git.version "2.56.1"
        then gitNoDoc
        else
          gitNoDoc.overrideAttrs (_: rec {
            version = "2.56.1";
            src = pkgs.fetchurl {
              url = "https://www.kernel.org/pub/software/scm/git/git-${version}.tar.xz";
              sha256 = "0zv09b9mqx2h7i3h05i8fvd8jfb455skwdj0qvhx56sb4s4vzc7h";
            };
          });

      # The wrappers' mpv (perSystem pkgs, not the host overlays): without
      # YouTube support so yt-dlp (and deno) stay out of the closure.
      packages.mpv = pkgs.mpv.override {youtubeSupport = false;};

      # monocraft ships plain, no-ligature and nerd-patched .ttc files that all
      # claim the family "Monocraft"; keep only the nerd one so the family
      # always resolves to the variant with icon glyphs.
      packages.monocraft-nerd = pkgs.runCommand "monocraft-nerd-${pkgs.monocraft.version}" {} ''
        install -Dm444 ${pkgs.monocraft}/share/fonts/truetype/*-nerd-fonts-patched.ttc \
          $out/share/fonts/truetype/Monocraft-nerd-fonts-patched.ttc
      '';

      # The script refuses anything but x86_64 itself (preflight).
      # What a stock NixOS live USB lacks for install.sh when it runs as a plain
      # script (installer/flake.nix); it fetches this in the background.
      packages.install-tools = pkgs.buildEnv {
        name = "mujo-install-tools";
        paths = with pkgs; [inputs.disko.packages.${system}.disko sbctl jq openssl gitMinimal mkpasswd];
      };

      packages.install = pkgs.writeShellApplication {
        name = "mujo-install";
        runtimeInputs = with pkgs; [
          inputs.disko.packages.${system}.disko
          nixos-install-tools
          jq
          mkpasswd
          git
          util-linux
          coreutils
          gnugrep
          gawk
          cryptsetup
          lvm2
          sbctl
          openssl
          curl
          kbd
        ];
        runtimeEnv = {
          MUJO_FLAKE = "${self}";
          MUJO_CONSOLE_FONT = "${pkgs.terminus_font}/share/consolefonts/ter-v16b.psf.gz";
          MUJO_BG = self.theme.base00;
          MUJO_MUTED = self.theme.base03;
          MUJO_DIM = self.theme.base04;
          MUJO_FG = self.theme.base05;
          MUJO_RED = self.theme.base08;
          MUJO_YELLOW = self.theme.base0A;
          MUJO_GREEN = self.theme.base0B;
          MUJO_CYAN = self.theme.base0C;
          MUJO_ACCENT = self.theme.base0D;
        };
        meta.mainProgram = "mujo-install";
        text = builtins.readFile ../../nixos/hosts/generic/install.sh;
      };

      apps = pkgs.lib.optionalAttrs (system == "x86_64-linux") {
        cache-push = {
          type = "app";
          program = pkgs.lib.getExe (pkgs.writeShellApplication {
            name = "mujo-cache-push";
            runtimeInputs = [pkgs.cachix];
            text = ''
              flake="''${1:-.}"
              # installer/ reads ../nixos/...: as a git flake, not a path: one
              if [ -d "$flake/.git" ]; then
                installer="git+file://$(realpath "$flake")?dir=installer"
              else
                installer="$flake?dir=installer"
              fi
              nix build --no-link --print-out-paths \
                "$flake#nixosConfigurations.generic.config.system.build.toplevel" \
                "$flake#packages.x86_64-linux.install" \
                "$flake#packages.x86_64-linux.install-tools" \
                "$installer" |
                cachix push mujo-cache
            '';
          });
        };
      };
    };
  };
}
