"""First-boot welcome wizard: username, profile picture, apps to install.

Started once per install by systemd.user.services.welcome (nixos/desktop/welcome.nix),
until ~/.local/state/welcome/done exists. The helpers below are pure enough to be
checked offline by check.py; GTK is imported only in main().
"""

import configparser
import json
import os
import re
import shutil
from pathlib import Path

USERNAME_RE = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
RESERVED = {"root", "nobody", "daemon", "bin", "sys", "nixbld", "messagebus", "systemd-network", "sddm"}
USERNAME_FILE = "nixos/core/username"
CATALOG_FILE = "nixos/apps/flatpak/catalog.json"
PICKED_FILE = "nixos/apps/flatpak/picked.json"


def valid_username(name):
    return bool(USERNAME_RE.fullmatch(name)) and name not in RESERVED


def set_face(src, home):
    # ~/.face is a symlink into /persist (impermanence); write through it.
    # .face and .face.icon are separate files; readers differ.
    data = Path(src).read_bytes()
    for name in (".face", ".face.icon"):
        with open(Path(home) / name, "wb") as o:
            o.write(data)


def changed(files, repo):
    """The entries of `files` ({repo-relative path: text}) that differ on disk."""
    return {p: t for p, t in files.items() if (Path(repo) / p).read_text() != t}


def rebuild(files, repo, run, message):
    """Write `files` ({repo-relative path: text}) and build them as the next
    boot. Returns "unchanged", "built", "uncommitted" (built, commit failed) or
    "failed". `boot`, not `switch`: a switch that fails to restart one unit
    exits non-zero after renaming the account. The old files are put back on
    failure or if `run` raises."""
    files = changed(files, repo)
    if not files:
        return "unchanged"
    old = {p: (Path(repo) / p).read_bytes() for p in files}

    def restore():
        for p, b in old.items():
            (Path(repo) / p).write_bytes(b)

    for p, t in files.items():
        (Path(repo) / p).write_text(t)
    try:
        built = run(["sudo", "nixos-rebuild", "boot", "--flake", f"{repo}#main"]) == 0
    except BaseException:
        restore()
        raise
    if not built:
        restore()
        return "failed"
    # Generated data files: the formatters in the hook have nothing to do.
    commit = ["git", "-C", str(repo), "commit", "--no-verify", "-m", message, "--", *files]
    return "built" if run(commit) == 0 else "uncommitted"


def rename(new, repo, run):
    """rebuild() with only nixos/core/username pointed at `new`."""
    return rebuild({USERNAME_FILE: new + "\n"}, repo, run, f"chore: rename user to {new}")


def picked_text(ids):
    return json.dumps(sorted(ids)) + "\n"


def new_defaults(catalog, ids):
    """{MIME type: desktop id} for the apps in `ids`; the first in catalog order wins."""
    out = {}
    for id, app in catalog.items():
        if id in ids:
            for desktop, groups in app.get("defaults", {}).items():
                for g in groups:
                    for m in MIME_GROUPS[g]:
                        out.setdefault(m, desktop)
    return out


def set_defaults(home, defaults):
    """Write `defaults` ({MIME type: desktop id}) to ~/.config/mimeapps.list.
    For apps the next boot installs: Gio only takes apps it can see now."""
    f = Path(home) / ".config/mimeapps.list"
    kf = configparser.ConfigParser(interpolation=None, delimiters=("=",), strict=False)
    kf.optionxform = str
    if f.exists():
        kf.read(f)
    if not kf.has_section("Default Applications"):
        kf.add_section("Default Applications")
    for m, desktop in defaults.items():
        kf["Default Applications"][m] = desktop + ";"
    f.parent.mkdir(parents=True, exist_ok=True)
    with open(f, "w") as o:
        kf.write(o, space_around_delimiters=False)


def listed(names):
    return names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]


def install_summary(names, defaults=()):
    """The Install apps page's line under the title, for the apps picked so far
    and those of them that become a default."""
    if not names:
        return "Pick what to install. Apps you already have are marked."
    line = f"{listed(names)} install{'s' if len(names) == 1 else ''} on the next restart."
    if defaults:
        line += f" {listed(list(defaults))} {'becomes your default' if len(defaults) == 1 else 'become your defaults'}."
    return line


def mark_done(home):
    d = Path(home) / ".local/state/welcome"
    d.mkdir(parents=True, exist_ok=True)
    (d / "done").touch()


# Named MIME type sets that catalog.json's "defaults" point apps at.
MIME_GROUPS = {
    "browser": ["x-scheme-handler/http", "x-scheme-handler/https", "text/html", "application/xhtml+xml"],
    "text": ["text/plain"],
    "document": [
        "application/vnd.oasis.opendocument.text",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/msword",
        "application/rtf",
    ],
    "spreadsheet": [
        "application/vnd.oasis.opendocument.spreadsheet",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.ms-excel",
    ],
    "presentation": [
        "application/vnd.oasis.opendocument.presentation",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "application/vnd.ms-powerpoint",
    ],
}


def main():
    import pwd
    import subprocess
    import sys
    import threading

    import gi

    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gdk, GdkPixbuf, Gio, GLib, GObject, Gtk

    home = Path.home()
    repo = home / "nixconf"
    current_name = pwd.getpwuid(os.getuid()).pw_name

    def square_png(src):
        """Centre-crop to a square, scale to 512 px, save as PNG in /tmp."""
        pb = GdkPixbuf.Pixbuf.new_from_file(src)
        size = min(pb.get_width(), pb.get_height())
        pb = pb.new_subpixbuf((pb.get_width() - size) // 2, (pb.get_height() - size) // 2, size, size)
        out = Path(GLib.get_tmp_dir()) / f"welcome-face-{os.getpid()}.png"
        pb.scale_simple(512, 512, GdkPixbuf.InterpType.BILINEAR).savev(str(out), "png", [], [])
        return out

    catalog = json.loads((repo / CATALOG_FILE).read_text())
    old_picked = set(json.loads((repo / PICKED_FILE).read_text()))

    class Window(Adw.ApplicationWindow):
        def __init__(self, app):
            super().__init__(application=app, title="Welcome")
            self.face = None
            self.busy = False
            # Closing mid-rebuild would kill it and skip the restore.
            self.connect("close-request", lambda *_: self.busy)
            self.checks = {}

            self.carousel = Adw.Carousel(interactive=False, vexpand=True)
            for page in [self.welcome_page(), self.profile_page(), self.install_page(), self.finish_page()]:
                page.set_hexpand(True)  # else the carousel sizes pages to their content and shows the neighbours
                self.carousel.append(page)
            self.carousel.connect("page-changed", lambda *_: self.sync_buttons())

            self.back = Gtk.Button(label="Back")
            self.back.connect("clicked", lambda *_: self.go(-1))
            self.next = Gtk.Button(label="Next", css_classes=["suggested-action", "pill"])
            self.next.connect("clicked", lambda *_: self.go(1))
            bar = Gtk.CenterBox(margin_start=24, margin_end=24, margin_bottom=24)
            bar.set_start_widget(self.back)
            bar.set_center_widget(Adw.CarouselIndicatorDots(carousel=self.carousel))
            bar.set_end_widget(self.next)

            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
            box.append(self.carousel)
            box.append(bar)
            self.set_content(box)
            self.sync_buttons()

        # ── pages ──────────────────────────────────────────────────────────
        def welcome_page(self):
            return Adw.StatusPage(
                icon_name="emblem-default-symbolic",
                title="Welcome",
                description="Let's set up your desktop. It only takes a minute.",
                vexpand=True,
            )

        def profile_page(self):
            self.avatar = Adw.Avatar(size=128, text=current_name, show_initials=True, halign=Gtk.Align.CENTER)
            if (home / ".face").exists():
                self.set_avatar(home / ".face")
            pick = Gtk.Button(label="Change picture…", halign=Gtk.Align.CENTER, css_classes=["pill"])
            pick.connect("clicked", self.pick_face)

            self.username = Adw.EntryRow(title="Username", text=current_name)
            self.username.connect("changed", lambda *_: self.sync_buttons())
            group = Adw.PreferencesGroup(
                description="Lowercase letters, digits, - and _. Changing it rebuilds the system."
            )
            group.add(self.username)

            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=18, valign=Gtk.Align.CENTER)
            box.append(Gtk.Label(label="Your profile", css_classes=["title-1"]))
            for w in (self.avatar, pick, group):
                box.append(w)
            return Adw.Clamp(child=box, maximum_size=420, vexpand=True)

        def install_page(self):
            css = Gtk.CssProvider()
            css.load_from_string(
                ".app-tile, .app-tile:checked { padding: 6px 2px; border-radius: 16px; background: none; }"
                ".app-tile:hover .plate { background: alpha(@window_fg_color, 0.1); }"
                ".app-tile .plate { border-radius: 18px; background: alpha(@window_fg_color, 0.06); }"
                ".app-tile:checked .plate { background: alpha(@accent_bg_color, 0.18);"
                " box-shadow: inset 0 0 0 2px @accent_bg_color; }"
                ".app-tile .badge { border-radius: 999px; padding: 3px;"
                " background: @accent_bg_color; color: @accent_fg_color; }"
                ".app-tile.installed .badge { background: alpha(@window_fg_color, 0.4); color: @window_bg_color; }"
            )
            Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

            box = Gtk.Box(
                orientation=Gtk.Orientation.VERTICAL, spacing=6, margin_top=32, margin_bottom=24, margin_start=24, margin_end=24
            )
            box.append(Gtk.Label(label="Install apps", css_classes=["title-1"], xalign=0))
            self.summary = Gtk.Label(css_classes=["dim-label"], xalign=0, wrap=True, margin_bottom=18)
            box.append(self.summary)
            shelves = Gtk.Grid(row_spacing=10, column_spacing=12)
            box.append(shelves)

            rows = {}
            for id, app in catalog.items():
                cat = app["category"]
                if cat not in rows:
                    label = Gtk.Label(label=cat, css_classes=["heading"], xalign=0, valign=Gtk.Align.START, margin_top=30)
                    label.set_size_request(120, -1)
                    rows[cat] = Gtk.FlowBox(
                        selection_mode=Gtk.SelectionMode.NONE,
                        homogeneous=True,
                        min_children_per_line=3,
                        max_children_per_line=6,
                        column_spacing=4,
                        row_spacing=4,
                        hexpand=True,
                    )
                    shelves.attach(label, 0, len(rows) - 1, 1, 1)
                    shelves.attach(rows[cat], 1, len(rows) - 1, 1, 1)
                rows[cat].append(self.app_tile(id, app))
            self.update_summary()
            return Gtk.ScrolledWindow(
                child=Adw.Clamp(child=box, maximum_size=840), hscrollbar_policy=Gtk.PolicyType.NEVER, vexpand=True
            )

        def app_tile(self, id, app):
            """An app icon on a rounded plate, a check badge in its corner when
            picked or installed. Installed apps are shown, not offered."""
            included = app.get("included", False)
            plate = Gtk.Box(css_classes=["plate"], margin_top=4, margin_end=4, margin_bottom=4, margin_start=4)
            plate.set_size_request(64, 64)
            plate.append(Gtk.Image(icon_name=app["icon"], pixel_size=44, hexpand=True, halign=Gtk.Align.CENTER))
            badge = Gtk.Image(
                icon_name="object-select-symbolic", pixel_size=12, css_classes=["badge"],
                halign=Gtk.Align.END, valign=Gtk.Align.START,
            )
            icon = Gtk.Overlay(child=plate, halign=Gtk.Align.CENTER)
            icon.add_overlay(badge)
            tile = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
            tile.append(icon)
            tile.append(Gtk.Label(label=app["name"], css_classes=["caption"], wrap=True, justify=Gtk.Justification.CENTER, max_width_chars=11))
            if included:
                tile.append(Gtk.Label(label="Installed", css_classes=["caption", "dim-label"]))
                tile.add_css_class("app-tile")
                tile.add_css_class("installed")
                return tile
            button = Gtk.ToggleButton(child=tile, active=id in old_picked, css_classes=["flat", "app-tile"])
            button.bind_property("active", badge, "visible", GObject.BindingFlags.SYNC_CREATE)
            button.connect("toggled", lambda *_: self.update_summary())
            self.checks[id] = button
            return button

        def update_summary(self):
            new = self.picked() - old_picked
            names = [a["name"] for i, a in catalog.items() if i in new]
            winners = set(new_defaults(catalog, new).values())
            defaults = [a["name"] for i, a in catalog.items() if i in new and winners & set(a.get("defaults", {}))]
            self.summary.set_label(install_summary(names, defaults))

        def picked(self):
            return {id for id, c in self.checks.items() if c.get_active()}

        def finish_page(self):
            self.status = Adw.StatusPage(title="All set", description="Press Finish to apply.", vexpand=True)
            self.spinner = Adw.Spinner(visible=False, height_request=48)
            self.log = Gtk.TextView(editable=False, monospace=True, cursor_visible=False)
            self.log_scroll = Gtk.ScrolledWindow(
                child=self.log, min_content_height=220, visible=False, css_classes=["card"]
            )
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin_start=24, margin_end=24)
            for w in (self.status, self.spinner, self.log_scroll):
                box.append(w)
            return Adw.Clamp(child=box, maximum_size=720, vexpand=True)

        # ── behaviour ──────────────────────────────────────────────────────
        def set_avatar(self, path):
            try:
                self.avatar.set_custom_image(Gdk.Texture.new_from_filename(str(path)))
            except GLib.Error:
                pass

        def pick_face(self, *_):
            f = Gtk.FileFilter(name="Images")
            f.add_mime_type("image/*")
            filters = Gio.ListStore.new(Gtk.FileFilter)
            filters.append(f)
            dialog = Gtk.FileDialog(title="Choose a picture", filters=filters)

            def done(d, res):
                try:
                    src = d.open_finish(res).get_path()
                    self.face = square_png(src)
                    self.set_avatar(self.face)
                except GLib.Error:
                    pass  # cancelled, or not an image

            dialog.open(self, None, done)

        def page(self):
            return round(self.carousel.get_position())

        def go(self, step):
            last = self.carousel.get_n_pages() - 1
            if step > 0 and self.page() == last:
                return self.apply()
            target = max(0, min(last, self.page() + step))
            self.carousel.scroll_to(self.carousel.get_nth_page(target), True)

        def sync_buttons(self):
            p = self.page()
            last = self.carousel.get_n_pages() - 1
            self.back.set_visible(p > 0)
            self.next.set_label("Finish" if p == last else "Next")
            ok = valid_username(self.username.get_text().strip())
            if ok:
                self.username.remove_css_class("error")
            else:
                self.username.add_css_class("error")
            self.next.set_sensitive(ok or p != 1)

        def append_log(self, text):
            buf = self.log.get_buffer()
            buf.insert(buf.get_end_iter(), text)
            self.log.scroll_to_iter(buf.get_end_iter(), 0, False, 0, 0)
            return False

        def apply(self):
            new = self.username.get_text().strip()
            if not valid_username(new):
                return self.carousel.scroll_to(self.carousel.get_nth_page(1), True)
            if self.face:
                set_face(self.face, home)

            files = changed({USERNAME_FILE: new + "\n", PICKED_FILE: picked_text(self.picked())}, repo)
            if not files:
                mark_done(home)
                return self.get_application().quit()
            added = [catalog[i]["name"] for i in sorted(self.picked() - old_picked)]
            what = ([f"rename user to {new}"] if USERNAME_FILE in files else []) + (
                ["apps: " + ", ".join(sorted(self.picked())) if self.picked() else "no extra apps"]
                if PICKED_FILE in files
                else []
            )

            self.busy = True
            self.back.set_sensitive(False)
            self.next.set_sensitive(False)
            if USERNAME_FILE in files:
                self.status.set_title("Renaming to " + new)
            else:
                self.status.set_title("Installing " + ", ".join(added) if added else "Removing apps")
            self.status.set_description("Building the system. This takes a few minutes.")
            self.spinner.set_visible(True)
            self.log_scroll.set_visible(True)

            def run(argv):
                p = subprocess.Popen(
                    argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
                )
                for line in p.stdout:
                    GLib.idle_add(self.append_log, line)
                return p.wait()

            def work():
                try:
                    result = rebuild(files, repo, run, "chore: " + "; ".join(what))
                except Exception as e:  # rename has already put the old file back
                    GLib.idle_add(self.append_log, f"{e}\n")
                    result = "failed"
                GLib.idle_add(self.built, result, new, USERNAME_FILE in files)

            threading.Thread(target=work, daemon=True).start()

        def built(self, result, new, renamed):
            self.busy = False
            self.spinner.set_visible(False)
            self.next.set_sensitive(True)
            if result == "failed":
                self.back.set_sensitive(True)
                self.status.set_title("The build failed")
                self.status.set_description("Nothing was changed. Check the log, then press Retry.")
                self.next.set_label("Retry")
                return False
            mark_done(home)
            set_defaults(home, new_defaults(catalog, self.picked() - old_picked))
            self.status.set_title("Done")
            note = "" if result != "uncommitted" else " The changes could not be committed; commit them yourself."
            done = f"Restart to sign in as {new}." if renamed else "Restart to finish installing."
            self.status.set_description(done + note)
            self.next.set_label("Restart")
            self.apply = lambda: subprocess.run(["systemctl", "reboot"])
            return False

    app = Adw.Application(application_id="dev.mujo.Welcome")
    app.connect("activate", lambda a: (w := Window(a), w.fullscreen(), w.present()))
    return app.run(sys.argv)


if __name__ == "__main__":
    raise SystemExit(main())
