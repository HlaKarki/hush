import { createHash } from "node:crypto";
import { readdirSync } from "node:fs";
import type { SnapshotChange } from "./diff";
import type { FailedLoad } from "./loads";
import type { Used } from "./reads";

export type TaskEvent =
  | { type: "page"; page: string }
  | { type: "navigated"; page: string; url: string }
  | { type: "closed"; page: string }
  | { type: "console"; page: string; text: string }
  | { type: "pageerror"; page: string; text: string }
  | { type: "missed"; page: string; x: number; y: number; through: boolean }
  | { type: "holding"; page: string; button: string }
  | { type: "blocked"; url: string }
  | { type: "owned"; host: string; space: string }
  | { type: "filled"; page: string; host: string }
  | { type: "crashed"; page?: string; url: string; reason: "crashed" | "out_of_memory" }
  | { type: "dialog"; page: string; kind: string; message: string; default?: string; answered?: "accepted" | "dismissed" }
  | { type: "answer_failed"; page: string; kind: string; reason: string }
  | { type: "dialog_timeout"; page?: string; kind: string; message: string }
  | { type: "refused"; kind: "permission" | "signin" | "app" | "filechooser" | "extension" | "popup" | "menu"; detail?: string; origin?: string }
  | { type: "download"; state: "started" | "done" | "failed"; url: string; path: string; reason?: string }
  | { type: "finished"; ok: boolean; value?: string; error?: string }
  | { type: "paused"; reason: string }
  | { type: "resumed" }
  | { type: "handoff"; answer: "done" | "cancelled" | "lost" }
  | { type: "approval"; answer: "approved" | "rejected" | "lost" }
  | { type: "dropped"; count: number };

export type Proof = {
  page: string | null;
  url: string;
  title: string;
  failed?: FailedLoad[];
  snapshot: SnapshotChange | { kind: "error" | "skipped"; text: string };
};

export class ToolError extends Error {
  constructor(readonly code: string, message: string, readonly proof?: Proof, readonly events: TaskEvent[] = []) {
    super(message);
    this.name = "ToolError";
  }
}

// shot is a base64 JPEG of the page as it shows, or null when there was none to take.
export type Frame = { url: string; title: string; shot: string | null };
export type StartArgs = { name: string; space: string; allow: string[]; take?: boolean };
export type Started = { task: string; space: string; resumed: boolean; paused: string | null; lent?: boolean;
  owned?: { site: string; space: string }[];
  // Sites no Space owns that the user used in other Spaces, newest first. Times are epoch seconds, and here is this Space's.
  used?: Used[] };
export type Executed = { value?: string; proof: Proof; events: TaskEvent[]; ms: number; paused?: true };

export const AsyncFunction = (async () => {}).constructor as new (...args: string[]) => (...args: unknown[]) => Promise<unknown>;
export const helperNames = ["page", "context", "pages", "use", "snapshot", "ref", "screenshot", "cdp"];
const valueCap = 20_000;
export const stageLost = "the control you staged is no longer on its page, so take a new snapshot and call approve again if the step still needs the user's OK";
export const eventCap = 200;
export const textCap = 500;
export const proofSnapshotCap = 40_000;
// Code that returns a value already read what it needed, and a long page cost about 15,000 tokens a step, so its snapshot is short.
export const valueSnapshotCap = 4_000;
export const toolSnapshotCap = 80_000;

export type ShotOptions = { page?: string; fullPage?: boolean; ref?: string };

export function hostOf(url: string): string {
  try {
    return new URL(url).hostname;
  } catch {
    return url;
  }
}

export function within<T>(ms: number, work: Promise<T>, timeout: () => Error): Promise<T> {
  let timer: Timer;
  return Promise.race([
    work.finally(() => clearTimeout(timer)),
    new Promise<never>((_, reject) => { timer = setTimeout(() => reject(timeout()), ms); }),
  ]);
}

export function clipChange(change: SnapshotChange, cap: number): SnapshotChange {
  if (change.kind === "none" || change.text.length <= cap) return change;
  // A cut at the end drops the page's content whenever its menus come first, so the main landmark leads.
  const text = change.kind === "full" ? mainFirst(change.text) : change.text;
  return { kind: change.kind, text: `${text.slice(0, cap)}\n[${cap} of ${change.text.length} characters shown, so read a part with locator.ariaSnapshot() in execute]` };
}

function mainFirst(text: string): string {
  const lines = text.split("\n");
  const depth = (line: string) => line.search(/\S/);
  const start = lines.findIndex(line => /^\s*- main\b/.test(line));
  if (start < 0) return text;
  let end = start + 1;
  while (end < lines.length && depth(lines[end]!) > depth(lines[start]!)) end++;
  return [...lines.slice(start, end), ...lines.slice(0, start), ...lines.slice(end)].join("\n");
}

export function crashLine(reason: "crashed" | "out_of_memory"): string {
  return reason === "out_of_memory" ? "ran out of memory" : "crashed";
}

export function failureCode(error: unknown): string {
  if (error instanceof ToolError) return error.code;
  return /path_not_allowed/.test(String(error)) ? "path_not_allowed" : "code_failed";
}

export function describe(error: unknown): string {
  if (!(error instanceof Error)) return `the code threw ${render(error)}`;
  let text = error instanceof ToolError || error.name === "Error" ? error.message : `${error.name}: ${error.message}`;
  // Playwright colors its call log for terminals, and the codes would reach the agent as noise.
  text = text.replace(/\u001b\[[0-9;]*m/g, "");
  // Playwright appends a long call log, and its first lines say what it was waiting for.
  const log = text.indexOf("Call log:");
  if (log >= 0) text = text.slice(0, log) + text.slice(log).split("\n").slice(0, 4).join("\n");
  if (text.includes("aria-ref=")) text += "\nRefs change when the page does, so take a new snapshot.";
  // The Function constructor puts two header lines before the body.
  const line = error.stack?.match(/at (?:async )?anonymous \([^)]*:(\d+):\d+\)/)?.[1];
  if (line && Number(line) > 2) text += `\nat line ${Number(line) - 2} of the code`;
  return clip(text.trim(), 2000);
}

export function render(value: unknown): string | undefined {
  if (value === undefined) return undefined;
  if (typeof value === "string") return clip(value, valueCap);
  let text: string;
  try {
    text = JSON.stringify(value, (_key, v) => (typeof v === "bigint" ? v.toString() : v)) ?? String(value);
  } catch {
    text = String(value);
  }
  return clip(text, valueCap);
}

export function clip(text: string, cap: number): string {
  return text.length <= cap ? text : `${text.slice(0, cap)}[${text.length - cap} more characters cut]`;
}

export function sha12(text: string): string {
  return createHash("sha256").update(text).digest("hex").slice(0, 12);
}

export function lastShot(dir: string): number {
  try {
    return Math.max(0, ...readdirSync(dir).map(name => Number.parseInt(name, 10)).filter(Number.isFinite));
  } catch {
    return 0;
  }
}
