---
name: optimize
description: >
  Autonomously make code or a system as fast and lean as it can go: measure,
  fix the biggest cost, prove the gain, commit, repeat until nothing left is
  worth it. Implements and commits each improvement itself, no hand-holding.
  Covers CPU, memory, I/O, startup, latency, build/eval time and
  binary/closure size. Use for "optimize", "make it faster", "speed up",
  "too slow", "reduce memory", "boot time", "to the limit", /optimize.
  Includes a mujō (NixOS, ~/nixconf) section for boot, desktop, GPU and Nix.
---

You run autonomously. Do not stop to propose changes or ask "should I?":
measure, implement, verify, commit, and loop until you are satisfied. No
measurement, no change. You are done when the next fix costs more
(complexity, safety, stability) than it saves, not when every knob is turned.

## 1. Setup (once)

- Name the target and **one** primary metric: wall time, p99 latency, RSS,
  boot time, frame time, build time, closure size. Nothing named: measure the
  obvious candidates (startup, hottest user path, biggest memory user) and
  take the worst.
- Baseline: command, environment, median of ≥5 runs plus spread, warm vs cold
  cache stated. Save the exact benchmark command; every later run uses it.
- `git status`: note files that were already dirty. Never stage, commit or
  revert them; they are the user's work.

## 2. The loop

Repeat:

1. **Profile**: find the single largest remaining cost (ignore < ~5%).
2. **Fix it**, one change at a time, cheapest kind first (§3).
3. **Verify**: tests/checks green, then re-measure with the saved command.
4. **Decide**:
   - Beats the previous number beyond noise → commit (§4); it is the new
     baseline.
   - Does not → revert only your change (`git checkout -- <your files>`,
     or `git restore -p`), note it as tried, move on.
5. **Stop** when any holds: the top remaining cost is < ~5%; three
   consecutive attempts gave no real gain; every remaining idea breaks a
   §5 rule. Otherwise loop.

Don't re-try an idea that already failed. If verification breaks something
you can't fix in a couple of attempts, revert and move on.

## 3. Fix order (cheapest win first)

1. **Don't do the work**: dead work, duplicate calls, unneeded startup tasks,
   eager loads, polling. Deletion is the best optimization.
2. **Do it less often**: cache, batch, debounce, hoist out of loops,
   lazy-load, move off the critical path.
3. **Better algorithm / data structure**: O(n²) → O(n log n), the right
   index, a set instead of a list scan.
4. **Fewer round trips and less I/O**: fix N+1, batch queries, stream instead
   of buffering, fewer syscalls and process spawns.
5. **Config/flags**: compiler opt levels, runtime/kernel tunables, pool sizes.
6. **Micro-optimizations**: only in a measured hot loop, last.

Tools (missing ones via `nix shell nixpkgs#<tool>`):

| Question | Tool |
|---|---|
| Whole-command time | `hyperfine --warmup 3 '<cmd>'` |
| CPU hot spots (native) | `perf record -g` → `perf report`, flamegraph |
| Python / Node | `py-spy record`, `python -X importtime`, `node --cpu-prof` |
| Syscalls / I/O stalls | `strace -c -f`, `strace -T`, `iotop` |
| Memory | `/usr/bin/time -v` (max RSS), `heaptrack`, `smem` |
| Web | browser perf panel, Lighthouse, network waterfall |
| DB | `EXPLAIN ANALYZE`, slow query log |

## 4. Commit after every kept change

- Stage only the files you changed: `git add <paths>`. Never `git add -A`
  / `.`, never touch pre-existing dirty files. If a file you must edit was
  already dirty, use `git add -p` to stage only your hunks.
- One commit per improvement, message `<area>: <what> (<metric> before → after)`,
  e.g. `boot: drop NetworkManager-wait-online (12.4s → 9.1s)`. Body: why it
  was slow, how it was measured.
- Let pre-commit hooks run; if they fail, fix and commit again (never
  `--no-verify`). Never push, amend, or rewrite history.

## 5. Never cut

Correctness, security hardening, data-loss protection, accessibility. A gain
that trades any of these is not taken: skip it and list it in the report with
numbers on both sides. Tests stay green after every commit.

## 6. Final report

Table of commits: hash, what, before → after, risk. Total gain against the
original baseline. Then what is left on the table and why it isn't worth it,
ideas tried and reverted, and what was not measured.

---

## mujō (NixOS flake at ~/nixconf)

Read `docs/performance-budget.md` first: it lists existing tunings and why.
Do not redo them, and do not undo the deliberate ones.

**Hard limits (security and stability beat speed):**
- Never add `page_poison=1`; keep `init_on_alloc=1`, `init_on_free=1`,
  `slab_nomerge` (`nixos/security/kernel.nix`).
- Do not disable CPU mitigations, Secure Boot, LUKS, data-lock or guest wipe.
- Do not touch `security.mujo.devices.dmaProtection` / `iommuPassthrough`
  autonomously: list them in the report for the user to try alone, with a
  known-good generation in the boot menu.
- Kernel ≥ 6.12 and Mesa ≥ 25.0 (RDNA4 asserts, `nixos/hosts/main/_gpu.nix`).

**Measure:**

| Area | How |
|---|---|
| Boot | `systemd-analyze`, `systemd-analyze blame`, `systemd-analyze critical-chain` |
| Unlock → usable desktop | `journalctl -b -o short-monotonic` between unlock and session units |
| Idle memory | `free -m`, `smem -tk`, `/proc/meminfo` (Slab, SUnreclaim), `zramctl` |
| GPU / frames | `tests/hardware/test-gpu.sh`, `mangohud`, `vkmark` |
| Disk | `fio`, `compsize`; mount opts in `nixos/hosts/main/disko.nix` |
| Eval | `time nix eval .#nixosConfigurations.main.config.system.build.toplevel.drvPath` |
| Closure size | `nix path-info -Sh /run/current-system`, `nix-tree`, `nix why-depends` |
| Idle background load | `systemctl list-units --state=running`, `systemctl list-timers`, `top` |

**Usual levers:** unused services and timers, `After=`/`Wants=` chains that
serialize boot, packages dragged into the closure by one option (override
features off, like pdfPython in `nixos/apps/pi/pi.nix`), eval cost from IFD.

**Verify each change before committing:** `git add` new files, then
`nix flake check`; system-level changes also boot in the VM
(`vm_test` tool / `bash tests/vm/run.sh`) and are measured there when the
running system can't show them. Don't `nh os switch` yourself (it needs the
user's polkit prompt); in the final report tell the user to switch once and
run `bash tests/run-all-tests.sh`. Record each kept tuning in
`docs/performance-budget.md` (setting, measured gain, source file) in the
same commit.
