"""Offline self-check for mujo-vm-mcp's pure helpers (no QEMU, no sockets)."""

import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from server import (  # noqa: E402
    _clean_json,
    clean,
    format_timed_line,
    parse_serial_output,
    resolve_test_script,
    validate_key_combos,
)

fails = 0


def check(name: str, ok: bool) -> None:
    global fails
    print(("PASS " if ok else "FAIL ") + name)
    fails += not ok


def raises_value_error(fn) -> str | None:
    try:
        fn()
    except ValueError as exc:
        return str(exc)
    return None


# clean()
check("clean strips CSI colors and cursor sequences", clean("\x1b[31mred\x1b[0m \x1b[2Kline") == "red line")
check("clean strips OSC title with BEL or ST", clean("\x1b]0;title\x07ok\x1b]2;t\x1b\\!") == "ok!")
check("clean strips ESC and control bytes, keeps newline/tab",
      clean("a\x1bMb\x00c\rd\x07e\t\nf") == "abcde\t\nf")
check("_clean_json strips control sequences inside nested JSON",
      _clean_json({"a": "\x1b[31mhi\x1b[0m", "b": ["\x07ok"]}) == {"a": "hi", "b": ["ok"]})

# validate_key_combos()
check("valid single char and multi-token combos accepted",
      validate_key_combos(["a", "ctrl-alt-f2", "super-return", "shift-1", "enter"])
      == ["a", "ctrl-alt-f2", "super-return", "shift-1", "enter"])
err_bogus = raises_value_error(lambda: validate_key_combos(["ctrl-alt-f2", "bogus-key"]))
check("invalid key combo rejected with valid KEYMAP list",
      err_bogus is not None and "bogus" in err_bogus and "ctrl" in err_bogus and "enter" in err_bogus)
check("empty combo string rejected",
      raises_value_error(lambda: validate_key_combos(["ctrl-"])) is not None)
check("empty combos list rejected",
      raises_value_error(lambda: validate_key_combos([])) is not None)

# format_timed_line()
check("timed-line formatter formats [+mm:ss Δs]",
      format_timed_line(75_400, 3_240, "ok   boot: data closed") == "[+01:15 Δ3.2s] ok   boot: data closed")
check("timed-line formatter clamps negatives to zero",
      format_timed_line(-500, -100, "start") == "[+00:00 Δ0.0s] start")

# resolve_test_script()
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    vm_dir = root / "tests" / "vm"
    vm_dir.mkdir(parents=True)
    good = vm_dir / "gui-data-lock.sh"
    good.write_text("#!/bin/sh\n")
    outside = root / "outside.sh"
    outside.write_text("#!/bin/sh\n")

    check("accepts valid script inside tests/vm/",
          resolve_test_script(root, "tests/vm/gui-data-lock.sh") == good.resolve())
    check("rejects ../ traversal outside tests/vm/",
          raises_value_error(lambda: resolve_test_script(root, "tests/vm/../../outside.sh")) is not None)
    check("rejects absolute path outside tests/vm/",
          raises_value_error(lambda: resolve_test_script(root, str(outside))) is not None)
    check("rejects tests/vm directory itself",
          raises_value_error(lambda: resolve_test_script(root, "tests/vm")) is not None)
    check("rejects nonexistent script inside tests/vm/",
          raises_value_error(lambda: resolve_test_script(root, "tests/vm/missing.sh")) is not None)

# parse_serial_output()
raw_ok = (
    "stty -echo cols 250 2>/dev/null; printf 'B%s\\n' a1b2c3d4; uname -r; printf 'E%s\\n' a1b2c3d4\r\n"
    "Ba1b2c3d4\r\n"
    "\x1b[32m6.12.0\x1b[0m\r\n"
    "Ea1b2c3d4\r\n"
    "root@main:~# "
)
out_ok, seen_ok = parse_serial_output(raw_ok, "a1b2c3d4")
check("serial parser extracts clean output with echo noise", seen_ok and out_ok == "6.12.0")

raw_empty = "Ba1b2c3d4\r\nEa1b2c3d4\r\n"
out_empty, seen_empty = parse_serial_output(raw_empty, "a1b2c3d4")
check("serial parser handles empty command output", seen_empty and out_empty == "")

raw_echo_only = (
    "printf 'Ba1b2c3d4\\n'; sleep 99; printf 'Ea1b2c3d4\\n'\r\n"
    "Ba1b2c3d4\r\n"
    "partial line\r\n"
)
out_timeout, seen_timeout = parse_serial_output(raw_echo_only, "a1b2c3d4")
check("serial parser flags missing end marker despite echo noise",
      not seen_timeout and out_timeout.strip() == "partial line")

out_stuck, seen_stuck = parse_serial_output("stuck waiting on stdin...", "deadbeef")
check("serial parser flags missing begin+end marker",
      not seen_stuck and "stuck waiting" in out_stuck)

print(f"{fails} failed")
sys.exit(fails > 0)
