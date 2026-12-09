"""Self-check for pi-agy-on-stop.py: python3 nixos/apps/pi/pi-agy-on-stop-check.py"""

import json
import os
import subprocess
import sys
import tempfile

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pi-agy-on-stop.py")
fails = 0


def run(steps, env_sentinel=True, steers=None):
    d = tempfile.mkdtemp()
    transcript, sentinel = os.path.join(d, "t.jsonl"), os.path.join(d, "done")
    with open(transcript, "w") as f:
        f.write("not json\n")
        for s in steps:
            f.write(json.dumps(s) + "\n")
    if steers is not None:
        with open(sentinel + ".steers", "w") as f:
            f.write(str(steers))
    env = dict(os.environ)
    env.pop("PI_AGY_SENTINEL", None)
    if env_sentinel:
        env["PI_AGY_SENTINEL"] = sentinel
    r = subprocess.run([sys.executable, HOOK], input=json.dumps({"transcriptPath": transcript}),
                       text=True, env=env)
    assert r.returncode == 0
    return open(sentinel).read() if os.path.exists(sentinel) else None


def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(("PASS" if ok else "FAIL"), name, "" if ok else f"got {got!r} want {want!r}")


U = {"type": "USER_INPUT", "content": "task"}
T = {"type": "PLANNER_RESPONSE", "tool_calls": [{"name": "read_file"}]}
R = lambda c: {"type": "PLANNER_RESPONSE", "content": c}
E = lambda e: {"type": "ERROR_MESSAGE", "error": e}

check("autonomous run writes final reply", run([U, R("draft"), T, R("final")]), "final")
check("tool-call step does not blank the reply", run([U, R("final"), T]), "final")
check("user steered: no sentinel", run([U, R("a"), U, R("b")]), None)
check("pi steered once: writes second reply", run([U, R("a"), U, R("b")], steers=1), "b")
check("pi steered once + human input: no sentinel", run([U, R("a"), U, R("b"), U, R("c")], steers=1), None)
check("corrupt steers file defaults to 0", run([U, R("a"), U, R("b")], steers="bad"), None)
check("trailing error overrides stale reply", run([U, R("stale"), E("403 Forbidden")]), "agy failed: 403 Forbidden")
check("error with no prior reply writes error", run([U, E("rate limit")]), "agy failed: rate limit")
check("reply after error after pi steer writes reply", run([U, E("transient"), U, R("recovered")], steers=1), "recovered")
check("no reply yet: no sentinel", run([U, T]), None)
check("not a pi subagent: no-op", run([U, R("x")], env_sentinel=False), None)
sys.exit(1 if fails else 0)
