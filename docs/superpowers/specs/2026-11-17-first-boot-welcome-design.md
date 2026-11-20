# First-boot welcome wizard — design

## Intent

After a fresh install the machine autologins as the name in `nixos/core/username`
with a default picture and preset default apps. A one-time GUI wizard lets the
owner set username, profile picture and default apps without editing Nix by hand.
It must look like the rest of the system (DMS-themed).

## Goals / non-goals

- Goals: runs automatically on the first login, exactly once; profile picture;
  username; default apps (browser, files, terminal, images, video, PDF, text).
- Non-goals: password, timezone/locale, Git identity, welcome tour, launcher entry.
- Anti-goals: hardcoding the username or `/home/<name>`; a half-applied rename
  (file changed but build failed) left behind.

## Approaches

1. **GTK4/libadwaita in Python (picked).** Themed for free via `dms-app-themes`
   (gtk.css → dank-colors.css); native file chooser and app chooser.
2. Quickshell/QML. Closest to the shell's look, but needs hand-built pickers and
   reintroduces custom QML the repo just removed (2026-11-13).
3. DMS plugin. Ruled out: plugins are bar widgets/popouts, not a fullscreen flow.

## Design

- `nixos/desktop/welcome.nix` → `flake.nixosModules.welcome`, listed in
  `nixos/hosts/main/configuration.nix`. Packages `welcome` (Python + PyGObject +
  libadwaita, wrapGAppsHook4) and installs it system-wide.
- **Once:** `systemd.user.services.welcome`, wantedBy graphical-session.target,
  `ConditionPathExists=!%h/.local/state/welcome/done`. `.local/state/welcome`
  persisted via `persistence.data.directories`. Marker written on Finish.
- **Pages** (Adw.Carousel / navigation): Welcome → Profile → Apps → Finish.
- **Picture:** Gtk.FileDialog (images) → copy to `~/.face` (already persisted).
- **Apps:** Gtk.AppChooser-style dropdown per category filled from
  `Gio.AppInfo.get_all_for_type`; apply with `set_as_default_for_type` for every
  MIME in the category (same `mimeapps.list` DMS Settings → Default Apps uses).
  Terminal: list apps with `TerminalEmulator` category, write `xdg-terminals.list`.
  `BROWSER`/`DEFAULT_BROWSER` in `desktop.nix` become `xdg-open`.
- **Username:** validated `^[a-z_][a-z0-9_-]{0,31}$`, not a reserved/system
  name. If changed: write `~/nixconf/nixos/core/username`, run
  `sudo nixos-rebuild boot --flake /home/user/nixconf#main` (boot, not switch: a switch whose unit restart fails exits non-zero after renaming) (NOPASSWD rule in
  `general.nix`), stream log. Success → `git commit` that file only, show
  "Restart" (SDDM has Relogin=false, so only a boot autologins). Failure → restore old file, show log + Retry.
- **Check:** offline self-check for the username validator (PASS/FAIL, exit code).

## Left to the builder

Exact widget layout, copy, category MIME lists (reuse `fileApps` in `dms.nix`).
