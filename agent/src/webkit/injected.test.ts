import { expect, test } from "bun:test";
import { createContext, runInContext } from "node:vm";
import { pageScripts } from "./injected";

type Post = { type: string; message: unknown; stack?: unknown };

// A window as the page script finds it. A browser answers for a named element from the window's prototype, so `named` sits there too.
function load(named: Record<string, unknown> = {}) {
  const posts: Post[] = [], heard: Record<string, (event: object) => void> = {};
  const page = createContext({ named, posts, heard });
  runInContext(`globalThis.window = globalThis;
    Object.setPrototypeOf(globalThis, Object.assign(Object.create(Object.prototype), named));
    globalThis.EventTarget = class { addEventListener(type, listener) { heard[type] = listener; } };
    globalThis.addEventListener = (...args) => EventTarget.prototype.addEventListener.call(window, ...args);
    globalThis.MutationObserver = class {};
    globalThis.webkit = { messageHandlers: { hush: { postMessage: body => posts.push(body) } } };`, page);
  runInContext(pageScripts().script, page);
  return { posts, started: runInContext("typeof globalThis.__hush", page) === "function",
    fire: (type: string, event: object) => heard[type]!({ ...event, target: runInContext("window", page) }) };
}

test("the page script starts beside an element named __hush", () => {
  expect(load().started).toBe(true);
  expect(load({ __hush: { tagName: "P" } }).started).toBe(true);
});

test("the console hook starts beside an element named __hushHooked", () => {
  const texts: string[] = [];
  const page = createContext({ texts });
  runInContext(`globalThis.window = globalThis;
    Object.setPrototypeOf(globalThis, Object.assign(Object.create(Object.prototype), { __hushHooked: { tagName: "P" } }));
    globalThis.console = { error() {} };
    globalThis.webkit = { messageHandlers: { hushConsole: { postMessage: body => texts.push(body.text) } } };`, page);
  runInContext(pageScripts().hook, page);
  runInContext(`console.error("lost", 7)`, page);
  expect(texts).toEqual(["lost 7"]);
});

test("an error's text is cut before it is sent, and one that is no text goes as it is", () => {
  const long = "x".repeat(5000), cut = "x".repeat(4000);
  const { posts, fire } = load();
  fire("error", { message: long, error: { stack: long } });
  fire("error", { message: "short", error: { stack: 7 } });
  fire("error", { message: "short", error: null });
  fire("unhandledrejection", { reason: { message: long } });
  fire("unhandledrejection", { reason: 7 });
  expect(posts.map(({ message, stack }) => [message, stack])).toEqual([[cut, cut], ["short", 7], ["short", null], [cut, undefined], ["7", undefined]]);
});
