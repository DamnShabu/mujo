# Offline self-check for panel.py's wire format: python3 nixos/apps/tryx/check.py
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from panel import DEFAULTS, PRESETS, frame, repeats, ring, reorder, screen_colors, screen_config, unframe  # noqa: E402

failed = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        failed.append(name)


# Byte-exact frame of the handshake, as the official app sends it.
f = frame("conn", "", 1)
check("frame markers", f[0] == 0x5A and f[-1] == 0x5A and 0x5A not in f[1:-1])
inner = f[1:-1].replace(b"\x5b\x01", b"\x5a").replace(b"\x5b\x02", b"\x5b")
check("length prefix", int.from_bytes(inner[:2], "big") == len(inner) - 3 + 5)
check("checksum", sum(inner[:-1]) & 0xFF == inner[-1])
check("request line", inner[2:].startswith(b"POST conn 1\r\nContentType=json\r\nContentLength=0\r\nAckNumber=1\r\n\r\n"))

# Payloads holding the marker bytes ('Z' and '[') must be escaped both ways.
f = frame("x", '{"a":"Z[Z"}', 2)
check("escapes markers", 0x5A not in f[1:-1] and b"\x5b\x01" in f and b"\x5b\x02" in f)

# A reply captured from the cooler, with an escaped '[' and 'Z' in it.
reply = (b'Z\x00\xf41 200\r\nAckNumber=0\r\nContentLength=180\r\nContentType=json\r\n\r\n{"attribute":[\x02"Status"],'
         b'"productId":"cm01","sn":"BY[\x01L1"}HZ')
r = unframe(reply)
check("reply status", r is not None and r[0] == "200")
check("reply body unescaped", r is not None and r[1] == {"attribute": ["Status"], "productId": "cm01", "sn": "BYZL1"})
check("not a frame", unframe(b"garbage") is None and unframe(b"") is None)

st = dict(DEFAULTS)
check("preset config", screen_config(st)["Type"] == "Pre-set" and screen_config(st)["id"] == PRESETS[0])
st.update(preset="", media=["a.mp4", "b.png"], metrics=["CPU Usage", "GPU Usage", "CPU Temperature", "GPU Temperature"])
c = screen_config(st)
check("custom config", c["Type"] == "Custom" and c["media"] == ["a.mp4", "b.png"] and c["playMode"] == "Loop")
check("at most three metrics", len(c["sysinfoDisplay"]) == 3)
st.update(media=["a.mp4"])
check("single media", screen_config(st)["playMode"] == "Single")



def screen_color(raw):
    return screen_colors(raw, 1)[0][0]


def shot(pixels, w=100, h=100):
    """A raw screencap: 16-byte header, then RGBA rows filled from `pixels` in turn."""
    body = b"".join(bytes([*pixels[i % len(pixels)], 255]) for i in range(w * h))
    return w.to_bytes(4, "little") + h.to_bytes(4, "little") + bytes(8) + body


check("red frame", screen_color(shot([(255, 0, 0)])) == (255, 0, 0))
r, g, b = screen_color(shot([(0, 0, 200), (90, 90, 90), (90, 90, 90)]))
check("hue beats grey", b > 2 * max(r, g))
r, g, b = screen_color(shot([(0, 0, 0)]))
check("black dims, never off", r == g == b and 0 < r < 40)
check("dark scene is dimmer", max(screen_color(shot([(60, 0, 0)]))) < max(screen_color(shot([(240, 0, 0)]))))
s16 = shot([(0, 255, 0)])
check("12-byte header", screen_color(s16[:8] + s16[12:]) == (0, 255, 0))

r, g, b = screen_color(shot([(200, 110, 60), (40, 40, 40)]))
check("muted orange comes out saturated", r > 2 * g and b < 10)
check("GRB order swaps red and green", reorder((255, 10, 0), "GRB") == (10, 255, 0))
four, shares = screen_colors(shot([(255, 0, 0)] * 5 + [(0, 255, 0), (0, 0, 255), (255, 255, 0), (60, 60, 60)]))
check("four distinct colours from the frame", four == [(255, 0, 0), (255, 255, 0), (0, 255, 0), (0, 0, 255)])
check("shares count pixels", [round(w, 2) for w in shares] == [0.63, 0.12, 0.12, 0.12])
blues, shares = screen_colors(shot([(0, 0, 255)] * 3 + [(0, 60, 255)]))
check("one-hue frame still gives shades", len(set(blues)) == 2 and shares[2:] == [0.0, 0.0])
check("most used colour takes most of the ring", ring([0.63, 0.12, 0.12, 0.12], 8) == [0, 0, 0, 0, 0, 1, 2, 3])
check("a sliver of colour drops out", ring([0.97, 0.01, 0.01, 0.01], 6) == [0] * 6)
check("no shares yet (fading in) still fills the ring", ring([0.0] * 4, 6) == [0] * 6)
check("unlit fill-ins get no LEDs", ring([0.5, 0.5, 0.0, 0.0], 6) == [0, 0, 0, 1, 1, 1])
check("ring shorter than the colours keeps the biggest", ring([0.1, 0.6, 0.3, 0.0], 2) == [1, 2])
check("30 s clip chains to 10 min", repeats(30.0, 45_000_000) == 20)
check("chain capped at 1 GB", repeats(30.0, 300_000_000) == 3)
check("long clip stays single", repeats(1200.0, 2_000_000_000) == 1)
check("RGB order is identity", reorder((1, 2, 3), "RGB") == (1, 2, 3))

sys.exit(1 if failed else 0)
