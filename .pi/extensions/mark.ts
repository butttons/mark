/**
 * Mark extension for pi — visible macOS computer use.
 *
 * Talks to the Mark daemon through the `mark` CLI:
 *   mark see → observe numbered elements (e1, e2, …) + optional screenshot
 *   mark click / type / key / scroll / focus / open → act visibly
 *   mark pick / verify / guard → System-1 decision layer (Jev / Kev / Clef)
 *   mark status / stop / resume → permissions + human-override safety
 *
 * Every action is shown on screen via Mark's Skydive-style agent cursor,
 * target highlight, click ripple, and action pill. If the user moves the
 * physical mouse or double-presses Esc, actions return `paused_by_user` /
 * `aborted_by_user`; the tools surface `isError: true` and tell the model
 * to stop and check in with the user. Destructive actions can similarly
 * pause with `destructive_action_blocked` until the user confirms.
 */

import { execFile } from "node:child_process";
import * as fs from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "@sinclair/typebox";

// markd ships `mark` next to itself but GUI-spawned agents may have a bare
// PATH. Search the usual install spots and this repo's dev build.
const here = dirname(fileURLToPath(import.meta.url)); // <repo>/.pi/extensions
const repoRoot = resolve(here, "..", "..");

function onPath(name: string): string | undefined {
  for (const dir of (process.env.PATH ?? "").split(":")) {
    if (!dir) continue;
    const p = join(dir, name);
    try {
      fs.accessSync(p, fs.constants.X_OK);
      return p;
    } catch {
      // not here
    }
  }
  return undefined;
}

function isExecutable(p: string): boolean {
  try {
    fs.accessSync(p, fs.constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

const BIN_CANDIDATES = [
  process.env.MARK_BIN,
  onPath("mark"),
  join(homedir(), ".local", "bin", "mark"), // `mark install` target
  "/usr/local/bin/mark",
  join(repoRoot, "app", ".build", "debug", "mark"), // dev build
].filter((p): p is string => !!p && isExecutable(p));

let cachedBin: string | undefined;
function markBin(): string {
  if (cachedBin) return cachedBin;
  if (BIN_CANDIDATES.length > 0) {
    cachedBin = BIN_CANDIDATES[0];
    return cachedBin;
  }
  return "mark";
}

interface MarkRun {
  stdout: string;
  stderr: string;
  exitCode: number | null;
  spawnError?: string;
  timedOut?: boolean;
}

function runMark(args: string[], timeout = 35_000): Promise<MarkRun> {
  return new Promise((resolvePromise) => {
    execFile(
      markBin(),
      args,
      { timeout, maxBuffer: 32 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (!err) {
          resolvePromise({ stdout: String(stdout ?? ""), stderr: String(stderr ?? ""), exitCode: 0 });
          return;
        }
        const e = err as NodeJS.ErrnoException & { killed?: boolean; signal?: string | null };
        const spawnError = typeof e.code === "string" ? e.code : undefined;
        const timedOut = !spawnError && !!(e.killed || e.signal === "SIGTERM");
        resolvePromise({
          stdout: String(stdout ?? ""),
          stderr: String(stderr ?? ""),
          exitCode: typeof e.code === "number" ? e.code : 1,
          spawnError,
          timedOut,
        });
      },
    );
  });
}

function parseJson(text: string): any | undefined {
  const trimmed = text.trim();
  if (!trimmed) return undefined;
  try {
    return JSON.parse(trimmed);
  } catch {
    return undefined;
  }
}

type ToolContent =
  | { type: "text"; text: string }
  | { type: "image"; data: string; mimeType: string };

interface ToolResult {
  content: ToolContent[];
  details: Record<string, unknown>;
  isError?: boolean;
}

function rawFailure(run: MarkRun, action: string): { code: string; message: string } {
  if (run.spawnError === "ENOENT" || run.spawnError === "EACCES") {
    return {
      code: "mark_binary_not_found",
      message: `Could not run the mark CLI (${run.spawnError}). Run \`mark install\`, set MARK_BIN, or build with \`(cd app && swift build)\`.`,
    };
  }
  if (run.timedOut) {
    return { code: "timeout", message: `mark ${action} timed out.` };
  }
  const detail =
    run.stderr.trim() ||
    run.stdout.trim() ||
    `mark ${action} exited with code ${run.exitCode ?? 1}`;
  return { code: "mark_error", message: detail };
}

function failureOutcome(input: {
  code?: string;
  summary?: string;
  state?: string;
  raw?: unknown;
}): ToolResult {
  const rawCode = (input.code ?? "").trim();
  const summary = (input.summary ?? "").trim();
  const combined = `${rawCode} ${summary}`;
  const code = combined.includes("paused_by_user")
    ? "paused_by_user"
    : combined.includes("aborted_by_user")
      ? "aborted_by_user"
      : rawCode || "error";

  let text: string;
  if (code === "destructive_action_blocked") {
    const lines = [
      "ERROR destructive_action_blocked: the System-1 safety guardrail paused because this action looks destructive.",
      ...(summary && summary !== code ? [summary] : []),
      ...(input.state ? [`controlState: ${input.state}`] : []),
      "STOP and ask the user for explicit confirmation before doing anything else — do not retry yet.",
      "Only after the user explicitly confirms: call mark_resume, then retry the action with confirm: true.",
    ];
    text = lines.join("\n");
  } else if (code === "paused_by_user" || code === "aborted_by_user") {
    const what = code === "paused_by_user" ? "paused by the user" : "stopped by the user";
    const lines = [
      `ERROR ${code}: agent control was ${what}.`,
      ...(summary && summary !== code ? [summary] : []),
      "STOP NOW — do not retry and do not perform any further computer-use actions.",
      "Ask the user how to proceed and wait for their explicit confirmation. They can resume control from the Mark menu bar or with mark_resume.",
    ];
    text = lines.join("\n");
  } else {
    const detail = summary || code;
    text = `ERROR ${code}${detail && detail !== code ? `: ${detail}` : ""}`;
    if (input.state) text += `\ncontrolState: ${input.state}`;
    if (code === "daemon_not_running") {
      text += "\nStart Mark.app (or run `markd &`), then try again.";
    }
    if (code === "ax_not_trusted") {
      text += "\nAccessibility permission is missing. Ask the user to grant it in System Settings → Privacy & Security → Accessibility.";
    }
    if (code === "mark_binary_not_found") {
      text += "\nRun `mark install` from Mark.app, set MARK_BIN, or build: `(cd app && swift build)`.";
    }
    if (code === "decision_model_disabled") {
      text +=
        "\nThe System-1 decision model is disabled. Enable it with `mark decision --enable --url <url>` (local Kev, TypeSafe Jev, or Cloudflare Clef).";
    }
    if (code === "decision_failed") {
      text +=
        "\nThe System-1 decision model call failed. Check the server URL, model, and token with `mark decision`.";
    }
  }
  return {
    content: [{ type: "text", text }],
    details: { error: code, summary, state: input.state, raw: input.raw },
    isError: true,
  };
}

function outcomeFromAct(run: MarkRun, action: string): ToolResult {
  const parsed = parseJson(run.stdout);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    const f = rawFailure(run, action);
    return failureOutcome({
      code: f.code,
      summary: f.message,
      raw: { stdout: run.stdout, stderr: run.stderr, exitCode: run.exitCode },
    });
  }
  const record = parsed as Record<string, any>;
  const act = record.act && typeof record.act === "object" ? record.act : record;
  const ok = record.ok !== false && act?.ok !== false;
  const state = act?.controlState ?? record.controlState ?? record.status?.controlState;
  const summary =
    typeof act?.summary === "string"
      ? act.summary
      : typeof record.summary === "string"
        ? record.summary
        : "";
  if (ok && run.exitCode === 0) {
    return {
      content: [{ type: "text", text: summary.trim() || `${action} ok` }],
      details: record,
    };
  }
  if (ok && run.exitCode !== 0) {
    const f = rawFailure(run, action);
    return failureOutcome({ code: f.code, summary: f.message, raw: record });
  }
  const code = act?.error ?? record.error ?? "action_failed";
  return failureOutcome({
    code: typeof code === "string" ? code : "action_failed",
    summary,
    state: typeof state === "string" ? state : undefined,
    raw: record,
  });
}

async function actOutcome(args: string[], action: string): Promise<ToolResult> {
  const run = await runMark(args);
  return outcomeFromAct(run, action);
}

function decisionOutcome(
  run: MarkRun,
  action: string,
  format: (record: Record<string, any>) => string,
): ToolResult {
  const parsed = parseJson(run.stdout);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    const f = rawFailure(run, action);
    return failureOutcome({
      code: f.code,
      summary: f.message,
      raw: { stdout: run.stdout, stderr: run.stderr, exitCode: run.exitCode },
    });
  }
  const record = parsed as Record<string, any>;
  if (record.ok !== true) {
    const code = typeof record.error === "string" ? record.error : `${action}_failed`;
    const summary = typeof record.summary === "string" ? record.summary : "";
    return failureOutcome({
      code,
      summary,
      state: typeof record.controlState === "string" ? record.controlState : undefined,
      raw: record,
    });
  }
  if (run.exitCode !== 0) {
    const f = rawFailure(run, action);
    return failureOutcome({ code: f.code, summary: f.message, raw: record });
  }
  return {
    content: [{ type: "text", text: format(record) }],
    details: record,
  };
}

function formatPick(p: any): string {
  const id = typeof p?.elementId === "string" && p.elementId ? p.elementId : "none";
  const label =
    typeof p?.elementLabel === "string" && p.elementLabel
      ? ` "${p.elementLabel.replace(/\s+/g, " ").slice(0, 80)}"`
      : "";
  const confidence = typeof p?.confidence === "number" ? p.confidence.toFixed(2) : "?";
  const lines = [`pick: ${id}${label} confidence=${confidence}`, `intent: ${p?.intent ?? ""}`];
  const candidates = Array.isArray(p?.candidates) ? p.candidates : [];
  if (candidates.length > 0) {
    lines.push(
      `candidates: ${candidates
        .map(
          (c: any) =>
            `${c?.id ?? "?"}=${typeof c?.probability === "number" ? c.probability.toFixed(2) : "?"}`,
        )
        .join(", ")}`,
    );
  }
  lines.push(`model: ${p?.model ?? "?"} latencyMs: ${p?.latencyMs ?? "?"}`);
  if (id !== "none") {
    lines.push(`Use this element id with mark_click target: "${id}".`);
  } else {
    lines.push(
      "No confident element match — re-run mark_see and choose a target manually or refine the intent.",
    );
  }
  return lines.join("\n");
}

function formatVerify(v: any): string {
  const achieved = v?.achieved === true;
  const probability = typeof v?.probability === "number" ? v.probability.toFixed(2) : "?";
  const lines = [
    `verify: achieved=${achieved} probability=${probability}`,
    `expected: ${v?.expected ?? ""}`,
    `model: ${v?.model ?? "?"} latencyMs: ${v?.latencyMs ?? "?"}`,
  ];
  if (!achieved) {
    lines.push("Not yet verified — observe the screen and take another step before reporting success.");
  }
  return lines.join("\n");
}

function formatGuard(g: any): string {
  const blocked = g?.blocked === true;
  const probability = typeof g?.probability === "number" ? g.probability.toFixed(2) : "?";
  const threshold = typeof g?.threshold === "number" ? g.threshold.toFixed(2) : "?";
  const lines = [
    `guard: blocked=${blocked} probability=${probability} threshold=${threshold}`,
    `action: ${g?.action ?? ""}`,
    `model: ${g?.model ?? "?"} latencyMs: ${g?.latencyMs ?? "?"}`,
  ];
  if (blocked) {
    lines.push(
      "Destructive action suspected: stop and ask the user for explicit confirmation before proceeding. After they confirm, retry with confirm: true.",
    );
  }
  return lines.join("\n");
}

function formatObserve(o: any): string {
  const lines: string[] = [];
  const appName = o?.app?.name ?? "app";
  const title = o?.windowTitle ? ` — "${o.windowTitle}"` : "";
  const header = [`App: ${appName}${title}`];
  if (o?.controlState) header.push(`state: ${o.controlState}`);
  if (o?.snapshotId) header.push(`snapshot: ${o.snapshotId}`);
  if (o?.focusedId) header.push(`focused: ${o.focusedId}`);
  const elements = Array.isArray(o?.elements) ? o.elements : [];
  header.push(`elements: ${elements.length}`);
  lines.push(header.join(" | "));
  if (o?.screenSize) lines.push(`screen: ${o.screenSize.w}x${o.screenSize.h}`);

  for (const el of elements) {
    const id = el?.id ?? "?";
    const role = el?.role ?? "?";
    const rawLabel = el?.label ?? el?.value ?? el?.identifier;
    const label = rawLabel
      ? ` "${String(rawLabel).replace(/\s+/g, " ").slice(0, 80)}"`
      : "";
    const f = el?.frame;
    const frame = f ? ` @ (${f.x},${f.y} ${f.w}x${f.h})` : "";
    const actions =
      Array.isArray(el?.actions) && el.actions.length > 0 ? ` [${el.actions.join(",")}]` : "";
    const tags: string[] = [];
    if (el?.enabled === false) tags.push("disabled");
    if (el?.focused === true) tags.push("focused");
    if (el?.identifier && el.identifier !== el.label) tags.push(`id=${el.identifier}`);
    if (el?.value && el.value !== el.label) {
      tags.push(`value=${String(el.value).replace(/\s+/g, " ").slice(0, 60)}`);
    }
    const extra = tags.length > 0 ? ` (${tags.join(", ")})` : "";
    lines.push(`[${id}] ${role}${label}${frame}${actions}${extra}`);
  }

  if (o?.controlState === "paused" || o?.controlState === "aborted") {
    lines.push(
      `WARNING: agent control is ${o.controlState}. Stop and check in with the user before acting; resume only after they explicitly confirm.`,
    );
  }
  return lines.join("\n");
}

function formatStatus(st: any): string {
  const lines: string[] = [];
  lines.push(`daemon: v${st?.daemonVersion ?? "?"} alive`);
  lines.push(`controlState: ${st?.controlState ?? "unknown"}`);
  if (st?.currentAction) lines.push(`currentAction: ${st.currentAction}`);
  if (st?.pauseReason) lines.push(`pauseReason: ${st.pauseReason}`);
  lines.push(
    `accessibility: ${st?.axTrusted ? "granted" : "MISSING — System Settings → Privacy & Security → Accessibility"}`,
  );
  lines.push(
    `screen capture: ${st?.screenCapture ? "granted" : "MISSING — screenshots skipped; System Settings → Privacy & Security → Screen Recording"}`,
  );
  lines.push(`cached elements: ${st?.cachedElements ?? 0}`);
  if (st?.lastSnapshotId) lines.push(`last snapshot: ${st.lastSnapshotId}`);
  if (st?.controlState === "paused" || st?.controlState === "aborted") {
    lines.push(
      `WARNING: agent control is ${st.controlState}. Stop and check in with the user before continuing; resume only after they explicitly confirm.`,
    );
  }
  return lines.join("\n");
}

export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "mark_see",
    label: "Mark: see screen",
    description:
      "Observe the screen with macOS Accessibility. Returns numbered elements (e1, e2, …) with roles, labels, frames, and actions, plus a screenshot image when screenshot is true. Call before acting and again to verify results.",
    promptGuidelines: [
      "Use mark_see before acting: observe → act → mark_see again to verify. Set screenshot: true when layout or visual state matters.",
      "Element IDs (e1, e2, …) are only valid for the latest snapshot; re-run mark_see after any UI change instead of reusing old IDs.",
      "If mark_see reports controlState paused/aborted, or any tool returns paused_by_user or aborted_by_user, STOP immediately and ask the user before doing anything else. Never retry until the user explicitly confirms.",
    ],
    parameters: Type.Object({
      app: Type.Optional(
        Type.String({ description: "Target app name or bundle id (default: frontmost app)" }),
      ),
      scope: Type.Optional(
        Type.Union([Type.Literal("window"), Type.Literal("screen"), Type.Literal("app")], {
          description: "What to observe: window (default), screen, or app",
        }),
      ),
      screenshot: Type.Optional(
        Type.Boolean({ description: "Capture a PNG screenshot and return it as an image" }),
      ),
      interactiveOnly: Type.Optional(
        Type.Boolean({
          description: "Only return interactive elements (default true; false returns all visible elements)",
        }),
      ),
      maxElements: Type.Optional(
        Type.Integer({ description: "Maximum number of elements to return" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["see", "--json"];
      if (params.app) args.push("--app", params.app);
      if (params.scope) args.push("--scope", params.scope);
      if (params.screenshot === true) args.push("--shot");
      if (params.interactiveOnly === false) args.push("--all");
      if (params.maxElements !== undefined) args.push("--max", String(params.maxElements));

      const run = await runMark(args);
      const parsed = parseJson(run.stdout);
      if (
        parsed &&
        typeof parsed === "object" &&
        !Array.isArray(parsed) &&
        (Array.isArray(parsed.elements) || typeof parsed.snapshotId === "string")
      ) {
        const content: ToolContent[] = [{ type: "text", text: formatObserve(parsed) }];
        let imageIncluded = false;
        if (
          params.screenshot === true &&
          typeof parsed.screenshotPath === "string" &&
          parsed.screenshotPath
        ) {
          try {
            const png = await fs.promises.readFile(parsed.screenshotPath);
            if (png.length > 0) {
              content.push({
                type: "image",
                data: png.toString("base64"),
                mimeType: "image/png",
              });
              imageIncluded = true;
            }
          } catch {
            // Screenshot unreadable — the text observation still stands.
          }
        }
        return {
          content,
          details: { ...(parsed as Record<string, unknown>), imageIncluded },
        };
      }
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        const record = parsed as Record<string, any>;
        return failureOutcome({
          code: typeof record.error === "string" ? record.error : "observe_failed",
          summary: typeof record.summary === "string" ? record.summary : "",
          state: typeof record.controlState === "string" ? record.controlState : undefined,
          raw: record,
        });
      }
      const f = rawFailure(run, "see");
      return failureOutcome({
        code: f.code,
        summary: f.message,
        raw: { stdout: run.stdout, stderr: run.stderr, exitCode: run.exitCode },
      });
    },
  });

  pi.registerTool({
    name: "mark_click",
    label: "Mark: click",
    description:
      "Click an element by ID from the latest mark_see (preferred), at screen coordinates, or by natural-language intent via the System-1 decision model. Shows Mark's visible agent cursor, highlight, ripple, and action pill.",
    promptGuidelines: [
      "Prefer element IDs from the latest mark_see over raw coordinates. Use coordinates only when no accessible element matches, and verify the result with mark_see afterwards.",
      "Do not reuse element IDs across snapshots — call mark_see again after any UI change or failed action.",
      "If a result contains paused_by_user or aborted_by_user (or controlState paused/aborted), halt immediately, do not retry, and ask the user how to proceed. Only use mark_resume after the user explicitly confirms.",
      "If a result returns destructive_action_blocked, STOP and ask the user for explicit confirmation before continuing. Only after they confirm: call mark_resume, then retry with confirm: true.",
    ],
    parameters: Type.Object({
      target: Type.Optional(
        Type.String({ description: "Element id from the latest mark_see, e.g. e12" }),
      ),
      intent: Type.Optional(
        Type.String({
          description:
            'Natural-language intent used to pick an element when target/x/y are omitted, e.g. "Save button" (System-1 decision model)',
        }),
      ),
      x: Type.Optional(
        Type.Number({ description: "Quartz screen x coordinate (top-left origin) when not using target" }),
      ),
      y: Type.Optional(
        Type.Number({ description: "Quartz screen y coordinate (top-left origin) when not using target" }),
      ),
      button: Type.Optional(
        Type.Union([Type.Literal("left"), Type.Literal("right")], {
          description: "Mouse button (default left)",
        }),
      ),
      clicks: Type.Optional(
        Type.Union([Type.Literal(1), Type.Literal(2)], {
          description: "Number of clicks: 1 (default) or 2",
        }),
      ),
      modifiers: Type.Optional(
        Type.Array(Type.String(), {
          description: "Modifier keys, e.g. [\"cmd\", \"shift\"]",
        }),
      ),
      forceCGEvent: Type.Optional(
        Type.Boolean({
          description: "Bypass AXPress and synthesize a CGEvent click even for pressable elements",
        }),
      ),
      confirm: Type.Optional(
        Type.Boolean({
          description:
            "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume",
        }),
      ),
      label: Type.Optional(
        Type.String({ description: "Short action description shown in the action pill" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["click", "--json"];
      if (params.target) {
        args.push(params.target);
      } else if (typeof params.x === "number" && typeof params.y === "number") {
        args.push(`${params.x},${params.y}`);
      } else if (!params.intent) {
        return failureOutcome({
          code: "invalid_arguments",
          summary: "mark_click needs target (element id), both x and y coordinates, or intent.",
        });
      }
      if (params.intent) args.push("--intent", params.intent);
      if (params.button === "right") args.push("--right");
      if (params.clicks === 2) args.push("--double");
      if (params.modifiers && params.modifiers.length > 0) {
        args.push("--mods", params.modifiers.join(","));
      }
      if (params.forceCGEvent) args.push("--cgevent");
      if (params.confirm) args.push("--confirm");
      if (params.label) args.push("--label", params.label);
      return actOutcome(args, "click");
    },
  });

  pi.registerTool({
    name: "mark_type",
    label: "Mark: type",
    description:
      "Type text into the focused element or a specific element id from mark_see. Optionally clear the field first and/or press Return to submit. Destructive actions may pause with destructive_action_blocked; ask the user to confirm, resume, then retry with confirm: true.",
    parameters: Type.Object({
      text: Type.String({ description: "Text to type" }),
      target: Type.Optional(
        Type.String({ description: "Optional element id to focus before typing" }),
      ),
      clear: Type.Optional(
        Type.Boolean({ description: "Select all and delete existing content first" }),
      ),
      submit: Type.Optional(Type.Boolean({ description: "Press Return after typing" })),
      confirm: Type.Optional(
        Type.Boolean({
          description:
            "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume",
        }),
      ),
      label: Type.Optional(
        Type.String({ description: "Short action description shown in the action pill" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["type", "--json"];
      if (params.target) args.push("--target", params.target);
      if (params.clear) args.push("--clear");
      if (params.submit) args.push("--submit");
      if (params.confirm) args.push("--confirm");
      if (params.label) args.push("--label", params.label);
      args.push("--", params.text);
      return actOutcome(args, "type");
    },
  });

  pi.registerTool({
    name: "mark_key",
    label: "Mark: key",
    description:
      "Press a key combo such as cmd+k, cmd+shift+p, return, escape, or tab. Destructive actions may pause with destructive_action_blocked; ask the user to confirm, resume, then retry with confirm: true.",
    parameters: Type.Object({
      key: Type.String({ description: "Key combo, e.g. cmd+k, return, escape" }),
      confirm: Type.Optional(
        Type.Boolean({
          description:
            "Set true to confirm a destructive action after the user explicitly confirmed it; retry after mark_resume",
        }),
      ),
      label: Type.Optional(
        Type.String({ description: "Short action description shown in the action pill" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["key", "--json"];
      if (params.label) args.push("--label", params.label);
      if (params.confirm) args.push("--confirm");
      args.push("--", params.key);
      return actOutcome(args, "key");
    },
  });

  pi.registerTool({
    name: "mark_scroll",
    label: "Mark: scroll",
    description:
      "Scroll up, down, left, or right. Optionally target an element or coordinates and use amount or explicit dx/dy.",
    parameters: Type.Object({
      direction: Type.Optional(
        Type.Union([Type.Literal("up"), Type.Literal("down"), Type.Literal("left"), Type.Literal("right")], {
          description: "Scroll direction (default down when using dx/dy)",
        }),
      ),
      amount: Type.Optional(Type.Integer({ description: "Scroll amount (lines)" })),
      dx: Type.Optional(Type.Integer({ description: "Explicit horizontal delta" })),
      dy: Type.Optional(Type.Integer({ description: "Explicit vertical delta" })),
      target: Type.Optional(
        Type.String({ description: "Element id from the latest mark_see to scroll over" }),
      ),
      x: Type.Optional(Type.Number({ description: "Quartz screen x coordinate to scroll over" })),
      y: Type.Optional(Type.Number({ description: "Quartz screen y coordinate to scroll over" })),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["scroll", params.direction ?? "down", "--json"];
      if (params.amount !== undefined) args.push("--amount", String(params.amount));
      if (params.dx !== undefined) args.push("--dx", String(params.dx));
      if (params.dy !== undefined) args.push("--dy", String(params.dy));
      if (params.target) {
        args.push("--target", params.target);
      } else if (typeof params.x === "number" && typeof params.y === "number") {
        args.push("--target", `${params.x},${params.y}`);
      }
      return actOutcome(args, "scroll");
    },
  });

  pi.registerTool({
    name: "mark_focus",
    label: "Mark: focus app",
    description: "Bring an app (and optional window title substring) to the front.",
    parameters: Type.Object({
      app: Type.String({ description: "App name or bundle id" }),
      window: Type.Optional(
        Type.String({ description: "Optional substring of the window title to raise" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["focus", "--json"];
      if (params.window) args.push("--window", params.window);
      args.push("--", params.app);
      return actOutcome(args, "focus");
    },
  });

  pi.registerTool({
    name: "mark_open",
    label: "Mark: open",
    description: "Open a URL, file path, or application by name/bundle id.",
    parameters: Type.Object({
      target: Type.String({ description: "URL, file path, or app name/bundle id" }),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      return actOutcome(["open", "--json", "--", params.target], "open");
    },
  });

  pi.registerTool({
    name: "mark_pick",
    label: "Mark: pick element (System 1)",
    description:
      "Fast System-1 element picker: observes the live Accessibility tree and asks the configured decision model (TypeSafe Jev, local Kev, or Cloudflare Clef) which element best matches a natural-language intent. Returns the element id, label, confidence, and top candidates.",
    promptGuidelines: [
      "Use mark_pick when you know what element you want but not its id, then pass the returned element id to mark_click. Fall back to mark_see if confidence is low or no element is returned.",
    ],
    parameters: Type.Object({
      intent: Type.String({
        description: 'Natural-language description of the element, e.g. "Save button"',
      }),
      app: Type.Optional(
        Type.String({ description: "App name or bundle id to observe (default: frontmost app)" }),
      ),
      refresh: Type.Optional(
        Type.Boolean({ description: "Force a fresh observation instead of the cached snapshot" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["pick", "--json"];
      if (params.app) args.push("--app", params.app);
      if (params.refresh) args.push("--refresh");
      args.push("--", params.intent);
      const run = await runMark(args);
      return decisionOutcome(run, "pick", formatPick);
    },
  });

  pi.registerTool({
    name: "mark_verify",
    label: "Mark: verify outcome (System 1)",
    description:
      "Fast System-1 post-action verifier: checks whether an expected outcome is true against the live Accessibility state (Noul question). Use after acting to confirm the result without a full mark_see pass.",
    promptGuidelines: [
      "Use mark_verify after acting to confirm the expected outcome. If achieved is false, observe the screen and take another step before reporting success.",
    ],
    parameters: Type.Object({
      expected: Type.String({
        description: 'Expected outcome to verify, e.g. "The dialog is closed" or "The file was saved"',
      }),
      app: Type.Optional(
        Type.String({ description: "App name or bundle id to observe (default: frontmost app)" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["verify", "--json"];
      if (params.app) args.push("--app", params.app);
      args.push("--", params.expected);
      const run = await runMark(args);
      return decisionOutcome(run, "verify", formatVerify);
    },
  });

  pi.registerTool({
    name: "mark_guard",
    label: "Mark: guard destructive action (System 1)",
    description:
      "Pre-flight destructive-action check: asks the System-1 decision model whether an action looks destructive, irreversible, financial, or sends to an external party. Returns probability, threshold, and blocked.",
    promptGuidelines: [
      "Use mark_guard before potentially destructive actions (delete, send, purchase, revoke). If blocked is true, stop and ask the user for explicit confirmation before acting; after they confirm, retry the action with confirm: true.",
    ],
    parameters: Type.Object({
      action: Type.String({
        description: 'Action description to assess, e.g. "Click Delete repository"',
      }),
      app: Type.Optional(
        Type.String({ description: "App name or bundle id for context (optional)" }),
      ),
    }),
    executionMode: "sequential",
    async execute(_toolCallId, params, _signal, _onUpdate, _ctx) {
      const args = ["guard", "--json"];
      if (params.app) args.push("--app", params.app);
      args.push("--", params.action);
      const run = await runMark(args);
      return decisionOutcome(run, "guard", formatGuard);
    },
  });

  pi.registerTool({
    name: "mark_status",
    label: "Mark: status",
    description:
      "Check the Mark daemon, Accessibility/Screen Recording permissions, and safety override state (idle/acting/paused/aborted).",
    parameters: Type.Object({}),
    executionMode: "sequential",
    async execute(_toolCallId, _params, _signal, _onUpdate, _ctx) {
      const run = await runMark(["status", "--json"], 15_000);
      const parsed = parseJson(run.stdout);
      if (
        parsed &&
        typeof parsed === "object" &&
        !Array.isArray(parsed) &&
        typeof parsed.daemonVersion === "string"
      ) {
        return {
          content: [{ type: "text", text: formatStatus(parsed) }],
          details: parsed as Record<string, unknown>,
        };
      }
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        const record = parsed as Record<string, any>;
        const code =
          typeof record.error === "string"
            ? record.error
            : record.daemonRunning === false
              ? "daemon_not_running"
              : "status_failed";
        const summary =
          typeof record.hint === "string"
            ? record.hint
            : typeof record.summary === "string"
              ? record.summary
              : code;
        return failureOutcome({
          code,
          summary,
          state: typeof record.controlState === "string" ? record.controlState : undefined,
          raw: record,
        });
      }
      const f = rawFailure(run, "status");
      return failureOutcome({
        code: f.code,
        summary: f.message,
        raw: { stdout: run.stdout, stderr: run.stderr, exitCode: run.exitCode },
      });
    },
  });

  pi.registerTool({
    name: "mark_stop",
    label: "Mark: stop",
    description: "Immediately stop/abort agent control. Use this if anything goes wrong.",
    parameters: Type.Object({}),
    executionMode: "sequential",
    async execute(_toolCallId, _params, _signal, _onUpdate, _ctx) {
      return actOutcome(["stop", "--json"], "stop");
    },
  });

  pi.registerTool({
    name: "mark_resume",
    label: "Mark: resume",
    description:
      "Resume agent control after a user pause/stop. Only call after the user explicitly confirms they want control resumed.",
    promptGuidelines: [
      "Only call mark_resume after the user explicitly confirms they want agent control resumed following a pause or stop.",
    ],
    parameters: Type.Object({}),
    executionMode: "sequential",
    async execute(_toolCallId, _params, _signal, _onUpdate, _ctx) {
      return actOutcome(["resume", "--json"], "resume");
    },
  });
}
