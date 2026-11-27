// Runs VM tests detached with exact per-phase and per-line timings, pushing
// a report back into the session when the run finishes.
import { execFile, spawn, type ChildProcess } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Type } from "typebox";

type Phase = "booting" | "testing" | "stopping";

interface TimedLine {
  elapsedMs: number;
  deltaMs: number;
  text: string;
}

interface ActiveRun {
  dir: string;
  logPath: string;
  script: string;
  phase: Phase;
  startMs: number;
  bootEndMs?: number;
  lastLineMs: number;
  okCount: number;
  failCount: number;
  lines: TimedLine[];
  vmProc: ChildProcess;
  vmExited: boolean;
  vmExitCode: number | null;
  testProc?: ChildProcess;
  pollTimer?: ReturnType<typeof setTimeout>;
  stopped: boolean;
  ctx: ExtensionContext;
}

function fmtElapsed(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000));
  const mm = String(Math.floor(s / 60)).padStart(2, "0");
  const ss = String(s % 60).padStart(2, "0");
  return `+${mm}:${ss}`;
}

function fmtDelta(ms: number): string {
  return `Δ${(Math.max(0, ms) / 1000).toFixed(1)}s`;
}

function fmtDuration(ms: number): string {
  return `${(Math.max(0, ms) / 1000).toFixed(1)}s`;
}

function killGroup(pid: number | undefined): void {
  if (!pid) return;
  try {
    process.kill(-pid, "SIGTERM");
  } catch {
    return;
  }
  const t = setTimeout(() => {
    try {
      process.kill(-pid, "SIGKILL");
    } catch {
      // already dead
    }
  }, 10_000);
  t.unref();
}

function tailFile(filePath: string, maxLines = 40): string {
  try {
    const content = fs.readFileSync(filePath, "utf8");
    const lines = content.split("\n");
    return lines.slice(-maxLines).join("\n").trim();
  } catch {
    return "(log unavailable)";
  }
}

function findScreenshots(dir: string): string[] {
  try {
    return fs
      .readdirSync(dir)
      .filter((f) => f.endsWith(".png"))
      .sort()
      .map((f) => path.join(dir, f));
  } catch {
    return [];
  }
}

export default function (pi: ExtensionAPI) {
  let active: ActiveRun | null = null;

  function updateStatus(run: ActiveRun): void {
    const elapsed = fmtElapsed(Date.now() - run.startMs);
    const last = run.lines.length > 0 ? run.lines[run.lines.length - 1].text : "";
    const counts = `ok:${run.okCount} FAIL:${run.failCount}`;
    const snippet = last ? ` | ${last.slice(0, 50)}` : "";
    run.ctx.ui.setStatus("vm-test", `vm-test [${run.phase}] ${counts} ${elapsed}${snippet}`);
  }

  function formatLines(lines: TimedLine[]): string {
    return lines
      .map((l) => `[${fmtElapsed(l.elapsedMs)}  ${fmtDelta(l.deltaMs)}] ${l.text}`)
      .join("\n");
  }

  function buildReport(run: ActiveRun, header: string): string {
    const now = Date.now();
    const totalMs = now - run.startMs;
    const bootMs = (run.bootEndMs ?? now) - run.startMs;
    const testMs = run.bootEndMs !== undefined ? now - run.bootEndMs : 0;
    const shots = findScreenshots(run.dir);

    const parts = [
      header,
      `script: ${run.script}`,
      `build+boot: ${fmtDuration(bootMs)} | test: ${fmtDuration(testMs)} | total: ${fmtDuration(totalMs)}`,
      `counts: ${run.okCount} ok, ${run.failCount} FAIL`,
      `log: ${run.logPath}`,
      `test log: ${run.dir}.test.log`,
      `screenshots: ${shots.length > 0 ? shots.join(", ") : "(none)"}`,
    ];
    if (run.lines.length > 0) {
      parts.push("", formatLines(run.lines));
    }
    return parts.join("\n");
  }

  function finishRun(run: ActiveRun, header: string, extraTail?: string): void {
    if (active !== run) return;
    if (run.pollTimer) clearTimeout(run.pollTimer);
    killGroup(run.testProc?.pid);
    killGroup(run.vmProc.pid);
    run.ctx.ui.setStatus("vm-test", undefined);
    active = null;

    let report = buildReport(run, header);
    if (extraTail) report += `\n\n--- vm.log tail ---\n${extraTail}`;
    pi.sendMessage(
      { customType: "vm-test", content: report, display: true },
      { triggerTurn: true, deliverAs: "followUp" },
    );
  }

  function clean(s: string): string {
    return s
      .replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, "")
      .replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "")
      .replace(/\x1b[\x20-\x7e]/g, "")
      .replace(/[\x00-\x08\x0a-\x1f\x7f-\x9f]/g, "");
  }

  function recordLine(run: ActiveRun, raw: string): void {
    fs.appendFileSync(`${run.dir}.test.log`, `${raw}\n`);
    const text = clean(raw).trimEnd();
    if (!text) return;
    const now = Date.now();
    const elapsedMs = now - run.startMs;
    const deltaMs = now - run.lastLineMs;
    run.lastLineMs = now;
    if (/^ok\s/.test(text)) run.okCount++;
    else if (/^FAIL\s/.test(text)) run.failCount++;
    run.lines.push({ elapsedMs, deltaMs, text });
    updateStatus(run);
  }

  function startTest(run: ActiveRun, resolvedScript: string): void {
    if (run.stopped || active !== run) return;
    run.phase = "testing";
    run.bootEndMs = Date.now();
    run.lastLineMs = run.bootEndMs;
    updateStatus(run);

    const testProc = spawn("bash", [resolvedScript, run.dir], {
      cwd: run.ctx.cwd,
      detached: true,
      stdio: ["ignore", "pipe", "pipe"],
    });
    run.testProc = testProc;

    let buf = "";
    const onData = (chunk: Buffer) => {
      buf += chunk.toString("utf8");
      const parts = buf.split("\n");
      buf = parts.pop() ?? "";
      for (const line of parts) recordLine(run, line);
    };
    testProc.stdout?.on("data", onData);
    testProc.stderr?.on("data", onData);

    testProc.on("close", (code) => {
      if (buf) recordLine(run, buf);
      if (run.stopped || active !== run) return;
      finishRun(run, `vm_test finished (exit ${code ?? "null"})`);
    });
  }

  function isReady(stdout: string): boolean {
  return stdout.split(/\r?\n/).some((line) => line.trim() === "VM1READY");
}

  function pollReadiness(run: ActiveRun, resolvedScript: string): void {
    if (run.stopped || active !== run) return;
    if (run.vmExited) {
      finishRun(
        run,
        `vm_test failed: gui.sh exited early (code ${run.vmExitCode ?? "null"})`,
        tailFile(run.logPath),
      );
      return;
    }

    const serialSock = path.join(run.dir, "serial");
    execFile(
      "python3",
      ["tests/vm/serial.py", serialSock, "[ -e /run/user/1000/yami-locked ] && echo VM$((1))READY", "5"],
      { cwd: run.ctx.cwd, timeout: 8000 },
      (err, stdout) => {
        if (run.stopped || active !== run) return;
        if (!err && isReady(stdout)) {
          startTest(run, resolvedScript);
          return;
        }
        updateStatus(run);
        run.pollTimer = setTimeout(() => pollReadiness(run, resolvedScript), 2000);
      },
    );
  }

  pi.on("session_shutdown", async () => {
    if (!active) return;
    const run = active;
    run.stopped = true;
    if (run.pollTimer) clearTimeout(run.pollTimer);
    killGroup(run.testProc?.pid);
    killGroup(run.vmProc.pid);
    active = null;
  });

  pi.registerTool({
    name: "vm_test",
    label: "VM Test",
    description:
      "Run a tests/vm/ script against a detached QEMU VM with exact phase/line timings, or check/stop an active run.",
    promptSnippet: "Run tests/vm/ scripts detached with exact timings (run, status, stop)",
    promptGuidelines: [
      "Use vm_test instead of bash sleeps or timeouts for tests/vm scripts.",
      "End your turn immediately after calling vm_test with action 'run'; the timed report arrives as a follow-up message.",
    ],
    parameters: Type.Object({
      action: StringEnum(["run", "status", "stop"] as const),
      script: Type.Optional(
        Type.String({
          description: "Test script relative to repo root (default: tests/vm/gui-data-lock.sh; must be inside tests/vm/)",
        }),
      ),
    }),
    async execute(_toolCallId, params, _signal, _onUpdate, ctx) {
      if (params.action === "status") {
        if (!active) {
          return { content: [{ type: "text", text: "No vm_test run is active." }], details: {} };
        }
        const elapsed = fmtDuration(Date.now() - active.startMs);
        const lines = active.lines.length > 0 ? `\n\n${formatLines(active.lines)}` : "";
        return {
          content: [
            {
              type: "text",
              text: `phase: ${active.phase} | elapsed: ${elapsed} | ok: ${active.okCount} FAIL: ${active.failCount}${lines}`,
            },
          ],
          details: {},
        };
      }

      if (params.action === "stop") {
        if (!active) {
          return { content: [{ type: "text", text: "No vm_test run is active." }], details: {} };
        }
        const run = active;
        run.stopped = true;
        run.phase = "stopping";
        if (run.pollTimer) clearTimeout(run.pollTimer);
        killGroup(run.testProc?.pid);
        killGroup(run.vmProc.pid);
        run.ctx.ui.setStatus("vm-test", undefined);
        active = null;
        return {
          content: [{ type: "text", text: buildReport(run, "vm_test stopped by request") }],
          details: {},
        };
      }

      // action === "run"
      if (active) {
        return {
          content: [{ type: "text", text: `Refusing: a vm_test run is already active (${active.script} in ${active.dir}).` }],
          details: {},
        };
      }

      const scriptRel = params.script ?? "tests/vm/gui-data-lock.sh";
      const vmRoot = path.resolve(ctx.cwd, "tests/vm");
      const resolvedScript = path.resolve(ctx.cwd, scriptRel);
      const rel = path.relative(vmRoot, resolvedScript);
      if (!rel || rel.startsWith("..") || path.isAbsolute(rel)) {
        return {
          content: [{ type: "text", text: `Refusing: script must be inside tests/vm/ (got ${scriptRel}).` }],
          details: {},
        };
      }

      const dir = fs.mkdtempSync("/tmp/pi-vm-test-");
      const logPath = `${dir}.vm.log`;
      const logFd = fs.openSync(logPath, "a");
      const vmProc = spawn("bash", ["tests/vm/gui.sh", dir], {
        cwd: ctx.cwd,
        detached: true,
        stdio: ["ignore", logFd, logFd],
      });
      fs.closeSync(logFd);

      const startMs = Date.now();
      const run: ActiveRun = {
        dir,
        logPath,
        script: scriptRel,
        phase: "booting",
        startMs,
        lastLineMs: startMs,
        okCount: 0,
        failCount: 0,
        lines: [],
        vmProc,
        vmExited: false,
        vmExitCode: null,
        stopped: false,
        ctx,
      };
      active = run;

      vmProc.on("close", (code) => {
        run.vmExited = true;
        run.vmExitCode = code;
      });

      updateStatus(run);
      run.pollTimer = setTimeout(() => pollReadiness(run, resolvedScript), 2000);

      return {
        content: [
          {
            type: "text",
            text: `vm_test started (${scriptRel} in ${dir}, log: ${logPath}). A timed report will follow when the run finishes.`,
          },
        ],
        details: {},
      };
    },
  });
}
