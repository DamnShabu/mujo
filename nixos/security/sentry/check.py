"""Self-check for mujo-sentry's robot-or-human scoring (no devices, no root).
Simulated humans must never trip; simulated scripts must."""

import math
import os
import random
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sentry import AUTH_FAIL_RE, Scorer  # noqa: E402

fails = 0
rnd = random.Random(7)


def check(name, ok):
    global fails
    print(("PASS " if ok else "FAIL ") + name)
    fails += not ok


def typing(sc, flight, dwell, n=40, t=1000.0):
    """n key presses; flight() and dwell() draw each gap and hold time."""
    trip = False
    for i in range(n):
        t += flight()
        trip = sc.key_down(t, "kbd", i % 30) or trip
        trip = sc.key_up(t + dwell(), "kbd", i % 30) or trip
    return trip


def human_flight():  # log-normal around ~180 ms, as keystroke studies find
    return rnd.lognormvariate(math.log(0.17), 0.45)


def human_dwell():
    return max(0.03, rnd.gauss(0.095, 0.03))


# humans
for k in range(20):
    if typing(Scorer(), human_flight, human_dwell):
        check(f"human typist #{k} never trips", False)
        break
else:
    check("20 simulated human typists never trip", True)
check("fast typist (~12 keys/s) never trips",
      not typing(Scorer(), lambda: rnd.lognormvariate(math.log(0.08), 0.35), human_dwell))

# scripts
check("injector at 200 keys/s trips", typing(Scorer(), lambda: 0.005, lambda: 0.002))
check("script at a steady 10 keys/s with fixed holds trips",
      typing(Scorer(), lambda: 0.1 + rnd.uniform(-0.002, 0.002), lambda: 0.05))
check("metronome rhythm alone does not trip",
      not typing(Scorer(), lambda: 0.1 + rnd.uniform(-0.002, 0.002), human_dwell, n=12))
check("fixed hold times alone do not trip",
      not typing(Scorer(), human_flight, lambda: 0.05, n=12))
# a script with human timings is not told apart by timing (it can replay a
# recorded human); it is caught at plug time
check("humanised script on an existing device: not caught by timing",
      not typing(Scorer(), human_flight, human_dwell))
check("a new input device plugged in while locked trips",
      Scorer().plugged(999, "kbd"))

# passwords and devices
sc = Scorer()
check("one or two wrong passwords do not trip", not sc.wrong_password(0) and not sc.wrong_password(5))
check("a third one trips", sc.wrong_password(10))
sc = Scorer()
sc.wrong_password(0)
sc.wrong_password(5)
check("a third one an hour later does not (decay)", not sc.wrong_password(3600))
check("auth regex matches yami-lock", bool(re.search(AUTH_FAIL_RE, "pam_unix(yami-lock:auth): authentication failure")))
check("auth regex matches login", bool(re.search(AUTH_FAIL_RE, "pam_unix(login:auth): authentication failure")))
check("auth regex ignores sudo", not re.search(AUTH_FAIL_RE, "pam_unix(sudo:auth): authentication failure"))


def human_mouse(sc, seconds, t=1000.0):
    """Moves toward random targets along a noisy curve, pausing in between,
    clicking now and then."""
    trip, end = False, t + seconds
    while t < end:
        dist, ang = rnd.uniform(50, 600), rnd.uniform(0, 2 * math.pi)
        steps = rnd.randint(15, 60)
        for i in range(steps):
            speed = math.sin(math.pi * (i + 0.5) / steps) * dist / steps * 1.6
            a = ang + rnd.gauss(0, 0.15)
            t += 0.008
            trip = sc.motion(t, round(speed * math.cos(a) + rnd.gauss(0, 1)),
                             round(speed * math.sin(a) + rnd.gauss(0, 1))) or trip
        if rnd.random() < 0.3:
            sc.click(t)
        t += rnd.uniform(0.3, 4)
    return trip


def jiggler(sc, seconds, period, t=1000.0):
    trip = False
    for k in range(int(seconds / period)):
        for dx in (1, -1):
            t2 = t + k * period + (0 if dx == 1 else 0.01)
            trip = sc.motion(t2, dx, 0) or trip
    return trip


check("human mouse use (5 min, with clicks) never trips", not human_mouse(Scorer(), 300))
sc = Scorer()
trip = False
for i in range(30):  # 5 minutes at the lock screen, only moving the mouse now and then
    trip = human_mouse(sc, 2, t=1000 + i * 10) or trip
check("idle human nudging the mouse never trips", not trip)
check("hardware jiggler (every 30 s) trips", jiggler(Scorer(), 400, 30))
check("fast software jiggler (every 2 s) trips", jiggler(Scorer(), 60, 2))
sc = Scorer()
check("a few jiggles do not trip yet", not jiggler(sc, 90, 30))

print(f"{fails} failed")
sys.exit(fails > 0)
