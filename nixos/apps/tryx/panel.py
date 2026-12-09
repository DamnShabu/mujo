"""Control panel for the TRYX Panorama cooler display (legacy cm01 firmware, USB 18d1:2d04).

The display is an Android board. Commands go over its CDC-ACM serial interface,
spoken here through libusb (the user has uaccess on the USB node, not on
/dev/ttyACM*); media files go over ADB into /sdcard/pcMedia. Protocol: 0x5A-framed,
0x5B-escaped, big-endian length + "POST <cmd> 1\\r\\n" headers + JSON + sum-checksum.
While running it also streams CPU/GPU metrics, which the display's overlays read.

Started hidden at login by systemd.user.services.tryx-panel (nixos/apps/tryx.nix);
the launcher presents the same instance. The protocol helpers are pure and checked
offline by check.py; GTK and pyusb are imported only where needed.
"""

import json
import os
import subprocess
import threading
import time
from pathlib import Path

VID, PID = 0x18D1, 0x2D04
MEDIA_DIR = "/sdcard/pcMedia/"
PRESETS = [
    "Pre-set 1: Cooling delivery",
    "Pre-set 2: Migration",
    "Pre-set 3: Quantum time capsule",
    "Pre-set 4: Exo-Ecologies",
    "Pre-set 5: Racing",
    "Pre-set 6: Shuttle",
]
METRICS = [
    "CPU Temperature", "CPU Usage", "CPU Frequency",
    "GPU Temperature", "GPU Usage", "GPU Frequency", "GPU Power",
    "Memory Utilization", "Motherboard Temperature",
]
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".bmp", ".webp"}
STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "tryx-panel/state.json"
DEFAULTS = {"brightness": 75, "screen": True, "waterfall": False, "unit": "Celsius",
            "rotate": 0, "preset": PRESETS[0], "media": [], "metrics": ["CPU Temperature", "GPU Temperature"],
            "fans": True, "led_order": "RGB",
            # Asia Horse fans (yellower, slightly purple chips) past the TRYX fans' 6 LEDs,
            # "leds" of them per fan.
            "balance": {"1": {"from": 6, "gains": [1.0, 0.4, 0.8], "leds": 8}}}
ZONES = 4  # colours taken from the screen; each fan ring sweeps through all of them


# --- wire format -------------------------------------------------------------

def frame(cmd, body, seq):
    text = f"POST {cmd} 1\r\nContentType=json\r\nContentLength={len(body.encode())}\r\nAckNumber={seq}\r\n\r\n{body}".encode()
    raw = (len(text) + 5).to_bytes(2, "big") + text
    raw += bytes([sum(raw) & 0xFF])
    return b"\x5a" + raw.replace(b"\x5b", b"\x5b\x02").replace(b"\x5a", b"\x5b\x01") + b"\x5a"


def unframe(data):
    """(status, json body or None) of one reply frame, or None if it isn't one."""
    if len(data) < 4 or data[0] != 0x5A or data[-1] != 0x5A:
        return None
    raw = data[1:-1].replace(b"\x5b\x01", b"\x5a").replace(b"\x5b\x02", b"\x5b")
    head, _, body = raw[2:-1].decode(errors="replace").partition("\r\n\r\n")
    status = head.split("\r\n")[0].split(" ")[1:2]
    try:
        js = json.loads(body) if body else None
    except ValueError:
        js = None
    return (status[0] if status else "", js)


def screen_config(st):
    """waterBlockScreenId payload: a built-in preset, or the uploaded media in a loop."""
    cfg = {"Type": "Pre-set", "id": st["preset"]} if st["preset"] else \
        {"Type": "Custom", "id": "Customization", "media": st["media"]}
    cfg.update(screenMode="Full Screen", ratio="2:1",
               playMode="Loop" if len(st["media"]) > 1 and not st["preset"] else "Single",
               settings={"position": "Top", "color": "#FFFFFF", "align": "Left",
                         "filter": {"value": "", "opacity": 0}, "badges": []},
               sysinfoDisplay=st["metrics"][:3])
    return cfg


# --- host metrics ------------------------------------------------------------

def _read(path, default=0):
    try:
        return int(Path(path).read_text().split()[0])
    except (OSError, ValueError, IndexError):
        return default


def _hwmon(name):
    for h in Path("/sys/class/hwmon").glob("hwmon*"):
        try:
            if (h / "name").read_text().strip() == name:
                return h
        except OSError:
            pass
    return Path("/nonexistent")


class Metrics:
    def __init__(self):
        self.cpu, self.gpu, self.nvme = _hwmon("coretemp"), _hwmon("amdgpu"), _hwmon("nvme")
        self.busy = next(iter(Path("/sys/class/drm").glob("card*/device/gpu_busy_percent")), Path("/nonexistent"))
        self.cpus = sorted(Path("/sys/devices/system/cpu").glob("cpu[0-9]*/cpufreq/scaling_cur_freq"))
        self.last = None

    def sample(self):
        stat = [int(x) for x in Path("/proc/stat").read_text().split("\n")[0].split()[1:]]
        idle, total, load = stat[3] + stat[4], sum(stat), 0
        if self.last:
            load = round(100 * (1 - (idle - self.last[0]) / max(total - self.last[1], 1)))
        self.last = (idle, total)
        freqs = [_read(p) for p in self.cpus]
        mem = dict(line.split(":") for line in Path("/proc/meminfo").read_text().splitlines())
        kb = lambda k: int(mem[k].split()[0])  # noqa: E731
        total_m, used_m = kb("MemTotal") // 1024, (kb("MemTotal") - kb("MemAvailable")) // 1024
        return {
            "cpu": {"load": load, "temperature": _read(self.cpu / "temp1_input") / 1000,
                    "speedAverage": sum(freqs) // max(len(freqs), 1) // 1000, "voltage": 0,
                    "power": 0, "fanAverage": 0},  # RAPL is root-only, and stays so (power side channel)
            "gpu": {"load": _read(self.busy), "temperature": str(_read(self.gpu / "temp1_input") // 1000),
                    "speed": _read(self.gpu / "freq1_input") // 1_000_000, "voltage": _read(self.gpu / "in0_input") / 1000,
                    "power": _read(self.gpu / "power1_average") // 1_000_000, "fan": _read(self.gpu / "fan1_input")},
            "memory": {"load": round(100 * used_m / max(total_m, 1)), "speed": 0, "temperature": 0,
                       "total": total_m, "used": used_m},
            "motherboard": {"temperature": _read(self.nvme / "temp1_input") / 1000},
            "disk": {"load": 0, "used": 0, "total": 0, "temperature": _read(self.nvme / "temp1_input") // 1000,
                     "activity": 0, "readSpeed": 0, "writeSpeed": 0},
            "network": {"download": 0, "upload": 0},
            "fans": [],
            "timestamp": int(time.time() * 1000),
        }


# --- device ------------------------------------------------------------------

class Cooler:
    """One USB session; reconnects on the next call after an error."""

    def __init__(self):
        self.lock, self.dev, self.seq = threading.Lock(), None, 0

    def _open(self):
        import usb.core
        import usb.util
        dev = usb.core.find(idVendor=VID, idProduct=PID)
        if dev is None:
            raise OSError("cooler not found on USB")
        for i in (0, 1):
            if dev.is_kernel_driver_active(i):
                dev.detach_kernel_driver(i)
        usb.util.claim_interface(dev, 1)
        self.dev = dev

    def _read(self, timeout_ms):
        import usb.core
        buf, end = b"", time.monotonic() + timeout_ms / 1000
        while time.monotonic() < end:
            try:
                buf += bytes(self.dev.read(0x81, 16384, 100))
            except usb.core.USBTimeoutError:
                continue
            if len(buf) >= 2 and buf[0] == 0x5A and buf[-1] == 0x5A:
                break
        return buf

    def _drain(self):
        # Metrics frames get unrequested replies; drop them so they aren't
        # taken for the reply to the next command.
        import usb.core
        try:
            while self.dev.read(0x81, 16384, 10):
                pass
        except usb.core.USBTimeoutError:
            pass

    def send(self, cmd, payload=None, reply=True):
        body = "" if payload is None else json.dumps(payload, separators=(",", ":"))
        with self.lock:
            try:
                if self.dev is None:
                    self._open()
                self._drain()
                self.seq += 1
                self.dev.write(0x01, frame(cmd, body, self.seq), 2000)
                return unframe(self._read(1500)) if reply else None
            except Exception:
                self._close()
                raise

    def info(self):
        r = self.send("conn")
        if not r or not r[1]:
            raise OSError("no handshake reply")
        return r[1]

    def _close(self):
        import usb.util
        if self.dev is not None:
            usb.util.dispose_resources(self.dev)  # releases the claim, so reopening isn't EBUSY
        self.dev = None

    def reset(self):
        """Drop the USB session (e.g. after a suspend reset it); the next send reopens."""
        with self.lock:
            self._close()

    def show(self, st):
        """Send the screen config. The firmware starts a lone video only for playMode
        "Single", but loops it gaplessly only if playMode is "single" when the player
        finishes preparing; otherwise it reloads the file at the end (~1 s of black).
        So: start with "Single", switch to "single" while it prepares, and check over
        adb that the content became visible, which happens only if the switch landed
        inside that window. A miss falls back to plain "Single"."""
        cfg = screen_config(st)
        if cfg.get("playMode") != "Single" or not cfg["media"][0].lower().endswith(".mp4"):
            return self.send("waterBlockScreenId", cfg)
        for delay in (0.06, 0.12, 0.02, 0.25):
            self.send("waterBlockScreenId", cfg)
            time.sleep(delay)
            self.send("waterBlockScreenId", {**cfg, "playMode": "single"})
            time.sleep(1.5)
            if content_visible():
                return None
        return self.send("waterBlockScreenId", cfg)

    def apply(self, st):
        # Firmware (HomeUI.apk MsgReceiverManager/MainActivity): on a "power" event of
        # suspend/shutdown, or on USB disconnect / 60 s without data, it plays its
        # factory standby video at brightness 50 unless displayInSleep is false, in
        # which case it goes to brightness 0. displayInSleep lives in RAM, default
        # true, so send it every apply. "resume" re-arms the firmware's isScreenOn
        # flag, without which the next suspend/shutdown is ignored.
        self.send("displayInSleep", {"enable": False})
        self.send("power", {"event": "resume"})
        self.send("waterBlockScreen", {"enable": st["screen"]})
        self.send("brightness", {"value": st["brightness"]})
        self.send("temperature", {"value": st["unit"]})
        self.show(st)
        self.send("sysinfoDisplay", {"items": st["metrics"][:3]}, reply=False)
        self.send("waterfallMode", {"enable": st["waterfall"]})


def _adb_serial():
    out = subprocess.run(["adb", "devices"], capture_output=True, text=True).stdout
    return next((ln.split("\t")[0] for ln in out.splitlines()[1:]
                 if ln.endswith("\tdevice") and ln.startswith("BY")), None)


_adb_restarted = [0.0]


def adb(*args, check=True, text=True, timeout=30):
    sn = _adb_serial()
    if sn is None and time.monotonic() - _adb_restarted[0] > 30:
        # After a suspend the cooler's USB reset leaves the adb server without it;
        # only a server restart brings it back (at most every 30 s).
        _adb_restarted[0] = time.monotonic()
        subprocess.run(["adb", "kill-server"], capture_output=True)
        subprocess.run(["adb", "start-server"], capture_output=True)
        sn = _adb_serial()
    if sn is None:
        raise OSError("cooler not visible to adb")
    # A timeout: after a USB reset adb can hang forever, freezing the fan sync.
    return subprocess.run(["adb", "-s", sn, *args], capture_output=True, text=text, check=check, timeout=timeout).stdout


def screen_colors(raw, n=ZONES):
    """The n most distinct colours of one raw `screencap` frame (12- or 16-byte
    header, then RGBA), ordered by hue, and how much of the frame each covers
    (shares of its coloured pixels, summing to 1; a repeat fill-in gets 0). Sampled pixels go into 10° hue bins weighted
    by chroma², so vivid colours win over greys and skin tones; the heaviest bins at
    least 30° apart are taken first, then the next heaviest, so a one-hue scene
    still gives n shades. Each is pushed to full saturation, because a pale colour
    reads as white on LEDs, at its pixels' brightness. A (nearly) grey frame is white."""
    import colorsys
    w, h = int.from_bytes(raw[0:4], "little"), int.from_bytes(raw[4:8], "little")
    px = memoryview(raw)[len(raw) - w * h * 4:]
    step = 4 * max(1, w * h // 20000)
    bins = [[0] * 6 for _ in range(36)]  # r, g, b, weight, lum (weighted), pixels
    lum = chroma = k = 0
    for r, g, b in zip(px[0::step], px[1::step], px[2::step]):
        hi = max(r, g, b)
        c = hi - min(r, g, b)
        lum, chroma, k = lum + hi, chroma + c, k + 1
        if c < 12:
            continue
        a = bins[int(colorsys.rgb_to_hsv(r, g, b)[0] * 36) % 36]
        cc = c * c
        a[0], a[1], a[2], a[3], a[4] = a[0] + r * cc, a[1] + g * cc, a[2] + b * cc, a[3] + cc, a[4] + hi * cc
        a[5] += 1
    k = max(k, 1)
    if chroma < 12 * k:
        return [(round(255 * min(1.0, max(lum / k / 255 * 1.5, 0.08))),) * 3] * n, [1.0] + [0.0] * (n - 1)
    order = sorted((i for i in range(36) if bins[i][3]), key=lambda i: -bins[i][3])
    picked = []
    for i in order:
        if len(picked) < n and all(min(abs(i - j), 36 - abs(i - j)) >= 3 for j in picked):
            picked.append(i)
    picked += [i for i in order if i not in picked][:n - len(picked)]
    out, picked = [], sorted(picked)
    for i in picked:
        r, g, b, wt, hl, _ = bins[i]
        hue = colorsys.rgb_to_hsv(r / wt, g / wt, b / wt)[0]
        v = min(1.0, max(hl / wt / 255 * 1.2, 0.08))
        out.append(tuple(round(x * 255) for x in colorsys.hsv_to_rgb(hue, 1.0, v)))
    total = sum(bins[i][5] for i in picked)
    shares = [bins[i][5] / total for i in picked]
    return (out * n)[:n], (shares + [0.0] * n)[:n]  # fewer hues than n: repeat them, unlit


def ring(shares, size):
    """Colour index of each LED around one fan ring of `size` LEDs, in proportion to
    the colours' shares (largest remainder, ties to the most used), so the screen's
    main colour takes most of the ring and one under half an LED's worth drops out.
    Colours stay in order around it."""
    used = sorted((i for i, w in enumerate(shares) if w > 0), key=lambda i: -shares[i])
    if not used:
        return [0] * size
    total = sum(shares[i] for i in used)
    exact = {i: size * shares[i] / total for i in used}
    count = {i: int(exact[i]) for i in used}
    for i in sorted(used, key=lambda i: -(exact[i] % 1))[:size - sum(count.values())]:
        count[i] += 1
    return [i for i in sorted(used) for _ in range(count[i])]


ORDERS = ["RGB", "GRB", "BRG", "RBG", "GBR", "BGR"]


def reorder(rgb, order):
    """Bytes for fans whose LEDs take the channels in `order`. The TRYX and Asia
    Horse fans on the Aura headers are plain RGB; the knob is for other fans."""
    return tuple(rgb["RGB".index(ch)] for ch in order)


class Fans:
    """Motherboard ARGB (ASUS Aura) via the OpenRGB server in Direct mode, which,
    unlike liquidctl, does not save each colour to the controller."""

    def __init__(self):
        self.devs = None

    def set(self, colors, shares, balance=None, order="RGB"):
        """Spread `colors` around each fan ring by their `shares` (ring). `balance`
        ({"1": {"from": 6, "gains": [r, g, b], "leds": 8}}) corrects one ARGB
        header's LEDs from index `from` on, for fans whose chips render colours
        differently, and sets their LEDs per fan. Fans on a splitter share the first
        LEDs: on header 1 the TRYX fans show LEDs 0-5 (as do the first 6 of the Asia
        Horse chain), LEDs 6+ reach only the Asia Horse fans."""
        from openrgb import OpenRGBClient
        from openrgb.utils import DeviceType, RGBColor, ZoneType
        try:
            if self.devs is None:
                client = OpenRGBClient("127.0.0.1", 6742, "tryx-panel")
                devs = [d for d in client.devices if d.type == DeviceType.MOTHERBOARD]
                if not devs:
                    raise OSError("OpenRGB sees no motherboard RGB controller")
                for d in devs:
                    d.set_mode("direct")
                    for z in d.zones:
                        # ARGB headers start at 0 LEDs; more than are wired is harmless.
                        if z.type == ZoneType.LINEAR and not z.leds:
                            z.resize(60)
                    d.update()
                self.client, self.devs = client, devs
            plain = [RGBColor(*reorder(c, order)) for c in colors]
            for d in self.devs:
                out = []
                for z in d.zones:
                    hdr = z.name.rsplit(" ", 1)[-1] if "Header" in z.name else None
                    b = (balance or {}).get(hdr) or {"from": 0, "gains": [1.0, 1.0, 1.0]}
                    fixed = [RGBColor(*reorder(tuple(min(255, round(v * k)) for v, k in zip(c, b["gains"])), order))
                             for c in colors]
                    # LEDs below `from` are one ring shared by the fans on a splitter (the
                    # TRYX 6); the rest rings of `leds` counted from LED 0, as the longer
                    # chain (Asia Horse) starts there too.
                    first, per_fan = b["from"], b.get("leds", 8)
                    shared, own = ring(shares, first), ring(shares, per_fan)
                    out += [plain[shared[i]] if i < first else fixed[own[i % per_fan]] for i in range(len(z.leds))]
                d.set_colors(out, fast=True)
        except Exception:
            self.devs = None
            raise


def content_visible():
    view = adb("shell", "dumpsys", "activity", "top", check=False)
    return any("app:id/main_parent" in ln and "{" in ln and ln.split("{", 1)[1].split()[1].startswith("V")
               for ln in view.splitlines())


def list_media():
    return sorted(n for n in adb("shell", "ls", "-1", MEDIA_DIR, check=False).split() if not n.startswith("."))


def upload(path):
    """Push one file into the display's media folder. Every video is re-encoded to
    the panel's 2240x1080 (cover + center crop) H.264: the cooler's player shows
    black on heavy files, e.g. 1440p at 33 Mbit/s."""
    src = Path(path)
    if src.suffix.lower() in IMAGE_EXT:
        name = src.stem.replace(" ", "_") + src.suffix.lower()
        adb("push", str(src), MEDIA_DIR + name, timeout=None)
        return name
    name = src.stem.replace(" ", "_") + ".mp4"
    # On disk, not the RAM-backed runtime dir: the chained file is up to 1 GB.
    tmp = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache"))
    tmp.mkdir(parents=True, exist_ok=True)
    out = tmp / f"tryx-{name}"
    looped = out.with_name(f"tryx-loop-{name}")
    try:
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(src), "-an", "-c:v", "libx264",
                        "-preset", "fast", "-crf", "20", "-maxrate", "12M", "-bufsize", "24M",
                        "-pix_fmt", "yuv420p", "-movflags", "faststart",
                        "-vf", "scale=2240:1080:force_original_aspect_ratio=increase,crop=2240:1080",
                        str(out)], check=True, capture_output=True)
        loop_file(out, looped)
        adb("push", str(looped), MEDIA_DIR + name, timeout=None)
    finally:
        out.unlink(missing_ok=True)
        looped.unlink(missing_ok=True)
    return name


def repeats(duration, size, seconds=600, max_bytes=1 << 30):
    """How many copies of a clip to chain into one file: about `seconds` long, at
    most `max_bytes`, at least one."""
    return max(1, min(round(seconds / max(duration, 0.1)), max_bytes // max(size, 1)))


def loop_file(src, dst):
    """Chain copies of an encoded clip into one file, without re-encoding. The
    cooler's player loops by seeking to 0 at the end of the file, which blanks
    the screen for ~2 frames; within the chain the copies play through, so that
    blink comes once per ~10 minutes, not once per loop of a short clip."""
    duration = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                     "-of", "csv=p=0", str(src)], capture_output=True, text=True, check=True).stdout)
    n = repeats(duration, src.stat().st_size)
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-stream_loop", str(n - 1), "-i", str(src),
                    "-c", "copy", "-movflags", "faststart", str(dst)], check=True, capture_output=True)


def load_state():
    try:
        return {**DEFAULTS, **json.loads(STATE.read_text())}
    except (OSError, ValueError):
        return dict(DEFAULTS)


def save_state(st):
    STATE.parent.mkdir(parents=True, exist_ok=True)
    STATE.write_text(json.dumps(st, indent=1))


# --- UI ----------------------------------------------------------------------

def main():
    import sys

    import gi
    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gio, GLib, Gtk

    cooler, metrics, fans, st = Cooler(), Metrics(), Fans(), load_state()
    power = {"off": False}  # set between logind's PrepareForSleep/Shutdown and resume

    def bg(fn, done=None):
        """Run fn off the UI thread; done(result, error) back on it."""
        def run():
            try:
                res, err = fn(), None
            except Exception as e:  # noqa: BLE001 - shown to the user
                res, err = None, e
            if done:
                GLib.idle_add(lambda: done(res, err) and False)
        threading.Thread(target=run, daemon=True).start()

    def pump():
        # Re-apply after a reconnect (cooler replugged, PC woke up) so the display
        # never sits on its "waiting for PC" screen.
        applied = False
        awake = time.clock_gettime(time.CLOCK_BOOTTIME)
        while True:
            now = time.clock_gettime(time.CLOCK_BOOTTIME)
            if now - awake > 15:
                # Resumed from suspend (boot time counts sleep, the loop ticks every
                # 1-5 s): both USB devices were reset, so reopen and re-apply all.
                cooler.reset()
                fans.devs = None
                applied = False
            awake = now
            if power["off"]:
                applied = False  # re-apply everything (brightness too) once awake
                time.sleep(1)
                continue
            try:
                if not applied:
                    cooler.apply(st)
                    cooler.send("spec", {"cpu": cpu_name(), "gpu": gpu_name()})
                    applied = True
                    GLib.idle_add(set_status, "Connected")
                cooler.send("all", metrics.sample(), reply=False)
            except Exception as e:  # noqa: BLE001
                applied = False
                GLib.idle_add(set_status, f"Disconnected: {e}")
                time.sleep(4)
            time.sleep(1)

    def power_guard():
        # Blank the display before suspend/poweroff: logind waits on a "delay" inhibitor
        # until it's released. Resume (or a cancelled shutdown) clears power["off"] and
        # pump() re-applies; power-on is just the first apply at login.
        bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
        lock = {}

        def inhibit():
            res, fds = bus.call_with_unix_fd_list_sync(
                "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
                "Inhibit", GLib.Variant("(ssss)", ("sleep:shutdown", "Cooler display",
                                                   "Turn the cooler screen off", "delay")),
                GLib.VariantType("(h)"), Gio.DBusCallFlags.NONE, -1, None, None)
            lock["fd"] = fds.get(res.unpack()[0])

        def release(*_):
            if "fd" in lock:
                os.close(lock.pop("fd"))

        def on_signal(_conn, _sender, _path, _iface, name, params):
            if params.unpack()[0]:
                power["off"] = True
                # What the vendor app sends: the firmware blanks the screen and
                # stays blank through the USB disconnect that follows (see apply).
                event = "suspend" if name == "PrepareForSleep" else "shutdown"
                bg(lambda: cooler.send("power", {"event": event}), release)
            else:
                power["off"] = False
                if "fd" not in lock:
                    inhibit()

        for name in ("PrepareForSleep", "PrepareForShutdown"):
            bus.signal_subscribe("org.freedesktop.login1", "org.freedesktop.login1.Manager", name,
                                 "/org/freedesktop/login1", None, Gio.DBusSignalFlags.NONE, on_signal)
        inhibit()

    def ambient():
        # One thread samples the screen (~0.3/s: a raw screencap is 9.7 MB over adb),
        # this one fades the fans toward it at 25 Hz while changing, then sleeps.
        # Per colour: r, g, b, share; shares fade too, so LEDs move between colours smoothly.
        target, cur, sent = [(0, 0, 0, 0)] * ZONES, [[0.0] * 4 for _ in range(ZONES)], None
        wake = threading.Event()

        def sample():
            while True:
                if not st["fans"] or power["off"]:
                    time.sleep(1)
                    continue
                try:
                    colors, shares = screen_colors(adb("exec-out", "screencap", text=False))
                    new = [(*c, w) for c, w in zip(colors, shares)]
                    if new != target:
                        target[:] = new
                        wake.set()
                    time.sleep(2)
                except Exception as e:  # noqa: BLE001
                    GLib.idle_add(set_fan_status, f"Screen: {e}")
                    time.sleep(5)
        threading.Thread(target=sample, daemon=True).start()
        while True:
            wake.clear()
            if not st["fans"] or power["off"]:
                wake.wait(1)
                continue
            tgt = list(target)
            settled = all(abs(c - t) < 0.005 for cz, tz in zip(cur, tgt) for c, t in zip(cz, tz))
            if settled:
                cur[:] = [list(tz) for tz in tgt]
            else:
                cur[:] = [[c + (t - c) * 0.1 for c, t in zip(cz, tz)] for cz, tz in zip(cur, tgt)]
            rgb = [tuple(round(c) for c in cz[:3]) for cz in cur]
            shares = [round(cz[3], 2) for cz in cur]
            key = (rgb, shares, json.dumps(st["balance"]), st["led_order"])
            if key == sent and settled:
                wake.wait(0.5)
                continue
            if key != sent:
                try:
                    fans.set(rgb, shares, st["balance"], st["led_order"])
                    if sent is None:
                        GLib.idle_add(set_fan_status, "Following the screen")
                    sent = key
                except Exception as e:  # noqa: BLE001
                    sent = None
                    GLib.idle_add(set_fan_status, f"OpenRGB: {e}")
                    time.sleep(5)
                    continue
            time.sleep(0.04)

    def set_fan_status(text):
        if "fans" in ui:
            ui["fans"].set_subtitle(text)

    app = Adw.Application(application_id="dev.mujo.TryxPanel", flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)
    ui = {}

    def set_status(text):
        if "status" in ui:
            ui["status"].set_subtitle(text)

    def changed(key, value, cmd=None, payload=None):
        st[key] = value
        save_state(st)
        if cmd:
            bg(lambda: cooler.send(cmd, payload), lambda r, e: e and toast(f"{cmd}: {e}"))

    def toast(text):
        ui["toasts"].add_toast(Adw.Toast(title=str(text)))
        return True

    def apply_screen():
        save_state(st)
        bg(lambda: cooler.show(st), lambda r, e: toast(e or "Applied"))

    def build():
        win = Adw.ApplicationWindow(application=app, title="Cooler display", default_width=460, default_height=720)
        win.set_hide_on_close(True)
        ui["toasts"] = Adw.ToastOverlay()
        page = Adw.PreferencesPage()
        view = Adw.ToolbarView(content=page)
        view.add_top_bar(Adw.HeaderBar())
        ui["toasts"].set_child(view)
        win.set_content(ui["toasts"])

        g = Adw.PreferencesGroup(title="Display")
        page.add(g)
        ui["status"] = Adw.ActionRow(title="TRYX Panorama", subtitle="Connecting…")
        g.add(ui["status"])

        sw = Adw.SwitchRow(title="Background", subtitle="Off leaves only the metrics on black", active=st["screen"])
        sw.connect("notify::active", lambda w, _: changed("screen", w.get_active(), "waterBlockScreen", {"enable": w.get_active()}))
        g.add(sw)

        row = Adw.ActionRow(title="Brightness")
        scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 5)
        scale.set_value(st["brightness"])
        scale.set_hexpand(True)
        scale.set_draw_value(True)
        timer = {}

        def on_scale(w):
            # Debounced: a drag would otherwise queue dozens of USB writes.
            if timer.get("id"):
                GLib.source_remove(timer["id"])
            v = int(w.get_value())
            timer["id"] = GLib.timeout_add(150, lambda: (timer.pop("id"), changed("brightness", v, "brightness", {"value": v})) and False)
        scale.connect("value-changed", on_scale)
        row.add_suffix(scale)
        g.add(row)

        wf = Adw.SwitchRow(title="Waterfall mode", subtitle="Content flows over the curved edge", active=st["waterfall"])
        wf.connect("notify::active", lambda w, _: changed("waterfall", w.get_active(), "waterfallMode", {"enable": w.get_active()}))
        g.add(wf)

        units = ["Celsius", "Fahrenheit"]
        unit = Adw.ComboRow(title="Temperature unit", model=Gtk.StringList.new(units), selected=units.index(st["unit"]))
        unit.connect("notify::selected", lambda w, _: changed("unit", units[w.get_selected()], "temperature", {"value": units[w.get_selected()]}))
        g.add(unit)

        degs = [0, 90, 180, 270]
        rot = Adw.ComboRow(title="Rotation", subtitle="Takes effect after the display restarts",
                           model=Gtk.StringList.new([f"{d}°" for d in degs]), selected=degs.index(st["rotate"]))

        def on_rot(w, _):
            d = degs[w.get_selected()]
            if d != st["rotate"]:
                changed("rotate", d, "rotate", {"degree": d})

        def got_rot(out, err):
            # The display keeps its own orientation; show that, not our last guess.
            d = int(out.strip() or 0) if not err and out.strip().isdigit() else st["rotate"]
            st["rotate"] = d if d in degs else 0
            rot.set_selected(degs.index(st["rotate"]))
            rot.connect("notify::selected", on_rot)
        bg(lambda: adb("shell", "getprop", "persist.vendor.orientation"), got_rot)
        g.add(rot)
        restart = Gtk.Button(label="Restart display", valign=Gtk.Align.CENTER)
        restart.connect("clicked", lambda _: bg(lambda: adb("reboot"), lambda r, e: toast(e or "Restarting…")))
        rot.add_suffix(restart)

        fg = Adw.PreferencesGroup(title="Fans")
        page.add(fg)
        ui["fans"] = Adw.SwitchRow(title="Follow the screen", subtitle="RGB fans take the colour of what is playing",
                                   active=st["fans"])
        ui["fans"].connect("notify::active", lambda w, _: changed("fans", w.get_active()))
        fg.add(ui["fans"])
        order = Adw.ComboRow(title="LED colour order", subtitle="Change this if the fans show the wrong colour",
                             model=Gtk.StringList.new(ORDERS), selected=ORDERS.index(st["led_order"]))
        order.connect("notify::selected", lambda w, _: changed("led_order", ORDERS[w.get_selected()]))
        fg.add(order)
        for hdr in ("1", "2", "3"):
            exp = Adw.ExpanderRow(title=f"ARGB header {hdr} colour balance",
                                  subtitle="Match fans whose LEDs look different")
            bal = st["balance"].get(hdr, {"from": 0, "gains": [1.0, 1.0, 1.0]})

            def set_bal(hdr=hdr, **kw):
                cur = st["balance"].get(hdr, {"from": 0, "gains": [1.0, 1.0, 1.0]})
                changed("balance", {**st["balance"], hdr: {**cur, **kw}})
            start = Adw.SpinRow.new_with_range(0, 120, 1)
            start.set_title("From LED")
            start.set_subtitle("Earlier LEDs are shared with other fans and stay uncorrected")
            start.set_value(bal["from"])
            start.connect("notify::value", lambda w, _, set_bal=set_bal: set_bal(**{"from": int(w.get_value())}))
            exp.add_row(start)
            leds = Adw.SpinRow.new_with_range(1, 60, 1)
            leds.set_title("LEDs per fan")
            leds.set_subtitle("Sets how the screen's colours wrap around each fan from that LED on")
            leds.set_value(bal.get("leds", 8))
            leds.connect("notify::value", lambda w, _, set_bal=set_bal: set_bal(leds=int(w.get_value())))
            exp.add_row(leds)
            for i, ch in enumerate(("Red", "Green", "Blue")):
                r = Adw.ActionRow(title=ch)
                sc = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 1, 0.05)
                sc.set_value(bal["gains"][i])
                sc.set_hexpand(True)
                sc.set_draw_value(True)

                def on_gain(w, hdr=hdr, i=i, set_bal=set_bal):
                    g = list(st["balance"].get(hdr, {"gains": [1.0, 1.0, 1.0]})["gains"])
                    g[i] = round(w.get_value(), 2)
                    set_bal(gains=g)
                sc.connect("value-changed", on_gain)
                r.add_suffix(sc)
                exp.add_row(r)
            fg.add(exp)

        # Content: a preset or the uploaded media.
        c = Adw.PreferencesGroup(title="Content")
        page.add(c)
        choices = PRESETS + ["My media"]
        content = Adw.ComboRow(title="Show", model=Gtk.StringList.new(choices),
                               selected=choices.index(st["preset"]) if st["preset"] else len(PRESETS))

        def on_content(w, _):
            i = w.get_selected()
            st["preset"] = PRESETS[i] if i < len(PRESETS) else ""
            if st["preset"] or st["media"]:
                apply_screen()
        content.connect("notify::selected", on_content)
        c.add(content)

        metric_row = Adw.ExpanderRow(title="Overlay metrics", subtitle="Up to three")
        checks = {}

        def on_metric(btn, name):
            on = [m for m in METRICS if checks[m].get_active()]
            if len(on) > 3:
                btn.set_active(False)
                return toast("At most three")
            st["metrics"] = on
            save_state(st)
            def send():
                cooler.show(st)
                cooler.send("sysinfoDisplay", {"items": on}, reply=False)
            bg(send)
        for m in METRICS:
            r = Adw.ActionRow(title=m)
            checks[m] = Gtk.CheckButton(active=m in st["metrics"], valign=Gtk.Align.CENTER)
            checks[m].connect("toggled", on_metric, m)
            r.add_prefix(checks[m])
            r.set_activatable_widget(checks[m])
            metric_row.add_row(r)
        c.add(metric_row)

        mg = Adw.PreferencesGroup(title="My media", description="Videos (any format, converted to mp4) or images. Ticked files play, in a loop if several.")
        page.add(mg)
        add = Gtk.Button(label="Upload…")
        refresh = Gtk.Button(label="Refresh", css_classes=["flat"])
        box = Gtk.Box(spacing=6)
        box.append(refresh)
        box.append(add)
        mg.set_header_suffix(box)
        ui["media_rows"] = []

        def show_media(names, err):
            for r in ui["media_rows"]:
                mg.remove(r)
            ui["media_rows"] = []
            if err:
                return toast(err)
            st["media"] = [n for n in st["media"] if n in names]
            for n in names:
                r = Adw.ActionRow(title=n)
                ck = Gtk.CheckButton(active=n in st["media"], valign=Gtk.Align.CENTER)
                ck.connect("toggled", lambda b, n=n: pick(n, b.get_active()))
                r.add_prefix(ck)
                r.set_activatable_widget(ck)
                rm = Gtk.Button(label="Delete", valign=Gtk.Align.CENTER, css_classes=["flat", "destructive-action"])
                rm.connect("clicked", lambda _, n=n: delete(n))
                r.add_suffix(rm)
                mg.add(r)
                ui["media_rows"].append(r)

        def pick(n, on):
            st["media"] = [m for m in st["media"] if m != n] + ([n] if on else [])
            st["preset"] = ""
            content.set_selected(len(PRESETS))
            if st["media"]:
                apply_screen()

        def delete(n):
            dlg = Adw.AlertDialog(heading=f"Delete {n}?", body="It is removed from the cooler.")
            dlg.add_response("cancel", "Cancel")
            dlg.add_response("delete", "Delete")
            dlg.set_response_appearance("delete", Adw.ResponseAppearance.DESTRUCTIVE)

            def answered(d, res):
                if d.choose_finish(res) == "delete":
                    st["media"] = [m for m in st["media"] if m != n]
                    bg(lambda: (cooler.send("mediaDelete", {"include": [n]}), list_media())[1], show_media)
            dlg.choose(win, None, answered)

        def reload():
            bg(list_media, show_media)
        refresh.connect("clicked", lambda _: reload())

        def on_add(_):
            dlg = Gtk.FileDialog(title="Upload to cooler")
            f = Gtk.FileFilter(name="Images and videos")
            f.add_mime_type("video/*")
            f.add_mime_type("image/*")
            store = Gio.ListStore.new(Gtk.FileFilter)
            store.append(f)
            dlg.set_filters(store)

            def opened(d, res):
                try:
                    files = d.open_multiple_finish(res)
                except GLib.Error:
                    return
                paths = [files.get_item(i).get_path() for i in range(files.get_n_items())]
                toast(f"Uploading {len(paths)} file(s)…")

                def work():
                    names = [upload(p) for p in paths]
                    return names, list_media()

                def done(res, err):
                    if err:
                        return toast(f"Upload failed: {err}")
                    names, all_names = res
                    st["media"] = list(dict.fromkeys(st["media"] + names))
                    st["preset"] = ""
                    content.set_selected(len(PRESETS))
                    show_media(all_names, None)
                    apply_screen()
                bg(work, done)
            dlg.open_multiple(win, None, opened)
        add.connect("clicked", on_add)
        reload()
        return win

    def on_cmd(app, cmdline):
        if "win" not in ui:
            ui["win"] = build()
            app.hold()  # keep streaming metrics with the window closed
            threading.Thread(target=pump, daemon=True).start()
            threading.Thread(target=ambient, daemon=True).start()
            power_guard()
            if "--hidden" in cmdline.get_arguments():
                return 0
        ui["win"].present()
        return 0

    app.connect("command-line", on_cmd)
    return app.run(sys.argv)


def cpu_name():
    for line in Path("/proc/cpuinfo").read_text().splitlines():
        if line.startswith("model name"):
            return line.split(":", 1)[1].strip()
    return "CPU"


def gpu_name():
    for p in Path("/sys/class/drm").glob("card*/device/product_name"):
        try:
            return p.read_text().strip()
        except OSError:
            pass
    return "AMD Radeon" if _hwmon("amdgpu").exists() else "GPU"


if __name__ == "__main__":
    raise SystemExit(main())
