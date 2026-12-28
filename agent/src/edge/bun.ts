import { createHash, randomUUID } from "node:crypto";
import { copyFileSync, mkdirSync, readdirSync, readFileSync } from "node:fs";
import { createConnection } from "node:net";
import { homedir } from "node:os";
import { basename, dirname, join } from "node:path";
import { pageScripts } from "../webkit/injected";
import type { Pipe, Timer } from "./edge";
import { encode } from "./encode";
import { outsideFolders, uploadFolders, uploadRefusal } from "./uploads";

export type { Pipe, Timer, UrlMatcher } from "./edge";
export { pageSource, urlMatcher } from "./playwright";

export const config = {
  run: process.env.HUSH_RUN,
  socket: process.env.HUSH_SOCKET,
  idleMs: Number(process.env.HUSH_AGENT_IDLE_MS) || 10 * 60_000,
  sliceMs: Number(process.env.HUSH_AGENT_SLICE_MS) || 600_000,
  progressMs: Number(process.env.HUSH_AGENT_PROGRESS_MS) || 60_000,
};

export const setTimeout = (run: () => void, ms?: number): Timer => globalThis.setTimeout(run, ms);
export const clearTimeout = (timer: Timer | undefined) => globalThis.clearTimeout(timer as NodeJS.Timeout | undefined);
export const setInterval = (run: () => void, ms: number): Timer => globalThis.setInterval(run, ms);
export const clearInterval = (timer: Timer | undefined) => globalThis.clearInterval(timer as NodeJS.Timeout | undefined);
export const sleep = (ms: number): Promise<void> => Bun.sleep(ms);
export const now = () => performance.now();

export const uuid = (): string => randomUUID();
export const sha256 = (text: string) => createHash("sha256").update(text).digest("hex");

// setConsole gives script code another console, so this one keeps bun's.
const { error: say } = console;
export const log = (...parts: unknown[]) => say(...parts);
export const raise = (error: unknown) => queueMicrotask(() => { throw error; });

export const defaultSocket = join(homedir(), "Library/Application Support/Hush WebKit/control.sock");

export async function openPipe(path: string): Promise<Pipe> {
  const socket = createConnection(path);
  await new Promise<void>((resolve, reject) => {
    socket.once("connect", resolve);
    socket.once("error", reject);
  });
  socket.setEncoding("utf8");
  socket.on("error", () => {});
  return {
    get closed() { return socket.destroyed; },
    send: (id, verb, args) => void socket.write(encode({ id, verb, args }) + "\n"),
    onLines(hear) {
      let rest = "";
      socket.on("data", (chunk: string) => {
        const lines = (rest + chunk).split("\n");
        rest = lines.pop()!;
        hear(lines);
      });
    },
    onClose(hear) {
      socket.once("close", hear);
      return () => void socket.off("close", hear);
    },
    close: () => void socket.destroy(),
  };
}

export const prepare = (): Record<string, unknown> => pageScripts();

export const tasksRoot = (socket: string) => join(dirname(socket), "tasks");

export function shotNames(root: string, task: string): () => string {
  const dir = join(root, task, "shots");
  let last = lastShot(dir);
  return () => {
    mkdirSync(dir, { recursive: true });
    return `${++last}.png`;
  };
}

function lastShot(dir: string): number {
  try {
    return Math.max(0, ...readdirSync(dir).map(name => Number.parseInt(name, 10)).filter(Number.isFinite));
  } catch {
    return 0;
  }
}

export const readShot = (path: string) => readFileSync(path).toString("base64");
export const copyShot = (from: string, to: string) => copyFileSync(from, to);

export function readUploads(paths: string[], root: string): { name: string; buffer: string }[] {
  const outside = outsideFolders(paths, uploadFolders([root]));
  if (outside) throw new Error(uploadRefusal(outside));
  return paths.map(path => ({ name: basename(path), buffer: readFileSync(path).toString("base64") }));
}

const AsyncFunction = (async () => {}).constructor as new (...args: string[]) => (...args: unknown[]) => Promise<unknown>;
export const compile = (names: string[], code: string) => new AsyncFunction(...names, code);

export function codeLine(stack: string): number | undefined {
  // The Function constructor puts two header lines before the body.
  const line = Number(/at (?:async )?anonymous \([^)]*:(\d+):\d+\)/.exec(stack)?.[1]) - 2;
  return line > 0 ? line : undefined;
}

// setGlobals puts the agent's own URL and Buffer in the place of bun's, and those ask here.
const { URL: BunURL, Buffer: BunBuffer } = globalThis;
export const asciiHost = (name: string): string | null => BunURL.parse(`http://${name}/`)?.hostname ?? null;
export const hostBuffer = (value: unknown): boolean => BunBuffer.isBuffer(value);
