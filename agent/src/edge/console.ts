import { Console } from "node:console";
import { Writable } from "node:stream";
import type { Logged } from "../logged";

// stdout carries the protocol, so nothing script code logs may reach it, by any of console's methods.
export function setConsole(logged: Logged) {
  const add = (text: string) => logged.add(text.replace(/\n$/, ""));
  const sink = new Writable({ decodeStrings: false, write(text, _, done) { add(String(text)); done(); } });
  const quiet = Object.fromEntries(Object.keys(console).map(name => [name, () => {}]));
  const write = (...parts: unknown[]) => add(parts.map(part => typeof part === "string" ? part : new TextDecoder().decode(part as Uint8Array)).join(""));
  globalThis.console = { ...quiet, ...new Console({ stdout: sink, stderr: sink }), write } as unknown as typeof console;
}
