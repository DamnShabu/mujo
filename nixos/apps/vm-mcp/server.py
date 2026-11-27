"""MCP server for booting, inspecting, and driving mujo's tests/vm/ QEMU VMs."""

from __future__ import annotations

import asyncio
import atexit
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from collections.abc import AsyncIterator, Mapping
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

try:
    from mcp.server.mcpserver import Context, Image, MCPServer
    from mcp.server.mcpserver.exceptions import ToolError
except ImportError:  # pragma: no cover - allows offline check.py without mcp
    Context = Image = MCPServer = ToolError = None  # type: ignore[assignment,misc]

STATE_ROOT = Path("/tmp/mujo-vm-mcp")
VM_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

_OSC_RE = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
_CSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
_ESC_RE = re.compile(r"\x1b[\x20-\x7e]")
_CTRL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")


def clean(text: str) -> str:
    """Strip terminal escape sequences and control characters, keeping \\n and \\t."""
    text = _OSC_RE.sub("", text)
    text = _CSI_RE.sub("", text)
    text = _ESC_RE.sub("", text)
    return _CTRL_RE.sub("", text)


def _clean_json(val: Any) -> Any:
    """Recursively strip terminal control sequences from JSON string values."""
    if isinstance(val, str):
        return clean(val)
    if isinstance(val, list):
        return [_clean_json(v) for v in val]
    if isinstance(val, dict):
        return {clean(k) if isinstance(k, str) else k: _clean_json(v) for k, v in val.items()}
    return val


def validate_vm_name(name: str) -> str:
    """Ensure a VM name is a safe single directory component."""
    if not isinstance(name, str) or not VM_NAME_RE.match(name):
        raise ValueError(f"Invalid VM name {name!r}: expected [A-Za-z0-9][A-Za-z0-9._-]{{0,63}}.")
    return name


def _load_keymap() -> Mapping[str, Any]:
    from vncdotool.client import KEYMAP

    return KEYMAP


def validate_key_combos(combos: list[str], keymap: Mapping[str, Any] | None = None) -> list[str]:
    """Validate vncdo key combos (each token in KEYMAP or a single character)."""
    if not combos:
        raise ValueError("combos must not be empty.")
    if keymap is None:
        keymap = _load_keymap()
    bad: list[str] = []
    for combo in combos:
        if not isinstance(combo, str) or not combo:
            bad.append(repr(combo))
            continue
        if len(combo) == 1:
            continue
        for tok in combo.split("-"):
            if not tok or (tok not in keymap and len(tok) != 1):
                bad.append(f"{tok!r} (in {combo!r})")
    if bad:
        valid = ", ".join(sorted(keymap.keys()))
        raise ValueError(
            f"Unknown key token(s): {', '.join(bad)}. "
            f"Valid KEYMAP names: {valid} (or any single character)."
        )
    return combos


def format_timed_line(elapsed_ms: float, delta_ms: float, text: str) -> str:
    """Format a test output line with [+mm:ss Δs] timing."""
    total_s = max(0, int(elapsed_ms // 1000))
    mm, ss = divmod(total_s, 60)
    delta_s = max(0.0, delta_ms) / 1000.0
    return f"[+{mm:02d}:{ss:02d} Δ{delta_s:.1f}s] {text}"


def resolve_test_script(repo_root: Path, script: str) -> Path:
    """Resolve script and ensure it is an existing file inside tests/vm/."""
    if not isinstance(script, str) or not script:
        raise ValueError("Refusing: script path must be non-empty.")
    vm_root = (repo_root / "tests" / "vm").resolve()
    candidate = (repo_root / script).resolve()
    if candidate == vm_root or not candidate.is_relative_to(vm_root):
        raise ValueError(f"Refusing: script must be inside tests/vm/ (got {script!r}).")
    if not candidate.is_file():
        raise ValueError(f"Test script not found: {script!r}.")
    return candidate


def parse_serial_output(raw: str, marker: str) -> tuple[str, bool]:
    """Extract output between B<marker> and E<marker> lines, ignoring command echo noise."""
    text = raw.replace("\r\n", "\n").replace("\r", "")
    esc = re.escape(marker)
    begin_matches = list(re.finditer(rf"(?:^|\n)B{esc}\n", text))
    if not begin_matches:
        return clean(text[-3000:]), False
    after_begin = text[begin_matches[-1].end():]
    end_match = re.search(rf"(?:^|\n)E{esc}(?:\n|$)", after_begin)
    if not end_match:
        return clean(after_begin[-3000:]), False
    return clean(after_begin[: end_match.start()]), True


def _tail_file(path: Path, max_lines: int = 40) -> str:
    try:
        lines = path.read_text(errors="replace").splitlines()
        return clean("\n".join(lines[-max_lines:])).strip()
    except OSError:
        return "(log unavailable)"


def _pgid_pids(pgid: int) -> list[int]:
    """Return all live PIDs in the given process group using /proc."""
    pids: list[int] = []
    try:
        entries = os.listdir("/proc")
    except OSError:
        return pids
    for entry in entries:
        if not entry.isdigit():
            continue
        try:
            stat = Path(f"/proc/{entry}/stat").read_text()
            rparen = stat.rfind(")")
            if rparen < 0:
                continue
            fields = stat[rparen + 2:].split()
            if len(fields) >= 3 and int(fields[2]) == pgid:
                pids.append(int(entry))
        except (OSError, ValueError):
            continue
    return sorted(pids)


def _kill_group(pgid: int, proc: subprocess.Popen[Any] | None = None, timeout_s: float = 10.0) -> bool:
    """SIGTERM a process group this server started, then SIGKILL after timeout_s."""
    try:
        os.killpg(pgid, signal.SIGTERM)
    except ProcessLookupError:
        if proc is not None and proc.poll() is None:
            proc.wait(timeout=1)
        return False

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if proc is not None:
            proc.poll()
        try:
            os.killpg(pgid, 0)
        except ProcessLookupError:
            return False
        time.sleep(0.2)

    try:
        os.killpg(pgid, signal.SIGKILL)
    except ProcessLookupError:
        return False
    if proc is not None:
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
    return True


def _serial_exec_sync(
    sock_path: Path,
    command: str,
    timeout_s: float,
    unstick_on_timeout: bool = True,
) -> tuple[str, bool, int]:
    t0 = time.monotonic()
    marker = uuid.uuid4().hex[:8]
    end_cr = f"E{marker}\r\n".encode()
    end_lf = f"E{marker}\n".encode()

    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.connect(str(sock_path))
        sock.setblocking(False)
        while True:
            try:
                if not sock.recv(65536):
                    break
            except BlockingIOError:
                break
        sock.settimeout(0.5)
        cmd_line = f"stty -echo cols 250 2>/dev/null; printf '\\nB%s\\n' {marker}; {command}; printf 'E%s\\n' {marker}\n"
        sock.sendall(cmd_line.encode())

        buf = bytearray()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            if end_cr in buf or end_lf in buf:
                break
            try:
                chunk = sock.recv(65536)
                if not chunk:
                    break
                buf.extend(chunk)
            except socket.timeout:
                continue

        output, seen = parse_serial_output(buf.decode(errors="replace"), marker)
        if not seen and unstick_on_timeout:
            try:
                sock.sendall(b"\x03\n")
                time.sleep(0.3)
                sock.setblocking(False)
                while True:
                    try:
                        if not sock.recv(65536):
                            break
                    except BlockingIOError:
                        break
            except OSError:
                pass

    return output, seen, round((time.monotonic() - t0) * 1000)


def _qmp_exec_sync(sock_path: Path, execute: str, arguments: dict[str, Any] | None) -> dict[str, Any]:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(15.0)
        sock.connect(str(sock_path))
        f = sock.makefile("rw", encoding="utf-8", errors="replace")
        f.readline()  # greeting
        f.write(json.dumps({"execute": "qmp_capabilities"}) + "\n")
        f.flush()
        while True:
            line = f.readline()
            if not line:
                raise RuntimeError("QMP closed during handshake")
            msg = json.loads(line)
            if "return" in msg or "error" in msg:
                break
        cmd: dict[str, Any] = {"execute": execute}
        if arguments is not None:
            cmd["arguments"] = arguments
        f.write(json.dumps(cmd) + "\n")
        f.flush()
        while True:
            line = f.readline()
            if not line:
                raise RuntimeError("QMP closed waiting for reply")
            msg = json.loads(line)
            if "return" in msg or "error" in msg:
                return msg


def _vnc_screenshot_sync(sock_path: Path) -> bytes:
    from vncdotool import api

    fd, tmp_name = tempfile.mkstemp(suffix=".png")
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        with api.connect(str(sock_path), timeout=15) as client:
            client.captureScreen(str(tmp_path))
        return tmp_path.read_bytes()
    finally:
        tmp_path.unlink(missing_ok=True)


def _vnc_keys_sync(sock_path: Path, combos: list[str], delay_s: float) -> None:
    from vncdotool import api

    with api.connect(str(sock_path), timeout=15) as client:
        for i, combo in enumerate(combos):
            client.keyPress(combo)
            if delay_s > 0 and i < len(combos) - 1:
                client.pause(delay_s)


def _vnc_type_sync(sock_path: Path, text: str) -> None:
    from vncdotool import api

    with api.connect(str(sock_path), timeout=15) as client:
        for ch in text:
            if ch == "\r":
                continue
            if ch == "\n":
                client.keyPress("enter")
            elif ch == "\t":
                client.keyPress("tab")
            else:
                client.keyPress(ch)


def _vnc_mouse_sync(sock_path: Path, x: int, y: int, button: int | None) -> None:
    from vncdotool import api

    with api.connect(str(sock_path), timeout=15) as client:
        client.mouseMove(x, y)
        if button is not None:
            client.pause(0.05)
            client.mousePress(button)


@dataclass
class TestRun:
    script: str
    proc: subprocess.Popen[str]
    pgid: int
    log_path: Path
    start_time: float
    last_line_time: float
    end_time: float | None = None
    ok_count: int = 0
    fail_count: int = 0
    lines: list[str] = field(default_factory=list)
    exit_code: int | None = None
    reader_task: asyncio.Task[None] | None = None

    def is_running(self) -> bool:
        return self.proc.poll() is None and self.exit_code is None


@dataclass
class VmState:
    name: str
    dir: Path
    log_path: Path
    vm_proc: subprocess.Popen[bytes]
    pgid: int
    start_time: float
    ready_time: float | None = None
    phase: str = "building"
    serial_lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    test: TestRun | None = None
    cleaned: bool = False

    def refresh_phase(self) -> str:
        if self.vm_proc.poll() is not None:
            self.phase = "stopped"
        elif self.phase == "building" and (self.dir / "serial").exists():
            self.phase = "booting"
        return self.phase


def create_server(repo_root: Path):
    if MCPServer is None:
        raise RuntimeError("mcp package is required to run mujo-vm-mcp")

    vms: dict[str, VmState] = {}

    def _cleanup_all() -> None:
        for vm in list(vms.values()):
            if vm.cleaned:
                continue
            if vm.test is not None and vm.test.is_running():
                _kill_group(vm.test.pgid, vm.test.proc, timeout_s=3.0)
            if vm.vm_proc.poll() is None or _pgid_pids(vm.pgid):
                _kill_group(vm.pgid, vm.vm_proc, timeout_s=5.0)
            vm.phase = "stopped"
            vm.cleaned = True

    atexit.register(_cleanup_all)

    @asynccontextmanager
    async def lifespan(_server: MCPServer) -> AsyncIterator[None]:
        try:
            yield
        finally:
            await asyncio.to_thread(_cleanup_all)

    mcp = MCPServer("vm", lifespan=lifespan)

    def _elapsed_ms(t0: float) -> int:
        return round((time.monotonic() - t0) * 1000)

    def _require_vm(name: str, *, running: bool = True) -> VmState:
        try:
            validate_vm_name(name)
        except ValueError as exc:
            raise ToolError(str(exc)) from exc
        vm = vms.get(name)
        if vm is None:
            raise ToolError(f"Unknown VM {name!r}. Start it first with vm_start.")
        vm.refresh_phase()
        if running and vm.phase == "stopped":
            raise ToolError(f"VM {name!r} is stopped (exit {vm.vm_proc.returncode}).")
        return vm

    def _reject_if_testing(vm: VmState) -> None:
        if vm.test is not None and vm.test.is_running():
            raise ToolError(
                f"Refusing: test script {vm.test.script!r} is running on VM {vm.name!r} "
                "(serial and VNC are in use by the test). Use vm_test_status or vm_screenshot."
            )

    def _require_socket(vm: VmState, sock_name: str) -> Path:
        sock = vm.dir / sock_name
        if not sock.exists():
            raise ToolError(f"VM {vm.name!r} socket {sock} does not exist yet (phase: {vm.phase}).")
        return sock

    async def _watch_test(vm: VmState, run: TestRun) -> None:
        def _read_lines() -> None:
            assert run.proc.stdout is not None
            with run.log_path.open("w", encoding="utf-8", errors="replace") as logf:
                for raw in run.proc.stdout:
                    logf.write(raw)
                    logf.flush()
                    text = clean(raw.rstrip("\r\n")).rstrip()
                    if not text:
                        continue
                    now = time.monotonic()
                    elapsed_ms = (now - run.start_time) * 1000
                    delta_ms = (now - run.last_line_time) * 1000
                    run.last_line_time = now
                    if re.match(r"^ok\s", text):
                        run.ok_count += 1
                    elif re.match(r"^FAIL\s", text):
                        run.fail_count += 1
                    run.lines.append(format_timed_line(elapsed_ms, delta_ms, text))
            run.exit_code = run.proc.wait()
            run.end_time = time.monotonic()

        await asyncio.to_thread(_read_lines)

    @mcp.tool()
    async def vm_start(name: str = "main") -> dict[str, Any]:
        """Build and boot a tests/vm/gui.sh VM in its own process group and return immediately."""
        t0 = time.monotonic()
        try:
            validate_vm_name(name)
        except ValueError as exc:
            raise ToolError(str(exc)) from exc

        existing = vms.get(name)
        if existing is not None and existing.refresh_phase() != "stopped":
            raise ToolError(f"Refusing: VM {name!r} is already running (phase: {existing.phase}, pgid: {existing.pgid}).")

        vm_dir = STATE_ROOT / name
        vm_dir.mkdir(parents=True, exist_ok=True)
        for sock_name in ("qmp", "serial", "vnc"):
            (vm_dir / sock_name).unlink(missing_ok=True)
        log_path = vm_dir / "vm.log"
        log_file = log_path.open("wb")
        try:
            proc = subprocess.Popen(
                ["bash", "tests/vm/gui.sh", str(vm_dir)],
                cwd=str(repo_root),
                stdin=subprocess.DEVNULL,
                stdout=log_file,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
        finally:
            log_file.close()

        vm = VmState(
            name=name,
            dir=vm_dir,
            log_path=log_path,
            vm_proc=proc,
            pgid=proc.pid,
            start_time=time.monotonic(),
            phase="building",
        )
        vms[name] = vm
        return {
            "name": name,
            "dir": str(vm_dir),
            "pid": proc.pid,
            "pgid": proc.pid,
            "log_path": str(log_path),
            "phase": vm.phase,
            "elapsed_ms": _elapsed_ms(t0),
        }

    @mcp.tool()
    async def vm_wait_ready(ctx: Context, name: str = "main", timeout_s: float = 600.0) -> dict[str, Any]:
        """Wait for the VM to boot and lock its desktop session, sending progress every 2s."""
        t0 = time.monotonic()
        vm = _require_vm(name, running=False)
        if vm.phase == "stopped":
            tail = _tail_file(vm.log_path)
            raise ToolError(
                f"VM {name!r} exited early (code {vm.vm_proc.returncode}, elapsed_ms={_elapsed_ms(t0)}).\n"
                f"--- vm.log tail ---\n{tail}"
            )

        deadline = t0 + timeout_s
        while True:
            phase = vm.refresh_phase()
            if phase == "stopped":
                tail = _tail_file(vm.log_path)
                raise ToolError(
                    f"VM {name!r} exited early (code {vm.vm_proc.returncode}, elapsed_ms={_elapsed_ms(t0)}).\n"
                    f"--- vm.log tail ---\n{tail}"
                )

            elapsed_s = time.monotonic() - t0
            await ctx.report_progress(
                progress=round(elapsed_s, 1),
                total=timeout_s,
                message=f"{phase} ({elapsed_s:.0f}s)",
            )

            serial_sock = vm.dir / "serial"
            if serial_sock.exists():
                async with vm.serial_lock:
                    try:
                        out, seen, _ = await asyncio.to_thread(
                            _serial_exec_sync,
                            serial_sock,
                            "[ -e /run/user/1000/yami-locked ] && echo VM$((1))READY",
                            4.0,
                            False,
                        )
                        if seen and any(line.strip() == "VM1READY" for line in out.splitlines()):
                            vm.phase = "ready"
                            vm.ready_time = time.monotonic()
                            return {
                                "name": name,
                                "ready": True,
                                "boot_ms": round((vm.ready_time - vm.start_time) * 1000),
                                "elapsed_ms": _elapsed_ms(t0),
                            }
                    except OSError:
                        pass

            if time.monotonic() >= deadline:
                tail = _tail_file(vm.log_path)
                raise ToolError(
                    f"Timed out waiting for VM {name!r} after {timeout_s}s (phase: {vm.phase}, elapsed_ms={_elapsed_ms(t0)}).\n"
                    f"--- vm.log tail ---\n{tail}"
                )
            await asyncio.sleep(2.0)

    @mcp.tool()
    async def vm_list() -> dict[str, Any]:
        """List all VMs tracked by this server with phase, uptime, and process group PIDs."""
        t0 = time.monotonic()
        now = time.monotonic()
        items: list[dict[str, Any]] = []
        for vm in vms.values():
            phase = vm.refresh_phase()
            pids = [] if phase == "stopped" else _pgid_pids(vm.pgid)
            uptime_s = 0.0 if phase == "stopped" else round(now - vm.start_time, 1)
            items.append({
                "name": vm.name,
                "phase": phase,
                "uptime_s": uptime_s,
                "pids": pids,
            })
        return {"vms": items, "elapsed_ms": _elapsed_ms(t0)}

    @mcp.tool()
    async def vm_stop(name: str = "main") -> dict[str, Any]:
        """Stop a VM process group started by this server (SIGTERM, then SIGKILL after 10s)."""
        t0 = time.monotonic()
        vm = _require_vm(name, running=False)
        if vm.test is not None and vm.test.is_running():
            await asyncio.to_thread(_kill_group, vm.test.pgid, vm.test.proc, 5.0)
            if vm.test.reader_task is not None:
                await vm.test.reader_task
        forced = False
        if not vm.cleaned and (vm.vm_proc.poll() is None or _pgid_pids(vm.pgid)):
            forced = await asyncio.to_thread(_kill_group, vm.pgid, vm.vm_proc, 10.0)
        vm.phase = "stopped"
        vm.cleaned = True
        return {
            "name": name,
            "stopped": True,
            "forced_kill": forced,
            "elapsed_ms": _elapsed_ms(t0),
        }

    @mcp.tool(structured_output=False)
    async def vm_screenshot(name: str = "main") -> list[Any]:
        """Capture the VM framebuffer over VNC and return it as a PNG image."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        vnc_sock = _require_socket(vm, "vnc")
        try:
            png = await asyncio.to_thread(_vnc_screenshot_sync, vnc_sock)
        except Exception as exc:
            raise ToolError(clean(str(exc))) from exc
        meta = json.dumps({"name": name, "bytes": len(png), "elapsed_ms": _elapsed_ms(t0)})
        return [Image(data=png, format="png"), meta]

    @mcp.tool()
    async def vm_keys(name: str = "main", *, combos: list[str], delay_s: float = 0.3) -> dict[str, Any]:
        """Send a sequence of vncdo key combos (e.g. ['ctrl-alt-f2', 'super-return'])."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        _reject_if_testing(vm)
        try:
            validate_key_combos(combos)
        except ValueError as exc:
            raise ToolError(str(exc)) from exc
        vnc_sock = _require_socket(vm, "vnc")
        try:
            await asyncio.to_thread(_vnc_keys_sync, vnc_sock, combos, delay_s)
        except Exception as exc:
            raise ToolError(clean(str(exc))) from exc
        return {"name": name, "sent": combos, "elapsed_ms": _elapsed_ms(t0)}

    @mcp.tool()
    async def vm_type(name: str = "main", *, text: str) -> dict[str, Any]:
        """Type literal text into the VM over VNC."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        _reject_if_testing(vm)
        vnc_sock = _require_socket(vm, "vnc")
        try:
            await asyncio.to_thread(_vnc_type_sync, vnc_sock, text)
        except Exception as exc:
            raise ToolError(clean(str(exc))) from exc
        return {"name": name, "length": len(text), "elapsed_ms": _elapsed_ms(t0)}

    @mcp.tool()
    async def vm_mouse(name: str = "main", *, x: int, y: int, button: int | None = None) -> dict[str, Any]:
        """Move the VM mouse pointer to (x, y) over VNC and optionally click a button."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        _reject_if_testing(vm)
        if button is not None and (button < 1 or button > 8):
            raise ToolError(f"Invalid mouse button {button}: expected 1..8 or None.")
        vnc_sock = _require_socket(vm, "vnc")
        try:
            await asyncio.to_thread(_vnc_mouse_sync, vnc_sock, x, y, button)
        except Exception as exc:
            raise ToolError(clean(str(exc))) from exc
        return {"name": name, "x": x, "y": y, "button": button, "elapsed_ms": _elapsed_ms(t0)}

    @mcp.tool()
    async def vm_exec(name: str = "main", *, command: str, timeout_s: float = 60.0) -> dict[str, Any]:
        """Run a shell command as root over the VM serial console with marker framing."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        _reject_if_testing(vm)
        serial_sock = _require_socket(vm, "serial")
        async with vm.serial_lock:
            try:
                output, seen, duration_ms = await asyncio.to_thread(
                    _serial_exec_sync, serial_sock, command, timeout_s, True
                )
            except OSError as exc:
                raise ToolError(clean(str(exc))) from exc
        if not seen:
            raise ToolError(
                f"Serial command timed out on VM {name!r} after {timeout_s}s "
                f"(end_marker_seen=False, duration_ms={duration_ms}, elapsed_ms={_elapsed_ms(t0)}).\n"
                f"Partial output:\n{output}"
            )
        return {
            "name": name,
            "output": output,
            "duration_ms": duration_ms,
            "end_marker_seen": True,
            "elapsed_ms": _elapsed_ms(t0),
        }

    @mcp.tool()
    async def vm_qmp(name: str = "main", *, execute: str, arguments: dict[str, Any] | None = None) -> dict[str, Any]:
        """Send a QMP command to QEMU and return its JSON reply."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        qmp_sock = _require_socket(vm, "qmp")
        try:
            reply = await asyncio.to_thread(_qmp_exec_sync, qmp_sock, execute, arguments)
        except Exception as exc:
            raise ToolError(clean(str(exc))) from exc
        return {
            "name": name,
            "reply": _clean_json(reply),
            "elapsed_ms": _elapsed_ms(t0),
        }

    @mcp.tool()
    async def vm_run_test(name: str = "main", script: str = "tests/vm/gui-data-lock.sh") -> dict[str, Any]:
        """Run a tests/vm/ script against the running VM with per-line timing; returns immediately."""
        t0 = time.monotonic()
        vm = _require_vm(name)
        _reject_if_testing(vm)
        try:
            resolved = resolve_test_script(repo_root, script)
        except ValueError as exc:
            raise ToolError(str(exc)) from exc

        test_log = vm.dir / "test.log"
        proc = subprocess.Popen(
            ["bash", str(resolved), str(vm.dir)],
            cwd=str(repo_root),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
            bufsize=1,
            start_new_session=True,
        )
        now = time.monotonic()
        run = TestRun(
            script=script,
            proc=proc,
            pgid=proc.pid,
            log_path=test_log,
            start_time=now,
            last_line_time=now,
        )
        vm.test = run
        run.reader_task = asyncio.create_task(_watch_test(vm, run))
        return {
            "name": name,
            "script": script,
            "pid": proc.pid,
            "log_path": str(test_log),
            "elapsed_ms": _elapsed_ms(t0),
        }

    @mcp.tool()
    async def vm_test_status(name: str = "main") -> dict[str, Any]:
        """Return progress, counts, timed lines, screenshots, and exit code for a VM test run."""
        t0 = time.monotonic()
        vm = _require_vm(name, running=False)
        shots = sorted(str(p) for p in vm.dir.glob("*.png"))
        if vm.test is None:
            return {
                "name": name,
                "phase": "none",
                "script": None,
                "test_elapsed_ms": 0,
                "ok_count": 0,
                "fail_count": 0,
                "lines": [],
                "screenshots": shots,
                "exit_code": None,
                "elapsed_ms": _elapsed_ms(t0),
            }
        run = vm.test
        end = run.end_time if run.end_time is not None else time.monotonic()
        return {
            "name": name,
            "phase": "running" if run.is_running() else "finished",
            "script": run.script,
            "test_elapsed_ms": round((end - run.start_time) * 1000),
            "ok_count": run.ok_count,
            "fail_count": run.fail_count,
            "lines": list(run.lines),
            "screenshots": shots,
            "exit_code": run.exit_code,
            "elapsed_ms": _elapsed_ms(t0),
        }

    return mcp


def main() -> None:
    repo_root = Path.cwd().resolve()
    if not (repo_root / "tests" / "vm" / "gui.sh").is_file():
        print(
            f"mujo-vm-mcp: refusing to start: {repo_root / 'tests/vm/gui.sh'} not found (run from repo root).",
            file=sys.stderr,
        )
        sys.exit(1)
    signal.signal(signal.SIGTERM, lambda _sig, _frame: sys.exit(0))
    server = create_server(repo_root)
    server.run(transport="stdio")


if __name__ == "__main__":
    main()
