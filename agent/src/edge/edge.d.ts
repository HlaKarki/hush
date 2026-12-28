// What the agent asks of the engine it runs on. `#edge` is bun.ts here, and edge.test.ts holds that file to this one.

// `run` names the Ask Claude chat this agent works for, and `socket` a Hush other than the default one.
export const config: { run: string | undefined; socket: string | undefined; idleMs: number; sliceMs: number; progressMs: number };

export type Timer = object | number;
export function setTimeout(run: () => void, ms?: number): Timer;
export function clearTimeout(timer: Timer | undefined): void;
export function setInterval(run: () => void, ms: number): Timer;
export function clearInterval(timer: Timer | undefined): void;
export function sleep(ms: number): Promise<void>;
export function now(): number;

export function uuid(): string;
export function sha256(text: string): string;

// stdout carries the protocol, so everything else a person should see goes here.
export function log(...parts: unknown[]): void;
// Throws once the code that runs now is done, so the engine reports the error and nothing else stops.
export function raise(error: unknown): void;

export const defaultSocket: string;
export type Pipe = {
  readonly closed: boolean;
  send(id: number, verb: string, args: Record<string, unknown>): void;
  // Hears the lines that came in one read together.
  onLines(hear: (lines: string[]) => void): void;
  onClose(hear: () => void): () => void;
  close(): void;
};
// Rejects with the error's code, like ENOENT, when nothing listens at the path.
export function openPipe(path: string): Promise<Pipe>;
// The arguments of wk.prepare, which give a connection the script Hush runs in its pages.
export function prepare(): Record<string, unknown>;

export function tasksRoot(socket: string): string;
// Each call names the task's next screenshot, numbered on from the ones it has.
export function shotNames(tasksRoot: string, task: string): () => string;
export function readShot(path: string): string;
export function copyShot(from: string, to: string): void;
// Names and base64 bytes, in order. Refuses them all when one is outside the folders an upload may come from.
export function readUploads(paths: string[], tasksRoot: string): { name: string; buffer: string }[];

export function compile(names: string[], code: string): (...args: unknown[]) => Promise<unknown>;
// The line of compiled code an error's stack names, counted from 1.
export function codeLine(stack: string): number | undefined;

// Playwright's own.
export type UrlMatcher = (base: string | undefined, url: string, match: unknown, webSocket?: boolean) => boolean;
export function urlMatcher(): UrlMatcher;
export function pageSource(): string;

export interface URL { readonly href: string; readonly origin: string; readonly host: string; readonly hostname: string; readonly pathname: string; readonly search: string; readonly hash: string }
export const URL: new (url: string, base?: string) => URL;
export interface URLSearchParams extends Iterable<[string, string]> {}
export const URLSearchParams: new (init: string | Record<string, string>) => URLSearchParams;
export interface Buffer extends Uint8Array { toString(encoding?: "utf8" | "base64" | "hex"): string }
export const Buffer: { from(text: string, encoding?: "utf8" | "base64" | "hex"): Buffer };
