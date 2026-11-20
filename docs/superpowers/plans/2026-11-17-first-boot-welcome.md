# First-boot Welcome Wizard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A one-time GTK4/libadwaita wizard on first login that sets username, profile picture and default apps.

**Architecture:** One Python file (`welcome.py`) holding pure helpers (validation, file writes, rename) plus the Adw UI; a NixOS module packages it and starts it once via a user service gated on a persisted marker.

**Tech Stack:** Python 3, PyGObject, GTK4, libadwaita, Gio; Nix (`python3Packages.buildPythonApplication` not needed — `stdenv.mkDerivation` + `wrapGAppsHook4`).

**Spec:** `docs/superpowers/specs/2026-11-17-first-boot-welcome-design.md`

## Global Constraints

- Never hardcode the username or `/home/<name>`; use `$HOME` at runtime, `config.preferences.user.home` in Nix.
- Flake path is absolute: `/home/user/nixconf#main`; rebuild via `sudo nixos-rebuild switch` (NOPASSWD rule, `nixos/core/general.nix`).
- Username regex `^[a-z_][a-z0-9_-]{0,31}$`; reject reserved names.
- Marker: `~/.local/state/welcome/done`; dir persisted via `persistence.data.directories`.
- `git add` new files before building. **Do not commit**: the index already holds unrelated staged work in `desktop.nix` and `configuration.nix`; leave commits to the user.

## Review Focus

- Rebuild fails (eval error, no network) → old `username` restored byte-for-byte, nothing committed, marker not written. (Task 1 test `test_rename_failure_restores`.)
- Username unchanged → no rebuild, no commit. (Task 1 `test_rename_noop`.)
- Picture is a huge or non-square image → copied as-is (DMS crops); a symlinked `~/.face` must be written through, not replaced. (Task 1 `test_set_face_writes_through_symlink`.)
- No app installed for a category → row shows "None installed" and is skipped on apply. (Task 2 manual.)
- Wizard closed with the window X before Finish → marker not written, runs again next login. (Task 2 manual.)

---

### Task 1: Pure helpers + self-check

**Files:**
- Create: `nixos/desktop/welcome/welcome.py` (helpers section, no GTK import at module top-level beyond `gi` guarded in `main`)
- Create: `nixos/desktop/welcome/check.py`

**Interfaces — Produces:**
- `valid_username(name: str) -> bool` — regex above, and not in `RESERVED = {"root","nobody","daemon","bin","sys","nixbld","messagebus","systemd-network","sddm"}`.
- `set_face(src: Path, home: Path) -> None` — copy bytes to `home/".face"` opening the existing path for write (follows symlink).
- `rename(new: str, repo: Path, run: Callable[[list[str]], int]) -> bool` — no-op `True` if equal to current trimmed file; else write `new+"\n"`, `run(["sudo","nixos-rebuild","switch","--flake",f"{repo}#main"])`; on 0 → `run(["git","-C",str(repo),"commit","-m",f"chore: rename user to {new}","--",
  "nixos/core/username"])`, return `True`; non-zero → restore old bytes, return `False`.
- `mark_done(home: Path) -> None` — create `home/.local/state/welcome/done`.

- [ ] **Step 1: Write `check.py`** — plain asserts, prints PASS/FAIL, exits 1 on failure, using a tmp dir and a fake `run`:
  - `valid_username("yurii")`, `"_a"`, `"a-b_1"` true; `""`, `"Root"`, `"1abc"`, `"root"`, `"a"*33`, `"a b"` false.
  - `test_rename_noop`: file `"x\n"`, `rename("x", ...)` → True, fake `run` never called.
  - `test_rename_success`: calls == [rebuild argv, commit argv], file == `"y\n"`.
  - `test_rename_failure_restores`: run returns 1 on rebuild → False, file bytes unchanged, commit not called.
  - `test_set_face_writes_through_symlink`: `home/.face` symlink → `persist/.face`; after `set_face`, `persist/.face` has src bytes and `.face` is still a symlink.
- [ ] **Step 2: Run** `python3 nixos/desktop/welcome/check.py` → FAIL (import error).
- [ ] **Step 3: Implement the helpers** in `welcome.py`.
- [ ] **Step 4: Run** `python3 nixos/desktop/welcome/check.py` → `PASS`, exit 0.

### Task 2: UI

**Files:** Modify `nixos/desktop/welcome/welcome.py` (add `main()` and `WelcomeWindow`).

**Interfaces — Consumes:** Task 1 helpers. **Produces:** `main() -> int`, entry `if __name__ == "__main__"`.

- `Adw.Application(application_id="dev.mujo.Welcome")`; fullscreen `Adw.ApplicationWindow` with `Adw.Carousel` + `Adw.CarouselIndicatorDots`, Back/Next buttons.
- Pages: **Welcome** (`Adw.StatusPage`, title "Welcome", description "Let's set up your desktop"); **Profile** (`Adw.Avatar` size 128 showing `~/.face`, "Change…" → `Gtk.FileDialog` image filter; `Adw.EntryRow` "Username" prefilled with `os.getlogin()`, error style + Next disabled while `not valid_username`); **Apps** (`Adw.PreferencesGroup` of `Adw.ComboRow`s); **Finish** (spinner + `Gtk.TextView` log, "Log out" / "Done").
- `CATEGORIES: dict[str, list[str]]`: Browser `["x-scheme-handler/http","x-scheme-handler/https","text/html","application/xhtml+xml"]`; Files `["inode/directory"]`; Images `["image/png","image/jpeg","image/webp","image/gif"]`; Video `["video/mp4","video/x-matroska","video/webm","audio/mpeg","audio/flac"]`; PDF `["application/pdf"]`; Text `["text/plain"]`. Options from `Gio.AppInfo.get_all_for_type(mimes[0])`, preselect `get_default_for_type`. Terminal row: `Gio.AppInfo.get_all()` filtered to `"TerminalEmulator"` in `Gio.DesktopAppInfo.get_categories()`; writes `~/.config/xdg-terminals.list` with the id.
- Apply on Finish: face (if picked) → apps (`set_as_default_for_type` per MIME) → rename in a `threading.Thread`, `run` streaming `subprocess` stdout into the log via `GLib.idle_add`; success+renamed → `mark_done`, show "Log out" (`niri msg action quit --skip-confirmation`); success, no rename → `mark_done`, "Done" closes; failure → log stays, "Retry" button.
- [ ] **Step 1: Implement**, then `python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' nixos/desktop/welcome/welcome.py` → no output.
- [ ] **Step 2: Re-run** `check.py` → `PASS`.

### Task 3: Nix module + wiring

**Files:**
- Create: `nixos/desktop/welcome.nix`
- Modify: `nixos/hosts/main/configuration.nix` (add `self.nixosModules.welcome` after `self.nixosModules.dms`)
- Modify: `nixos/desktop/desktop.nix:58-59` → `DEFAULT_BROWSER = "xdg-open"; BROWSER = "xdg-open";`

`flake.nixosModules.welcome = {pkgs, ...}:` with
- `welcome = pkgs.stdenv.mkDerivation` — `nativeBuildInputs = [wrapGAppsHook4 gobject-introspection]`, `buildInputs = [gtk4 libadwaita]`, installs `welcome.py` to `$out/bin/welcome` with `#!${python3.withPackages (p: [p.pygobject3])}/bin/python3`.
- `environment.systemPackages = [welcome]`.
- `systemd.user.services.welcome`: `wantedBy`/`partOf`/`after = ["graphical-session.target"]`, `unitConfig.ConditionPathExists = "!%h/.local/state/welcome/done"`, `serviceConfig = { ExecStart = "${welcome}/bin/welcome"; Type = "simple"; }`, `path = [pkgs.git "/run/wrappers" pkgs.niri]` (sudo lives in `/run/wrappers/bin`).
- `persistence.data.directories = [".local/state/welcome"]`.

- [ ] **Step 1: Write the module and edits; `git add nixos/desktop/welcome.nix nixos/desktop/welcome/`.**
- [ ] **Step 2: Run** `nix fmt && nix flake check` → exits 0 (hostMain builds).
- [ ] **Step 3: Run** `nix eval .#nixosConfigurations.main.config.systemd.user.services.welcome.unitConfig.ConditionPathExists` → `"!%h/.local/state/welcome/done"`.
- [ ] **Step 4: Hand off to the user**: rebuild, then `systemctl --user start welcome` to try it; no commit.
