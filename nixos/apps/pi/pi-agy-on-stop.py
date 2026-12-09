"""agy Stop hook for pi-spawned subagents (pi-subagents-agy.patch).

agy runs every hook in ~/.gemini/config/hooks.json, so this is a no-op
unless pi set PI_AGY_SENTINEL. When the run is still autonomous (all
user inputs are pi's initial task plus any steers recorded in
<sentinel>.steers), the final reply (or trailing error) goes to the
sentinel, which pi's watcher turns into the result and then closes the
pane. Once a human types into the pane, it stays open.
"""

import json
import os
import sys


def read_steers(sentinel):
    """Count of pi-sent steers recorded alongside the sentinel, default 0."""
    try:
        with open(sentinel + ".steers", encoding="utf-8") as f:
            return max(0, int(f.read().strip()))
    except (OSError, ValueError):
        return 0


def format_error(err):
    if isinstance(err, dict):
        err = err.get("message") or json.dumps(err)
    return f"agy failed: {err or 'unknown error'}"


def final_reply(transcript, steers=0):
    """Last model reply or trailing error, or None if a human spoke."""
    users, reply = 0, None
    with open(transcript, encoding="utf-8") as f:
        for line in f:
            try:
                step = json.loads(line)
            except ValueError:
                continue
            kind = step.get("type")
            if kind == "USER_INPUT":
                users += 1
            elif kind == "PLANNER_RESPONSE" and step.get("content"):
                reply = step["content"]
            elif kind == "ERROR_MESSAGE":
                reply = format_error(step.get("error"))
    return reply if users <= 1 + steers else None


def main():
    sentinel = os.environ.get("PI_AGY_SENTINEL")
    if not sentinel:
        return
    event = json.load(sys.stdin)
    reply = final_reply(event.get("transcriptPath", ""), read_steers(sentinel))
    if reply is None:
        return
    with open(sentinel + ".tmp", "w", encoding="utf-8") as f:
        f.write(reply)
    # pi polls for the sentinel; never let it see a half-written file
    os.replace(sentinel + ".tmp", sentinel)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError):
        pass  # a broken hook must not fail the agy turn
