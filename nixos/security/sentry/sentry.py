"""mujo-sentry: hits against a locked session whose data key is in RAM.

Armed only while the screen is locked and the data is open (key in RAM).
Each suspicious act scores points, the score decays over time, and at the
threshold the key is wiped (mujo-data-sleep: programs frozen, key gone, the
session waits behind the lock screen for the password). Nothing is
powered off, so a broken or new keyboard costs at most one password.

Input is read for timing only: which key was pressed is never looked at.
"""

import glob
import os
import select
import statistics
import subprocess
import sys
import time

THRESHOLD = 100
DECAY = 10 / 60  # points per second
IDLE = 600  # locked this long with the key in RAM: suspend (which wipes it)
WINDOW = 5  # mouse motion is counted per 5-second slot
JIGGLE_SPAN = 180
JIGGLE_SLOTS = 24  # 2 of the last 3 minutes moving, with no key or click
N = 10  # samples a timing verdict needs
AUTH_FAIL_RE = r"pam_unix\((yami-lock|login):auth\): authentication failure"


def cv(xs):
    m = statistics.mean(xs)
    return statistics.pstdev(xs) / m if m > 0 else 0.0


class Scorer:
    """Robot-or-human, as game anti-cheat does it: timing statistics of key
    presses (speed, rhythm, hold times) and the shape of mouse motion
    (a burst of moves repeated exactly, bursts on a clock, motion for
    minutes without any key or click).
    Times are the kernel's event timestamps, in seconds. Key codes only pair
    a press with its release; they are never kept or logged."""

    def __init__(self):
        self.score = 0.0
        self.t = None
        self.why = []
        self.flights = {}  # dev -> recent press-to-press gaps
        self.last_press = {}  # dev -> time
        self.down = {}  # (dev, code) -> press time
        self.dwells = {}  # dev -> recent hold times
        self.slots = set()
        self.last_human = -1e9
        self.last_motion = -1e9
        self.bursts = []  # start times of motion after a pause
        self.cur = []  # the current burst's first moves
        self.sigs = []  # recent bursts' moves

    def hit(self, now, points, why):
        if self.t is not None:
            self.score = max(0.0, self.score - DECAY * (now - self.t))
        self.t = now
        self.score += points
        self.why.append(why)
        return self.score >= THRESHOLD

    def plugged(self, now, dev):
        """dev appeared while locked: wipe immediately."""
        return self.hit(now, THRESHOLD, "input device plugged in while locked")

    def key_down(self, now, dev, code):
        self.click(now)
        self.down[(dev, code)] = now
        fl = self.flights.setdefault(dev, [])
        last = self.last_press.get(dev)
        self.last_press[dev] = now
        if last is None or now - last > 1.5:
            fl.clear()
            return False
        fl.append(now - last)
        del fl[:-N]
        if len(fl) < N:
            return False
        if statistics.mean(fl) < 0.035:
            fl.clear()
            return self.hit(now, 100, "superhuman typing speed")
        if cv(fl) < 0.12:
            fl.clear()
            return self.hit(now, 60, "metronome typing rhythm")
        return False

    def key_up(self, now, dev, code):
        t = self.down.pop((dev, code), None)
        if t is None:
            return False
        dw = self.dwells.setdefault(dev, [])
        dw.append(now - t)
        del dw[:-N]
        if len(dw) < N:
            return False
        if statistics.mean(dw) < 0.012 or cv(dw) < 0.08:
            dw.clear()
            return self.hit(now, 60, "identical key hold times")
        return False

    def click(self, now):
        self.last_human = now
        self.slots.clear()
        self.bursts.clear()
        self.sigs.clear()

    def motion(self, now, dx=1, dy=0, dev=None):
        trip = False
        if now - self.last_motion > 1:
            # a new burst of motion after a pause: judge the last ones
            if self.cur:
                self.sigs.append(tuple(self.cur))
                del self.sigs[:-4]
                if len(self.sigs) == 4 and len(set(self.sigs)) == 1:
                    self.sigs.clear()
                    trip = self.hit(now, 60, "the same mouse move repeated exactly") or trip
            self.cur = []
            self.bursts.append(now)
            del self.bursts[:-7]
            if len(self.bursts) == 7:
                if cv([b - a for a, b in zip(self.bursts, self.bursts[1:])]) < 0.05:
                    self.bursts.clear()
                    trip = self.hit(now, 60, "mouse moves on a clock") or trip
        self.last_motion = now
        if len(self.cur) < 8:
            self.cur.append((dx, dy))
        self.slots.add(int(now // WINDOW))
        self.slots = {s for s in self.slots if now - s * WINDOW <= JIGGLE_SPAN}
        if len(self.slots) >= JIGGLE_SLOTS and now - self.last_human > JIGGLE_SPAN:
            self.slots.clear()
            trip = self.hit(now, 100, "mouse moving for minutes, never a key or click") or trip
        return trip

    def wrong_password(self, now):
        return self.hit(now, 40, "wrong password")


def main():
    import evdev
    from evdev import ecodes

    uid = sys.argv[1]
    locked_flag = f"/run/user/{uid}/yami-locked"

    def armed():
        key_in_ram = os.path.exists("/dev/mapper/data") and not os.path.exists("/run/mujo/data-locked")
        return os.path.exists(locked_flag) and key_in_ram

    def inputs():
        # not evdev.list_devices(): it wants write access, this reads only
        return glob.glob("/dev/input/event*")

    def log(msg):
        print(msg, flush=True)

    journal = subprocess.Popen(
        ["journalctl", "-f", "-n0", "-o", "cat", "--grep", AUTH_FAIL_RE],
        stdout=subprocess.PIPE, text=True)
    os.set_blocking(journal.stdout.fileno(), False)

    devs, known, sc, was, rel, failed = {}, set(), Scorer(), (False, False), {}, set()
    presses, reported = {}, 0.0
    MODS = {ecodes.KEY_LEFTSHIFT, ecodes.KEY_RIGHTSHIFT, ecodes.KEY_LEFTCTRL, ecodes.KEY_RIGHTCTRL,
            ecodes.KEY_LEFTALT, ecodes.KEY_RIGHTALT, ecodes.KEY_LEFTMETA, ecodes.KEY_RIGHTMETA}

    def wipe():
        log(f"key wiped: {', '.join(sc.why)}")
        subprocess.run(["systemctl", "start", "mujo-data-sleep.service"])

    while True:
        now = time.time()
        on = armed()
        # Locked with the key wiped (after a suspend): not scored, only
        # watched, for "the password stopped working after a wake": key
        # presses per device (counts, never which key), held modifiers, Caps
        # Lock. Presses from a keyboard and from keyd's virtual one both mean
        # every key arrived twice.
        diag = os.path.exists(locked_flag) and os.path.exists("/run/mujo/data-locked")
        if (on, diag) != was:
            for d in devs.values():
                d.close()
            devs.clear()
            sc = Scorer()
            known = set(inputs())
            presses.clear()
            was = (on, diag)
            log(f"armed, {len(known)} input devices" if on else "watching the lock screen's input" if diag else "disarmed")
        if diag and presses and now - reported >= 5:
            held, caps = set(), False
            for d in devs.values():
                try:
                    held |= {str(ecodes.KEY[c]) for c in d.active_keys() if c in MODS}
                    caps = caps or ecodes.LED_CAPSL in d.leds()
                except OSError:
                    pass
            log(f"locked, key wiped: presses per device {dict(presses)}; held {sorted(held) or 'none'}; caps lock {'on' if caps else 'off'}")
            presses.clear()
            reported = now
        if on or diag:
            for p in inputs():
                if p in devs:
                    continue
                try:
                    d = evdev.InputDevice(p)
                except OSError as e:
                    if p not in devs and p not in failed:
                        failed.add(p)
                        log(f"cannot read {p}: {e}")
                    continue
                caps = d.capabilities()
                if ecodes.EV_KEY not in caps and ecodes.EV_REL not in caps:
                    d.close()
                    continue
                devs[p] = d
                if on and p not in known:
                    known.add(p)
                    log(f"new input device while locked: {d.name}")
                    # keyd grabs every keyboard, so the new device's keys are invisible to us
                    if sc.plugged(now, p):
                        wipe()
            try:
                locked_for = time.time() - os.stat(locked_flag).st_mtime
            except OSError:
                locked_for = 0
            if on and locked_for >= IDLE:
                log(f"locked {int(locked_for)} s with the data key in RAM: suspending")
                subprocess.run(["systemctl", "suspend"])
                time.sleep(30)
                continue

        fds = {d.fd: d for d in devs.values()}
        r, _, _ = select.select([journal.stdout, *fds], [], [], 2)
        now = time.time()
        for f in r:
            if f is journal.stdout:
                for _ in journal.stdout.read().splitlines():
                    if on and sc.wrong_password(now):
                        wipe()
                continue
            d = fds[f]
            try:
                events = list(d.read())
            except OSError:
                devs.pop(d.path, None)
                continue
            if diag:
                n = sum(1 for e in events if e.type == ecodes.EV_KEY and e.value == 1 and e.code < ecodes.BTN_MISC)
                if n:
                    presses[d.name] = presses.get(d.name, 0) + n
                continue
            for e in events:
                t = e.timestamp()
                trip = False
                if e.type == ecodes.EV_KEY and e.code >= ecodes.BTN_MISC:
                    if e.value == 1:
                        sc.click(t)
                elif e.type == ecodes.EV_KEY and e.value == 1:
                    trip = sc.key_down(t, d.path, e.code)
                elif e.type == ecodes.EV_KEY and e.value == 0:
                    trip = sc.key_up(t, d.path, e.code)
                elif e.type == ecodes.EV_REL and e.code in (ecodes.REL_X, ecodes.REL_Y):
                    m = rel.setdefault(d.path, [0, 0])
                    m[e.code == ecodes.REL_Y] += e.value
                elif e.type == ecodes.EV_SYN and rel.get(d.path, [0, 0]) != [0, 0]:
                    trip = sc.motion(t, *rel.pop(d.path), dev=d.path)
                if trip:
                    wipe()


if __name__ == "__main__":
    main()
