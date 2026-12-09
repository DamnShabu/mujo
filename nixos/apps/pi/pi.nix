{
  self,
  inputs,
  ...
}: {
  flake.nixosModules.pi = {
    config,
    lib,
    pkgs,
    utils,
    ...
  }: let
    home = config.preferences.user.home;
    cfgSrc = inputs.pi-config;
    subagents = inputs.pi-interactive-subagents;
    learn = inputs.pi-learn;
    ponytail = inputs.ponytail;

    nodeModules = dir:
      pkgs.importNpmLock.buildNodeModules {
        npmRoot = dir;
        inherit (pkgs) nodejs;
      };

    # pdf-reader's python, realised on first use (not in the closure, -85 MiB),
    # from the locked nixpkgs. PyMuPDF builds mupdf with OCR, which drags in
    # tesseract's data for every language (~1 GB); English only.
    pdfPython = pkgs.writeShellScript "pdf-python" ''
      exec nix shell --expr '
        let pkgs = (builtins.getFlake "github:NixOS/nixpkgs/${inputs.nixpkgs.rev}").legacyPackages.${pkgs.stdenv.hostPlatform.system};
        in pkgs.python3.withPackages (p: [(p.pymupdf.override {
          mupdf = pkgs.mupdf.override {tesseract = pkgs.tesseract.override {enableLanguages = ["eng"];};};
        })])' -c python3 "$@"
    '';

    # pi-code-render (npm): fenced code blocks in replies as themed cards with
    # a [COPY] button, instead of pi's literal ``` fences. It patches pi's
    # Markdown renderer and checks itself at start: if a pi update breaks
    # the patch it falls back to plain rendering with a warning.
    codeRender = pkgs.fetchzip {
      url = "https://registry.npmjs.org/pi-code-render/-/pi-code-render-0.1.10.tgz";
      hash = "sha256-HyP54uApFMGajPVOQ8sT3v9Os1Y1nzY7YHrUlyxHdRg=";
    };

    # The preset (github:amosblomqvist/pi-config, active parts only) plus
    # pi-interactive-subagents and the learn system, laid out as pi's agent
    # dir. Replaces `npm:pi-subagents` and every hand-installed skill.
    preset = pkgs.runCommand "pi-agent-preset" {nativeBuildInputs = [pkgs.nodejs];} ''
      mkdir -p $out/extensions $out/skills $out/agents
      cd $out/extensions

      cp -r ${subagents} interactive-subagents
      for e in prompt-snippets web-search bash-guard web-fetch browser; do
        cp -r ${cfgSrc}/extensions/$e .
      done
      cp ${codeRender}/extensions/pi-code-render.ts .
      # learn's ask-user-question replaces pi-config's: popups serialize
      # through one UI lock only when they share an implementation.
      cp ${learn}/extensions/{ask-user-question,md-log,quiz}.ts .
      cp -r ${learn}/extensions/visual-tools .
      chmod -R u+w .
      # Subagents split herdr panes when pi runs inside herdr (tmux otherwise).
      patch -d interactive-subagents -p1 < ${./pi-subagents-herdr.patch}

      # Minimal look: no full-width colored boxes. Tool rows and subagent
      # messages get a thin status bar in the gutter instead (pi-minimal-ui.ts),
      # the subagent widget loses its blue frame, code cards go neutral grey
      # with a quiet "copy" label, and quiz/question dialogs use muted rules.
      cp ${./pi-minimal-ui.ts} minimal-ui.ts
      patch -d interactive-subagents -p1 < ${./pi-subagents-minimal.patch}
      substituteInPlace pi-code-render.ts \
        --replace-fail 'const CARD_BG = "toolSuccessBg" as const;' 'const CARD_BG = "toolPendingBg" as const;' \
        --replace-fail 'const COPY_LABEL = "[COPY]";' 'const COPY_LABEL = "copy";' \
        --replace-fail '(value) => theme.fg("accent", value),' '(value) => theme.fg("dim", value),'
      for f in quiz.ts ask-user-question.ts; do
        substituteInPlace $f \
          --replace-fail 'theme.fg("accent", "─".repeat(width))' 'theme.fg("borderMuted", "─".repeat(width))' \
          --replace-fail 'borderColor: (s) => theme.fg("accent", s)' 'borderColor: (s) => theme.fg("borderMuted", s)' \
          --replace-fail 'theme.fg("accent", "> ")' 'theme.fg("accent", "› ")'
      done
      # herdr's own pi integration: reports working/idle to herdr's sidebar.
      # `integration install` writes into ~/.pi, read-only here, so take its
      # output at build time.
      mkdir -p $TMPDIR/h/.pi/agent/extensions
      HOME=$TMPDIR/h ${lib.getExe pkgs.herdr} integration install pi
      cp $TMPDIR/h/.pi/agent/extensions/herdr-agent-state.ts .
      # herdr's agy integration: reports conversationId so herdr tracks agy panes.
      mkdir -p $TMPDIR/g/.gemini/config
      HOME=$TMPDIR/g ${lib.getExe pkgs.herdr} integration install antigravity-cli
      cp $TMPDIR/g/.gemini/config/hooks/herdr-agent-state.sh $out/herdr-agy-state.sh
      # Ponytail: "lazy senior dev" rules added to the system prompt, plus
      # /ponytail (lite|full|ultra|off). Its pi-extension reads ../hooks and
      # ../skills, so keep the three together; the manifest loads only the
      # extension, its skills are linked below.
      mkdir ponytail
      cp -r ${ponytail}/{hooks,pi-extension,skills} ponytail/
      echo '{"pi":{"extensions":["./pi-extension/index.js"]}}' > ponytail/package.json
      # Subagents start with --no-extensions; load ponytail back in so they
      # inherit it (level from PONYTAIL_DEFAULT_MODE, set on the wrapper below).
      substituteInPlace interactive-subagents/pi-extension/subagents/index.ts --replace-fail \
        'parts.push("--no-extensions");' \
        'parts.push("--no-extensions", "-e", "'$out'/extensions/ponytail/pi-extension/index.js");'
      # Agents with `cli: agy` run in Google's Antigravity CLI instead of pi
      # (pi-agents/*.md).
      patch -d interactive-subagents -p1 < ${./pi-subagents-agy.patch}
      cp ${./pi-agy-on-stop.py} $out/agy-on-stop.py
      # Ponytail's ultra rules as an always-on agy global rule, for every agy
      # session, subagent or not (linked into ~/.gemini below).
      printf -- '---\ntrigger: always_on\n---\n\n' > $out/agy-ponytail.md
      node -e 'process.stdout.write(require("./ponytail/hooks/ponytail-instructions.js").getPonytailInstructions("ultra"))' >> $out/agy-ponytail.md
      grep -q 'level: ultra' $out/agy-ponytail.md
      # Names pi's herdr pane after its task, for the sidebar.
      cp ${./pi-herdr-name.ts} herdr-name.ts
      cp ${./pi-orchestrator.ts} orchestrator.ts
      cp ${./pi-vm-test.ts} vm-test.ts
      # The terminal shows LaTeX raw ("$6 \div \frac12$"): convert quiz text
      # to Unicode, and steer the model away from writing it.
      cat ${./pi-quiz-tex.ts} >> quiz.ts
      substituteInPlace quiz.ts \
        --replace-fail 'async execute(_toolCallId, params, signal, onUpdate, ctx) {' \
          'async execute(_toolCallId, params, signal, onUpdate, ctx) { params = texParams(params);' \
        --replace-fail '"To probe nuance,' \
          '"Write math as plain Unicode (6 ÷ ½, x²), never LaTeX: the terminal shows $…$ raw.", "To probe nuance,'

      # The local SearXNG (services/searxng.nix) instead of Google Custom Search.
      cat ${./pi-searxng-search.ts} >> web-search/index.ts
      rm web-search/auth.example.json
      substituteInPlace web-search/index.ts \
        --replace-fail 'const creds = loadCredentials();' 'const creds = loadSearxngCredentials();' \
        --replace-fail 'await googleSearch(' 'await searxngSearch(' \
        --replace-fail 'via Google Custom Search API' 'via a local SearXNG metasearch instance' \
        --replace-fail 'in the final Google query' 'in the final query'

      ln -s ${nodeModules "${cfgSrc}/extensions/bash-guard"}/node_modules bash-guard/node_modules
      ln -s ${nodeModules "${cfgSrc}/extensions/web-fetch"}/node_modules web-fetch/node_modules
      # nixpkgs' playwright-core driving the Helium already installed
      # (helium.nix) instead of playwright's browser set (~1.1 GB).
      mkdir browser/node_modules
      ln -s ${pkgs.playwright-driver} browser/node_modules/playwright-core
      substituteInPlace browser/index.ts --replace-fail \
        'launchPersistentContext(profileDir, {' \
        'launchPersistentContext(profileDir, { executablePath: "${lib.getExe pkgs.helium}",'
      # Render mermaid on demand so mermaid-cli stays out of the system closure.
      mkdir -p visual-tools/node_modules/.bin
      ln -s ${pkgs.writeShellScript "mmdc" ''exec nix run nixpkgs#mermaid-cli -- "$@"''} visual-tools/node_modules/.bin/mmdc

      cd $out/skills
      for s in analyze-sessions pdf-reader web-debug youtube-transcript; do
        cp -r ${cfgSrc}/skills/$s .
      done
      cp -r ${learn}/skills/{teach,visualize} .
      cp -r ${ponytail}/skills/ponytail* .
      cp -r ${./pi-skills}/* .
      chmod -R u+w .
      # pdf-reader runs SKILL_DIR/.venv/bin/python
      mkdir -p pdf-reader/.venv/bin
      ln -s ${pdfPython} pdf-reader/.venv/bin/python
      # Run yt-dlp on demand so yt-dlp (and deno) stay out of the system closure.
      substituteInPlace youtube-transcript/fetch_transcript.py \
        --replace-fail '"yt-dlp",' '"nix", "run", "nixpkgs#yt-dlp", "--",'
      substituteInPlace youtube-transcript/SKILL.md \
        --replace-fail '- `yt-dlp` on PATH (`brew install yt-dlp`)' '- `yt-dlp` fetched on demand via `nix run nixpkgs#yt-dlp`'

      # Opus orchestrates (pi-orchestrator.ts). scout, researcher and worker
      # run in the Antigravity CLI on Gemini (pi-agents/*.md); learn's
      # mermaid/svg-maker stay on pi, their render tools are pi extensions.
      cp ${learn}/agents/{mermaid,svg}-maker.md ${./pi-agents}/*.md $out/agents/
      chmod u+w $out/agents/*.md
      # No OpenRouter account: run the GLM agents on the Anthropic login.
      sed -i 's|^model: openrouter/.*|model: anthropic/claude-sonnet-5|' $out/agents/*.md
      ! grep -l '^model: openrouter/' $out/agents/*.md
    '';

    pi = pkgs.symlinkJoin {
      name = "pi-coding-agent";
      paths = [self.packages.${pkgs.stdenv.hostPlatform.system}.pi-coding-agent];
      nativeBuildInputs = [pkgs.makeWrapper];
      # Tools the preset shells out to: tmux (subagent panes),
      # rsvg-convert (svg-maker), python3 (skills).
      # The browser's profile defaults to its own (read-only) extension dir.
      # Ponytail starts on its highest level; /ponytail switches per session.
      # agy runs the Gemini subagents.
      postBuild = ''
        wrapProgram $out/bin/pi \
          --prefix PATH : ${lib.makeBinPath (with pkgs; [tmux librsvg python3 antigravity-cli])} \
          --set-default PI_BROWSER_PROFILE ${home}/.pi/agent/browser-profile \
          --set-default PONYTAIL_DEFAULT_MODE ultra
      '';
    };

    piMount = "${utils.escapeSystemdPath "${home}/.pi"}.mount";
    geminiMount = "${utils.escapeSystemdPath "${home}/.gemini"}.mount";
    agyHooks = "${home}/.gemini/config/hooks.json";
    agyMcp = "${home}/.gemini/config/mcp_config.json";
  in {
    config = lib.mkIf config.mujo.features.agents.enable {
      environment.systemPackages = [pi pkgs.antigravity-cli];
      environment.etc."pi-agent".source = preset;

      # ~/.pi/agent holds auth.json (API keys / OAuth), settings and sessions.
      # ~/.gemini holds the Antigravity CLI's (agy) login and settings.
      persistence.data.directories = [".pi" ".gemini"];

      # ~/.pi is bound only once the data volume opens (data-lock.nix), which
      # would hide links hjem made at boot. So link the preset in after the
      # bind, at the fixed /etc path, which each switch repoints.
      systemd.services.pi-agent-preset = {
        # multi-user.target too, so a switch starts it on an already-open
        # volume; the condition skips it at boot, before the unlock.
        wantedBy = [piMount geminiMount "multi-user.target"];
        after = [piMount geminiMount];
        unitConfig.ConditionPathIsMountPoint = ["${home}/.pi" "${home}/.gemini"];
        path = [pkgs.jq];
        serviceConfig = {
          Type = "oneshot";
          User = config.preferences.user.name;
        };
        script = ''
          mkdir -p ${home}/.pi/agent
          for d in extensions skills agents; do
            t=${home}/.pi/agent/$d
            [ -e "$t" ] && [ ! -L "$t" ] && mv "$t" "$t.bak-$(date +%s)"
            ln -sfn /etc/pi-agent/$d "$t"
          done
          # agy has no per-session hooks: add the subagent Stop hook to its
          # own hooks.json, keeping any others there. It does nothing unless
          # pi launched that agy (PI_AGY_SENTINEL).
          mkdir -p ${home}/.gemini/config/rules
          ln -sfn /etc/pi-agent/agy-ponytail.md ${home}/.gemini/config/rules/ponytail.md
          [ -s ${agyHooks} ] || echo '{}' > ${agyHooks}
          jq --arg herdrCmd "bash '/etc/pi-agent/herdr-agy-state.sh' session" \
            '."pi-subagent" = {Stop: [{type: "command", timeout: 10,
              command: "${lib.getExe pkgs.python3} /etc/pi-agent/agy-on-stop.py"}]}
            | ."herdr" = {PreInvocation: [{type: "command", timeout: 10,
              command: $herdrCmd}]}' \
            ${agyHooks} > ${agyHooks}.tmp
          mv ${agyHooks}.tmp ${agyHooks}
          [ -L ${agyMcp} ] && [ ! -e ${agyMcp} ] && rm -f ${agyMcp}
          [ -s ${agyMcp} ] || echo '{}' > ${agyMcp}
          jq '.mcpServers.vm = {command: "mujo-vm-mcp", args: [], disabled: false}' \
            ${agyMcp} > ${agyMcp}.tmp
          mv ${agyMcp}.tmp ${agyMcp}
        '';
      };
    };
  };
}
