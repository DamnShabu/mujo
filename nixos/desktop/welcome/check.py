# Offline self-check for welcome.py's helpers: python3 nixos/desktop/welcome/check.py
import json
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from welcome import MIME_GROUPS, install_summary, new_defaults, mark_done, picked_text, rebuild, rename, set_defaults, set_face, valid_username  # noqa: E402

failed = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        failed.append(name)


for ok in ["yurii", "_a", "a-b_1"]:
    check(f"valid {ok!r}", valid_username(ok))
for bad in ["", "Root", "1abc", "root", "a" * 33, "a b"]:
    check(f"invalid {bad!r}", not valid_username(bad))


def repo_with(name):
    repo = Path(tempfile.mkdtemp())
    (repo / "nixos/core").mkdir(parents=True)
    (repo / "nixos/core/username").write_text(name + "\n")
    return repo


def recorder(codes):
    calls = []

    def run(argv):
        calls.append(argv)
        return codes.pop(0)

    return calls, run


repo = repo_with("x")
calls, run = recorder([])
check("rename noop returns unchanged", rename("x", repo, run) == "unchanged")
check("rename noop runs nothing", calls == [])

repo = repo_with("x")
calls, run = recorder([0, 0])
check("rename success returns built", rename("y", repo, run) == "built")
check(
    "rename success rebuilds then commits",
    calls
    == [
        ["sudo", "nixos-rebuild", "boot", "--flake", f"{repo}#main"],
        ["git", "-C", str(repo), "commit", "--no-verify", "-m", "chore: rename user to y", "--", "nixos/core/username"],
    ],
)
check("rename success writes file", (repo / "nixos/core/username").read_text() == "y\n")

repo = repo_with("x")
calls, run = recorder([1])
check("rename failure returns failed", rename("y", repo, run) == "failed")
check("rename failure restores file", (repo / "nixos/core/username").read_bytes() == b"x\n")
check("rename failure does not commit", len(calls) == 1)

repo = repo_with("x")
calls, run = recorder([0, 1])
check("rename commit failure returns uncommitted", rename("y", repo, run) == "uncommitted")
check("rename commit failure keeps new file", (repo / "nixos/core/username").read_text() == "y\n")

repo = repo_with("x")


def boom(argv):
    raise OSError("no sudo")


try:
    rename("y", repo, boom)
    raised = False
except OSError:
    raised = True
check("rename runner exception propagates", raised)
check("rename runner exception restores file", (repo / "nixos/core/username").read_bytes() == b"x\n")

home = Path(tempfile.mkdtemp())
(home / "persist").mkdir()
(home / "persist/.face").write_bytes(b"old")
(home / ".face").symlink_to(home / "persist/.face")
src = home / "pic.png"
src.write_bytes(b"newpicture")
set_face(src, home)
check("set_face writes through symlink", (home / "persist/.face").read_bytes() == b"newpicture")
check("set_face keeps symlink", (home / ".face").is_symlink())
check("set_face writes .face.icon", (home / ".face.icon").read_bytes() == b"newpicture")

fresh = Path(tempfile.mkdtemp())
(fresh / "persist").mkdir()
(fresh / ".face").symlink_to(fresh / "persist/.face")
set_face(src, fresh)
check("set_face fills a dangling symlink", (fresh / "persist/.face").read_bytes() == b"newpicture")

repo = repo_with("x")
(repo / "nixos/apps/flatpak").mkdir(parents=True)
(repo / "nixos/apps/flatpak/picked.json").write_text(picked_text([]))
calls, run = recorder([0, 0])
files = {"nixos/core/username": "x\n", "nixos/apps/flatpak/picked.json": picked_text(["helix", "firefox"])}
check("rebuild skips unchanged files", rebuild(files, repo, run, "m") == "built" and calls[1][-1:] == ["nixos/apps/flatpak/picked.json"])
check("picked_text sorts", (repo / "nixos/apps/flatpak/picked.json").read_text() == '["firefox", "helix"]\n')

repo = repo_with("x")
(repo / "nixos/apps/flatpak").mkdir(parents=True)
(repo / "nixos/apps/flatpak/picked.json").write_text("[]\n")
calls, run = recorder([1])
files = {"nixos/core/username": "y\n", "nixos/apps/flatpak/picked.json": picked_text(["helix"])}
check("rebuild failure returns failed", rebuild(files, repo, run, "m") == "failed")
check(
    "rebuild failure restores every file",
    (repo / "nixos/core/username").read_text() == "x\n" and (repo / "nixos/apps/flatpak/picked.json").read_text() == "[]\n",
)

(home / ".config").mkdir()
(home / ".config/mimeapps.list").write_text("[Added Associations]\ntext/plain=foo.desktop;\n\n[Default Applications]\ntext/plain=foo.desktop;\ntext/html=old.desktop;\n")
set_defaults(home, {m: "firefox.desktop" for m in MIME_GROUPS["browser"]})
ml = (home / ".config/mimeapps.list").read_text()
check("set_defaults sets browser mimes", "x-scheme-handler/https=firefox.desktop;" in ml and "text/html=firefox.desktop;" in ml)
check("set_defaults keeps other entries", "text/plain=foo.desktop;" in ml and "[Added Associations]" in ml)

catalog = json.loads((Path(__file__).parents[2] / "apps/flatpak/catalog.json").read_text())
for id, a in catalog.items():
    sources = [k for k in ("nix", "flatpak", "included") if k in a]
    check(f"catalog {id} has exactly one source", len(sources) == 1)
    check(f"catalog {id} has an icon", bool(a.get("icon")))
d = new_defaults(catalog, {"firefox", "chromium", "helix", "libreoffice"})
check("defaults: first browser in catalog order wins", d["x-scheme-handler/https"] == "firefox.desktop")
check("defaults: editor takes text", d["text/plain"] == "Helix.desktop")
check("defaults: suite apps per kind", d["application/vnd.oasis.opendocument.spreadsheet"] == "calc.desktop")
check("defaults: none for unpicked", new_defaults(catalog, set()) == {})
for id, a in catalog.items():
    check(f"catalog {id} defaults name known groups", all(g in MIME_GROUPS for gs in a.get("defaults", {}).values() for g in gs))
picked = json.loads((Path(__file__).parents[2] / "apps/flatpak/picked.json").read_text())
check("picked ids are in the catalog", all(i in catalog and not catalog[i].get("included") for i in picked))

check("summary empty", install_summary([]).startswith("Pick what"))
check("summary one", install_summary(["Helix"]) == "Helix installs on the next restart.")
check(
    "summary many with defaults",
    install_summary(["Firefox", "Helix", "Signal"], ["Firefox", "Helix"])
    == "Firefox, Helix and Signal install on the next restart. Firefox and Helix become your defaults.",
)
check("summary one default", install_summary(["Firefox"], ["Firefox"]).endswith("Firefox becomes your default."))
mark_done(home)
check("mark_done creates marker", (home / ".local/state/welcome/done").exists())

sys.exit(1 if failed else 0)
