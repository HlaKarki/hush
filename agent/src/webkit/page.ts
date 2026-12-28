// A Playwright-shaped page for an engine with no CDP: the parts of the API execute code uses, built on Playwright's own
// injected script in Hush's world and on trusted input Hush hands the web view.
import { clearTimeout, copyShot, readShot, readUploads, setTimeout, sleep, uuid } from "#edge";
import { Buffer } from "../buffer";
import { ToolError } from "../session";
import { URL } from "../url";
import { givenRefs } from "./injected";
import { Network, networkEvents, noRouting, urlMatches, type UrlMatch } from "./network";
import { markOf, nextMark } from "./refs";

class TimeoutError extends Error { name = "TimeoutError"; }

// Code that reaches for a part of Playwright WebKit can't serve gets this, so it fails at once with a reason.
export class MissingError extends Error { name = "Error"; }

export type WkEvent = { type: string; seq: number; page?: string; [key: string]: any };

// Every pushed line for one task, numbered, so a wait set up after an event still finds it.
export class Feed {
  private events: WkEvent[] = [];
  private next = 0;
  private waiters = new Set<{ test: (event: WkEvent) => boolean; resolve: (event: WkEvent) => void }>();

  get seq(): number { return this.next; }

  push(line: Record<string, any>): WkEvent {
    const event = { ...line, seq: ++this.next } as WkEvent;
    this.events.push(event);
    if (this.events.length > 2000) this.events.splice(0, 1000);
    for (const waiter of [...this.waiters]) {
      if (!waiter.test(event)) continue;
      this.waiters.delete(waiter);
      waiter.resolve(event);
    }
    return event;
  }

  since(seq: number, page?: string): WkEvent[] {
    return this.events.filter(event => event.seq > seq && (!page || event.page === page));
  }

  wait(test: (event: WkEvent) => boolean, ms: number, after = -1): Promise<WkEvent> {
    if (after >= 0) {
      const seen = this.events.find(event => event.seq > after && test(event));
      if (seen) return Promise.resolve(seen);
    }
    return new Promise((resolve, reject) => {
      const waiter = { test, resolve: (event: WkEvent) => { clearTimeout(timer); resolve(event); } };
      this.waiters.add(waiter);
      const timer = setTimeout(() => {
        this.waiters.delete(waiter);
        reject(new TimeoutError(`no matching event in ${ms} ms`));
      }, ms);
    });
  }
}

// What a page needs from its task: Hush's wk verbs, the feed, the folders and the task's other pages.
export interface Wire {
  readonly feed: Feed;
  readonly tasksRoot: string;
  // The script asking now ran out of time, was cancelled, or ended before the user had the page, so nothing it does may land.
  readonly stopped: boolean;
  // What a script that uses this stopped wire's page or context hears, or nothing while no script runs.
  refusal?(page?: string): Error | undefined;
  // The wire of the listener that hears an event right now.
  readonly ear?: Wire;
  // The same script's wire for the calls a method makes on its way, and the wire that one came from.
  readonly within?: Wire;
  readonly outside?: Wire;
  // Counts a call the code made as open until it settles.
  counted?<T>(call: () => Promise<T>): Promise<T>;
  // Ties a listener to the script that sets it, so it goes quiet when that script is stopped.
  bind<T>(listener: (value: T) => void): (value: T) => void;
  call(page: string, verb: string, args?: Record<string, unknown>, ms?: number): Promise<any>;
  context(): unknown;
  newPage(): Promise<Page>;
  nextPage(after: number, ms: number): Promise<Page>;
  dialogFor(page: Page): Promise<WkDialog>;
  log(entry: Record<string, unknown>): void;
  missed(page: string, at: Point, through: boolean): void;
}

type Point = { x: number; y: number };
type FrameInfo = { name: string; parent: string | null; iframe: string };
type Text = string | RegExp;
type Element = any;
type FilePayload = { name: string; mimeType: string; buffer: Buffer };

const quoteText = (text: Text, exact?: boolean) => text instanceof RegExp ? String(text) : JSON.stringify(text) + (exact ? "s" : "i");
const quoteAttr = (text: Text, exact?: boolean) => text instanceof RegExp ? String(text)
  : `"${text.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"${exact ? "s" : "i"}`;
const roleSelector = (role: string, options: { name?: Text; exact?: boolean } = {}) =>
  `internal:role=${role}${options.name !== undefined ? `[name=${quoteAttr(options.name, options.exact)}]` : ""}`;

// The keys code presses most, as the character AppKit puts in the event and the US key code.
const keys: Record<string, [string, number]> = {
  Enter: ["\r", 36], Tab: ["\t", 48], Backspace: ["\u007f", 51], Escape: ["\u001b", 53], Delete: ["\uf728", 117],
  ArrowUp: ["\uf700", 126], ArrowDown: ["\uf701", 125], ArrowLeft: ["\uf702", 123], ArrowRight: ["\uf703", 124],
  Home: ["\uf729", 115], End: ["\uf72b", 119], PageUp: ["\uf72c", 116], PageDown: ["\uf72d", 121], " ": [" ", 49], Space: [" ", 49],
};
const letterCodes = "asdfhgzxcv_bqweryt123465=97-80]ou[ip_lj'k;\\,/nm.";
const codeFor = (char: string) => Math.max(0, letterCodes.indexOf(char.toLowerCase()));
const modNames: Record<string, string> = { Meta: "cmd", Control: "ctrl", Shift: "shift", Alt: "opt", ControlOrMeta: "cmd" };
// With Cmd, a page leaves these letters to the app's menu, which an agent's key never reaches.
const menuKeys = ["c", "v", "x", "z"];

// The agent runs from its checkout, so it can be newer than the Hush it drives, which then refuses a shortcut and answers false to a selector.
const olderHush = () => new MissingError("this Hush is older than its agent and can't do that yet, so ask the user to update it with Restart to Update in the Hush menu");

// The element under a point, or the one with the focus when there is no point, looked for through open shadow roots.
const reached = `const pick = root => spot ? root.elementFromPoint(spot.x, spot.y) : root.activeElement;
  let el = pick(document);
  for (let inner; el?.shadowRoot && (inner = pick(el.shadowRoot)) && inner !== el;) el = inner;`;

// WebKit's page points carry the scroll and any zoom, so the iframe's corners go through the same map and line a point up with its client rect.
const framePoints = `const flat = typeof webkitConvertPointFromNodeToPage !== "function" || typeof webkitConvertPointFromPageToNode !== "function";
  const toPage = (el, x, y) => { if (!flat) return webkitConvertPointFromNodeToPage(el, new WebKitPoint(x, y)); const r = el.getBoundingClientRect(); return { x: r.left + x, y: r.top + y }; };
  const toNode = (el, x, y) => { if (!flat) return webkitConvertPointFromPageToNode(el, new WebKitPoint(x, y)); const r = el.getBoundingClientRect(); return { x: x - r.left, y: y - r.top }; };
  const mapOf = el => { const zoom = el.currentCSSZoom ?? 1, rect = el.getBoundingClientRect(), s = getComputedStyle(el), px = name => parseFloat(s[name]);
    const width = el.offsetWidth * zoom, height = el.offsetHeight * zoom;
    const corners = [[0, 0], [width, 0], [width, height], [0, height]].map(([x, y]) => toPage(el, x, y));
    const xs = corners.map(p => p.x), left = Math.min(...xs), top = Math.min(...corners.map(p => p.y));
    return { zoom, rect, left, top, scale: (Math.max(...xs) - left) / rect.width || 1, x: px("borderLeftWidth") + px("paddingLeft"), y: px("borderTopWidth") + px("paddingTop"),
      width: el.clientWidth - px("paddingLeft") - px("paddingRight"), height: el.clientHeight - px("paddingTop") - px("paddingBottom") }; };
  const outOf = (el, p) => { const map = mapOf(el), at = toPage(el, (map.x + p.x) * map.zoom, (map.y + p.y) * map.zoom);
    return { x: map.rect.left + (at.x - map.left) / map.scale, y: map.rect.top + (at.y - map.top) / map.scale }; };
  const into = (el, p) => { const map = mapOf(el);
    const at = toNode(el, map.left + (p.x - map.rect.left) * map.scale, map.top + (p.y - map.rect.top) * map.scale);
    const x = at.x / map.zoom - map.x, y = at.y / map.zoom - map.y;
    return x >= 0 && y >= 0 && x < map.width && y < map.height ? { x, y } : null; };`;

// A disabled control under a click. One with pointer-events: none is through, since the click goes to whatever is behind it.
const disabledUnder = `const kinds = "button, input, select, textarea", hit = spot && el?.closest(kinds);
  const behind = !spot || !el || hit ? null : [...el.querySelectorAll(kinds), ...el.shadowRoot?.querySelectorAll(kinds) ?? []].find(control => {
    const r = control.getBoundingClientRect();
    return spot.x >= r.left && spot.x < r.right && spot.y >= r.top && spot.y < r.bottom && control.matches(":disabled")
      && getComputedStyle(control).pointerEvents === "none" && control.checkVisibility({ visibilityProperty: true });
  });
  const input = globalThis.__hushInput, off = hit?.matches(":disabled") || behind;
  if (off && input.left === undefined) { input.left = 0; globalThis.navigation?.addEventListener("navigate", () => { input.left++; }); }
  const disabled = off ? { through: Boolean(behind), click: input.click, left: input.left, born: performance.timeOrigin } : undefined;`;

// last is when the frame heard its latest input of this type, or -1 when it can't tell.
type InputTarget = { type: string; spot: Point | null; frame: string | null; last: number; disabled?: { through: boolean; click: number; left: number; born: number } };

// The frame a button went down in, and the feed's place just before.
type Press = { frame: string | null; seq: number };

// A stopped script waits here for good. A refusal would let a loop that catches it spin without a pause, which holds up every task's calls.
export function never(): Promise<never> {
  return new Promise(() => {});
}

// A wait that sends Hush nothing would still time out for a stopped script, so it asks here before it settles.
export async function settled<T>(wire: { readonly stopped: boolean }, wait: Promise<T>): Promise<T> {
  try {
    return await wait;
  } finally {
    if (wire.stopped) await never();
  }
}

type Method = (this: unknown, ...args: unknown[]) => unknown;
const waits = (value: unknown): value is Method => typeof value === "function" && (value as { [Symbol.toStringTag]?: string })[Symbol.toStringTag] === "AsyncFunction";

// Names the method code asked for that WebKit has no way to serve, rather than letting it read as undefined.
export function strict<T extends object>(target: T, what: string, own: Partial<T> = {}, enter?: (method: Method) => Method): T {
  return new Proxy(target, {
    get(object, key, receiver) {
      if (Object.hasOwn(own, key)) return own[key as keyof T];
      const value = Reflect.get(object, key, receiver);
      if (enter && typeof value === "function" && key !== "constructor") return enter(value as Method);
      if (typeof key === "symbol" || key in object || ["then", "toJSON", "constructor", "inspect", "asymmetricMatch", "$$typeof"].includes(key)) return value;
      return () => { throw new MissingError(`${what}.${key}() isn't available in Hush's WebKit engine, which has no CDP, so do it another way or with page.evaluate`); };
    },
  });
}

// A loop that catches a refusal which comes back at once leaves no turn for anything else, a time limit included, so each refusal takes this long.
export const refusalPause = 10;

// A loop that catches a throw may never wait, so after this many in one turn a method that only builds or reads answers as before.
const throwsPerTurn = 100;
let thrown = 0;
function mayThrow(): boolean {
  if (thrown === 0) setTimeout(() => { thrown = 0; }, 0);
  return ++thrown <= throwsPerTurn;
}

// Any method of a page whose script was stopped fails before it starts. With no script running only the stopped code can be asking, so it waits for good.
export function refused(wire: Wire, page: string | undefined, method: Method): Method | undefined {
  if (!wire.stopped) return undefined;
  const refusal = wire.refusal?.(page);
  if (waits(method)) return refusal ? async () => { await sleep(refusalPause); throw refusal; } : never;
  return refusal && mayThrow() ? () => { throw refusal; } : undefined;
}

// A click takes several calls to Hush, and the event is over after the first, so what a listener starts keeps the listener's wire to its end.
// A method can call others, so its body runs on the wire within and only the call the code made counts.
function entered(host: Page, method: Method, through: (host: Page) => object): Method {
  const no = refused(host.wire, host.id, method);
  if (no || !waits(method)) return no ?? method;
  const wire = host.wire.ear ?? host.wire, within = wire.within ?? wire;
  if (within === host.wire) return method;
  const run = (args: unknown[]) => method.apply(through(host.as(within)), args) as Promise<unknown>;
  return (...args) => {
    const call = wire.counted ? wire.counted(() => run(args)) : run(args);
    // Code can keep a call and await it after it failed, so the failure must not count as unhandled until then.
    call.catch(() => {});
    return call;
  };
}

async function poll(test: () => Promise<boolean>, timeout: number, what: string, said = timeout) {
  const until = Date.now() + timeout;
  while (!(await test())) {
    if (Date.now() > until) throw new TimeoutError(`${what}: Timeout ${said}ms exceeded.`);
    await sleep(50);
  }
}

type LoadState = "load" | "domcontentloaded" | "commit";

const loadStates = ["load", "domcontentloaded", "networkidle", "commit"];

// Hush's WebKit engine can't tell when the network goes idle, so networkidle waits for the full load.
function loadState(method: string, name: string, asked: unknown = "load"): LoadState {
  if (!loadStates.includes(asked as string)) throw new Error(`page.${method}: ${name}: expected one of (${loadStates.join("|")})`);
  return asked === "networkidle" ? "load" : asked as LoadState;
}

// A stopped load goes complete with no DOMContentLoaded, so either one ends the wait.
const parsedDocument = `if (document.readyState === "complete" || performance.getEntriesByType("navigation")[0]?.domContentLoadedEventStart > 0) return;
  await new Promise(done => {
    addEventListener("DOMContentLoaded", done, { once: true });
    document.addEventListener("readystatechange", () => { if (document.readyState === "complete") done(); });
  });`;

function cancelled(event: WkEvent): boolean {
  return event.phase === "fail" && event.domain === "NSURLErrorDomain" && event.code === -999;
}

function began(event: WkEvent): boolean {
  return event.type === "nav" && ["start", "blocked"].includes(event.phase);
}

// WebKit can tell of a new load before it ends the one it replaced, so a start counts until an end matches it.
export function inFlight(events: WkEvent[]): boolean {
  const navs = events.filter(e => e.type === "nav");
  const since = navs.slice(navs.findLastIndex(e => e.phase === "finish") + 1);
  let open = 0;
  for (const { phase, stayed } of since) {
    if (phase === "start") open++;
    // A committed load that gets replaced reports no end, so the next commit leaves only its own load open.
    if (phase === "commit") open = 1;
    if (phase === "fail" && !stayed) open = Math.max(0, open - 1);
  }
  return open > 0;
}

function sameDocument(from: string, to: string): boolean {
  try {
    const a = new URL(from), b = new URL(to);
    return b.hash !== "" && a.href.split("#")[0] === b.href.split("#")[0];
  } catch {
    return false;
  }
}

export class WkDialog {
  private answer?: "accepted" | "dismissed";
  constructor(readonly host: Page, private readonly kind: string, private readonly text: string,
              private readonly fill: string, private readonly onAnswer: (how: "accepted" | "dismissed") => void) {}
  as(wire: Wire): WkDialog {
    const host = this.host.as(wire);
    return strict<WkDialog>(this, "dialog", { host }, method => refused(wire, host.id, method) ?? method);
  }
  type() { return this.kind; }
  message() { return this.text; }
  defaultValue() { return this.fill; }
  get answered() { return this.answer; }
  async accept(text?: string) { await this.reply("accepted", { accept: true, text: text ?? this.fill }); }
  async dismiss() { await this.reply("dismissed", { accept: false }); }
  private async reply(how: "accepted" | "dismissed", args: Record<string, unknown>) {
    // A stopped script's answer never goes out, so it must not count as one or the dialog tool's would be dropped.
    if (this.answer || this.host.wire.stopped) return;
    this.answer = how;
    this.onAnswer(how);
    try {
      await this.host.call("dialog", args);
    } catch (error) {
      this.answer = undefined;
      throw error;
    }
  }
}

export class Page {
  defaultTimeout = 10_000;
  navigationTimeout = 25_000;
  // WebKit takes a drag only as moves that carry the button, so the page keeps where the pointer is and the buttons it holds, the last pressed at the end.
  private pointer: Press & { x: number; y: number; held: (Press & { button: string })[] } = { x: 0, y: 0, frame: null, seq: 0, held: [] };
  closed = false;
  address: string;
  private readonly listeners = new Map<string, Map<(value: any) => void, (value: any) => void>>();
  private frameInfos = new Map<string, FrameInfo>();
  // Every session on a tab shares Hush's one map of frame names, so a frame gets a name that no other session gives.
  private readonly inputFrames = uuid();
  // The documents that gave refs, by the mark in front of each ref. `frame` is set until the page loads again, and an action needs it.
  private readonly documents = new Map<string, { frame?: string | null; iframe: string | null }>();
  private readonly views = new WeakMap<Wire, Page>();
  private toldFlat = false;
  private readonly bare: Page = this;
  readonly proxy: Page;
  readonly network: Network;

  constructor(readonly wire: Wire, readonly id: string, url: string) {
    this.address = url;
    this.proxy = strict(this, "page");
    this.network = new Network(this.proxy);
  }

  // The page as one script holds it: every call through it goes out on that script's wire, even from a callback Bun runs outside the script.
  as(wire: Wire): Page {
    let view = this.views.get(wire);
    if (!view) {
      const own: { wire: Wire; proxy?: Page } = { wire };
      const made: Page = strict<Page>(this.bare, "page", own, method => entered(made, method, host => host));
      // A page or a locator that a method hands back goes to the code, so it leaves on the wire whose calls count.
      own.proxy = wire.outside ? this.as(wire.outside) : made;
      view = made;
      this.views.set(wire, view);
    }
    return view;
  }

  // The session hands each pushed line for this page here first.
  heard(event: WkEvent) {
    if (event.type === "nav" && event.main !== false && (event.phase === "commit" || event.phase === "finish") && event.url) {
      this.address = event.url;
      // Hush forgets a document's frames at its commit, so their names start over too.
      if (event.phase === "commit") {
        this.frameInfos.clear();
        for (const document of this.documents.values()) document.frame = undefined;
      }
      this.emit(event.phase === "commit" ? "domcontentloaded" : "load", this.proxy);
    } else if ((event.type === "url" || (event.type === "nav" && event.stayed)) && event.url) {
      this.address = event.url;
    } else if (event.type === "closed") {
      this.closed = true;
      this.emit("close", this.proxy);
    }
  }

  // A dialog holds the page's scripts until it's answered, as under Playwright, so a call it refused waits for the answer and goes again.
  async call(verb: string, args: Record<string, unknown> = {}, ms?: number): Promise<any> {
    for (;;) {
      const seq = this.wire.feed.seq;
      try {
        return await this.send(verb, args, ms);
      } catch (error) {
        if (!(error instanceof Error && error.message.startsWith("dialog_open:"))) throw error;
        await this.wire.feed.wait(e => e.page === this.id && (e.type === "dialog_closed" || e.type === "closed"), 600_000, seq);
        if (this.closed) throw new Error("Target page, context or browser has been closed");
      }
    }
  }

  // The one place that moves the pointer, as each input goes out, so a script stopped between two inputs leaves it where the last one put it.
  private async send(verb: string, args: Record<string, any>, ms?: number): Promise<any> {
    // Without its own await this frame drops out of an error's stack, and the error loses the line of code it names.
    if (verb !== "input" || args.x === undefined || this.wire.stopped) return await this.wire.call(this.id, verb, args, ms);
    const was = this.pointer, { frame, seq } = was;
    const held = args.button && args.kind !== "drag" ? was.held.filter(press => press.button !== args.button) : was.held;
    const now = this.pointer = { x: args.x, y: args.y, frame, seq, held: args.kind === "down" ? [...held, { button: args.button, frame, seq }] : held };
    try {
      return await this.wire.call(this.id, verb, args, ms);
    } catch (error) {
      // An input Hush refused never reached the page, but one whose answer never came or can't be read can have.
      if (this.pointer === now && !/^(timeout|unreadable_reply): /.test(String((error as Error).message))) this.pointer = was;
      throw error;
    }
  }

  // The frame a button goes down in also hears it come up, wherever the pointer went by then.
  private pressIn(frame: string | null) {
    if (!this.wire.stopped) this.pointer = { ...this.pointer, frame, seq: this.wire.feed.seq };
  }

  emit(name: string, value: unknown) {
    for (const listener of [...this.listeners.get(name)?.values() ?? []]) {
      try { listener(value); } catch {}
    }
  }

  on(name: string, listener: (value: any) => void) {
    if (!["dialog", "close", "load", "domcontentloaded"].includes(name) && !networkEvents.has(name)) {
      throw new MissingError(`page.on("${name}") isn't available in Hush's WebKit engine, which has no CDP, so read the events in each result instead`);
    }
    if (this.wire.stopped) return this.proxy;
    let set = this.listeners.get(name);
    if (!set) this.listeners.set(name, set = new Map());
    set.set(listener, this.wire.bind(listener));
    return this.proxy;
  }
  addListener(name: string, listener: (value: any) => void) { return this.on(name, listener); }
  once(name: string, listener: (value: any) => void) {
    const once = (value: unknown) => { this.bare.off(name, once); listener(value); };
    return this.on(name, once);
  }
  off(name: string, listener: (value: any) => void) {
    this.listeners.get(name)?.delete(listener);
    return this.proxy;
  }
  removeListener(name: string, listener: (value: any) => void) { return this.off(name, listener); }
  drop(bound: WeakSet<object>) {
    for (const set of this.listeners.values()) for (const [listener, own] of set) if (bound.has(own)) set.delete(listener);
  }

  async waitForEvent(name: string, options: EventWait = {}) {
    return await settled(this.wire, this.nextEvent(name, options));
  }

  private async nextEvent(name: string, options: EventWait): Promise<any> {
    const timeout = typeof options === "function" ? this.defaultTimeout : options.timeout ?? this.defaultTimeout;
    if (networkEvents.has(name)) {
      const predicate = typeof options === "function" ? options : options.predicate;
      return this.waitForLoad(name, "waitForEvent", value => predicate ? predicate(value) : true, timeout);
    }
    const seq = this.wire.feed.seq;
    if (name === "popup") return this.wire.nextPage(seq, timeout);
    if (name === "dialog") return this.wire.dialogFor(this);
    if (name === "load" || name === "domcontentloaded" || name === "close") {
      const want = name === "close" ? (e: WkEvent) => e.type === "closed" : (e: WkEvent) => e.type === "nav" && e.phase === (name === "load" ? "finish" : "commit");
      const deadline = Date.now() + timeout;
      const end = await this.wire.feed.wait(e => e.page === this.id && want(e), timeout, seq).catch(() => {
        throw new TimeoutError(`page.waitForEvent: Timeout ${timeout}ms exceeded while waiting for event "${name}"`);
      });
      if (name === "domcontentloaded") await this.parsed("waitForEvent", end.seq, ["finish"], deadline, timeout);
      return this.proxy;
    }
    throw new MissingError(`page.waitForEvent("${name}") isn't available in Hush's WebKit engine, which has no CDP, so read the events in each result instead`);
  }

  async waitForRequest(match: UrlMatch | ((request: any) => unknown), options: { timeout?: number } = {}) {
    return await settled(this.wire, this.waitForLoad("request", "waitForRequest", this.loadTest(match), options.timeout ?? this.defaultTimeout));
  }

  async waitForResponse(match: UrlMatch | ((response: any) => unknown), options: { timeout?: number } = {}) {
    return await settled(this.wire, this.waitForLoad("response", "waitForResponse", this.loadTest(match), options.timeout ?? this.defaultTimeout));
  }

  // A function takes the request or response itself as Playwright's does, while a string or a pattern reads its URL.
  private loadTest(match: UrlMatch | ((value: any) => unknown)): (value: any) => unknown {
    if (typeof match === "function") return match as (value: any) => unknown;
    return value => urlMatches(match, value.url());
  }

  private waitForLoad(event: string, method: string, test: (value: any) => unknown, timeout: number): Promise<any> {
    return new Promise((resolve, reject) => {
      let done = false;
      const finish = (end: () => void) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        // A stopped script's own page would throw here, inside a timer, so this goes to the page beneath it.
        this.bare.off(event, listener);
        this.bare.off("close", closed);
        end();
      };
      const listener = async (value: any) => {
        try {
          if (await test(value)) finish(() => resolve(value));
        } catch (error) {
          finish(() => reject(error));
        }
      };
      const closed = () => finish(() => reject(new Error(`page.${method}: Target page, context or browser has been closed`)));
      const timer = timeout > 0 ? setTimeout(() => finish(() => reject(new TimeoutError(`page.${method}: Timeout ${timeout}ms exceeded while waiting for event "${event}"`))), timeout) : undefined;
      this.on(event, listener);
      this.on("close", closed);
    });
  }

  route(): never { throw noRouting("page.route"); }
  unroute(): never { throw noRouting("page.unroute"); }
  unrouteAll(): never { throw noRouting("page.unrouteAll"); }
  routeFromHAR(): never { throw noRouting("page.routeFromHAR"); }
  routeWebSocket(): never { throw noRouting("page.routeWebSocket"); }
  setExtraHTTPHeaders(): never { throw noRouting("page.setExtraHTTPHeaders"); }

  get holding(): string[] { return this.pointer.held.map(press => press.button); }

  url(): string { return this.address; }
  isClosed(): boolean { return this.closed; }
  context() { return this.wire.context(); }
  async bringToFront() {}
  setDefaultTimeout(ms: number) { if (!this.wire.stopped) this.defaultTimeout = ms; }
  setDefaultNavigationTimeout(ms: number) { if (!this.wire.stopped) this.navigationTimeout = ms; }

  // WKWebView.title can still hold the old title at didFinish, so the title comes from the document as Playwright's does.
  async title(): Promise<string> { return this.hush(null, "return document.title"); }
  async content(): Promise<string> { return this.hush(null, "return document.documentElement ? document.documentElement.outerHTML : ''"); }

  // A dialog during the load holds the load, so goto waits on through it as Playwright's does, and execute pauses.
  async goto(url: string, options: LoadWait = {}): Promise<null> {
    const until = loadState("goto", "waitUntil", options.waitUntil);
    const timeout = options.timeout ?? this.navigationTimeout;
    const target = new URL(url, this.address === "about:blank" ? undefined : this.address).href;
    const seq = this.wire.feed.seq;
    const inPage = sameDocument(this.address, target);
    await this.call("load", { url: target });
    if (inPage) {
      await this.wire.feed.wait(e => e.page === this.id && e.type === "url" && e.url === target, 2000, seq).catch(() => {});
      return null;
    }
    const ends = [until === "load" ? "finish" : "commit", "fail", "blocked"];
    const log = `\nCall log:\n  - navigating to "${target}", waiting until "${options.waitUntil ?? "load"}"`;
    const deadline = Date.now() + timeout;
    const ended = async (after: number) => {
      const end = await this.settled("goto", e => e.type === "nav" && ends.includes(e.phase), Math.max(1, deadline - Date.now()), after, log, timeout);
      return until === "domcontentloaded" && end.phase === "commit" ? this.parsed("goto", end.seq, ["finish", "fail", "blocked"], deadline, timeout, log) : end;
    };
    let end = await ended(seq);
    // A site's own redirect cancels the load it replaces, so the wait goes on with the load that follows.
    while (cancelled(end) && await this.replaced(end.seq, deadline)) end = await ended(end.seq);
    if (end.phase === "blocked") throw new Error(`page.goto: net::ERR_BLOCKED_BY_CLIENT at ${target}`);
    if (end.phase === "fail") throw new Error(`page.goto: ${end.text ?? "the navigation failed"} at ${target}`);
    return null;
  }

  async reload(options: LoadWait = {}) { return this.history("reload", "reload", options); }
  async goBack(options: LoadWait = {}) { return this.history("back", "goBack", options); }
  async goForward(options: LoadWait = {}) { return this.history("forward", "goForward", options); }

  // A pushState entry reports no load, so the address change ends the wait when no load comes with it.
  private async history(to: string, method: string, options: LoadWait): Promise<null> {
    const until = loadState(method, "waitUntil", options.waitUntil);
    const timeout = options.timeout ?? this.navigationTimeout;
    const seq = this.wire.feed.seq;
    const { moved } = await this.call("go", { to });
    if (!moved) return null;
    const deadline = Date.now() + timeout;
    const ends = [until === "load" ? "finish" : "commit", "fail", "blocked"];
    const first = await this.settled(method, e => began(e) || e.stayed === true || (to !== "reload" && e.type === "url"), timeout, seq);
    const load = first.type === "url" ? await this.arrived(seq) : first;
    if (!load || load.stayed) return null;
    const ended = (after: number) => this.settled(method, e => e.type === "nav" && ends.includes(e.phase), Math.max(1, deadline - Date.now()), after, "", timeout);
    let end = await ended(load.seq - 1);
    // WebKit can tell of the end of the load this one replaced after this one began.
    while (cancelled(end) && inFlight(this.wire.feed.since(-1, this.id).filter(e => e.seq <= end.seq))) end = await ended(end.seq);
    if (until === "domcontentloaded" && end.phase === "commit") end = await this.parsed(method, end.seq, ["finish", "fail", "blocked"], deadline, timeout);
    if (end.phase !== "blocked") return null;
    // A step moves the address before Hush refuses it and WebKit puts it back after, so a read lets that reach the feed.
    await this.hush(null, "return 0").catch(() => {});
    throw new Error(`page.${method}: net::ERR_BLOCKED_BY_CLIENT at ${end.url}`);
  }

  private async parsed(method: string, after: number, ends: string[], deadline: number, said: number, log = ""): Promise<WkEvent> {
    for (;;) {
      const left = Math.max(1, deadline - Date.now());
      // A read fails when its document goes, and then the feed tells what came next.
      const read = this.call("js", { body: parsedDocument, args: {} }, left)
        .then((): WkEvent => ({ type: "nav", phase: "parsed", seq: after }), error => { if (error instanceof ToolError) throw error; return never(); });
      const end = await Promise.race([read, this.settled(method, e => e.type === "nav" && (e.phase === "commit" || ends.includes(e.phase)), left, after, log, said)]);
      if (end.phase !== "commit") return end;
      after = end.seq;
    }
  }

  // A step in the history moves the address a few ms before its load begins, so only the page itself can tell that no load comes.
  private async arrived(after: number): Promise<WkEvent | undefined> {
    const here = () => this.hush(null, "return location.href === new URL(url).href", { url: this.address }).catch(() => true);
    const answered = (ms: number) => this.wire.feed.wait(e => e.page === this.id && (began(e) || e.stayed === true), ms, after);
    // WebKit can spell an address another way than Hush, so the reads stop after 500 ms and a load that starts later is missed.
    const over = answered(500)
      // A Leave this page? holds the load until it's answered, so the wait goes on while one was asked.
      .catch(() => { if (this.wire.feed.since(after, this.id).some(e => e.type === "dialog" && e.kind === "beforeunload")) return answered(this.navigationTimeout); })
      .then(() => true, () => true);
    while (!(await settled(this.wire, Promise.race([over, here()]))));
    return this.wire.feed.since(after, this.id).find(began);
  }

  // The address moves before its load commits, so until then the page can still show the old document under the new address.
  private async landed(method: string, deadline: number, said: number) {
    for (;;) {
      const seen = this.wire.feed.since(-1, this.id).filter(e => e.type === "nav"), after = seen.at(-1)?.seq ?? 0;
      const last = seen.findLast(e => ["start", "commit"].includes(e.phase));
      if (last?.phase === "start" && inFlight(seen)) {
        await this.settled(method, e => e.type === "nav" && ["commit", "fail", "blocked"].includes(e.phase), Math.max(1, deadline - Date.now()), after, "", said);
        if (this.wire.feed.since(after, this.id).some(e => e.phase === "blocked")) return;
      } else if (!(await this.arrived(after))) return;
    }
  }

  private async replaced(failed: number, deadline: number): Promise<boolean> {
    if (inFlight(this.wire.feed.since(-1, this.id).filter(e => e.seq <= failed))) return true;
    return this.wire.feed.wait(e => e.page === this.id && began(e), Math.min(1000, Math.max(1, deadline - Date.now())), failed)
      .then(() => true, () => false);
  }

  // A page that closes mid-load, as a crashed one does, reports no end for the load, so its close ends the wait.
  private async settled(method: string, test: (event: WkEvent) => boolean, timeout: number, seq: number, log = "", said = timeout): Promise<WkEvent> {
    const end = await this.wire.feed.wait(e => e.page === this.id && (e.type === "closed" || test(e)), timeout, seq).catch(() => {
      throw new TimeoutError(`page.${method}: Timeout ${said}ms exceeded.${log}`);
    });
    if (end.type === "closed") throw new Error(`page.${method}: Target page, context or browser has been closed`);
    return end;
  }

  async close() {
    if (this.closed) return;
    await this.call("close");
    await this.wire.feed.wait(e => e.page === this.id && e.type === "closed", 3000).catch(() => {});
  }

  // Runs in the page's own world like Playwright's evaluate, so page globals are there and Hush's helpers are not.
  async evaluate<T>(fn: string | ((arg: any) => T), arg?: unknown): Promise<T> {
    const body = typeof fn === "string" ? `return (${fn});` : `return await (${fn.toString()})(arg);`;
    return await this.call("js", { world: "page", body, args: { arg: arg ?? null } }, 600_000);
  }

  async waitForFunction(fn: string | ((arg: any) => unknown), arg?: unknown, options: { timeout?: number; polling?: number } = {}) {
    let value: unknown;
    await poll(async () => Boolean(value = await this.evaluate(fn as any, arg)), options.timeout ?? this.defaultTimeout, "page.waitForFunction");
    return value;
  }

  locator(selector: string, options?: { hasText?: Text }): Locator {
    const base = new Locator(this, selector, null);
    return options?.hasText !== undefined ? base.filter({ hasText: options.hasText }) : base;
  }
  getByRole(role: string, options: { name?: Text; exact?: boolean } = {}) { return this.locator(roleSelector(role, options)); }
  getByText(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:text=${quoteText(text, options.exact)}`); }
  getByLabel(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:label=${quoteText(text, options.exact)}`); }
  getByPlaceholder(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[placeholder=${quoteAttr(text, options.exact)}]`); }
  getByAltText(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[alt=${quoteAttr(text, options.exact)}]`); }
  getByTitle(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[title=${quoteAttr(text, options.exact)}]`); }
  getByTestId(id: Text) { return this.locator(`internal:testid=[data-testid=${quoteAttr(id, true)}]`); }
  frameLocator(selector: string): FrameScope { return new FrameScope(this, selector, null); }
  frames(): never { throw noFrames("page.frames"); }
  frame(): never { throw noFrames("page.frame"); }
  mainFrame(): never { throw noFrames("page.mainFrame"); }

  // The selector-first forms are older Playwright, and code still reaches for them.
  async click(selector: string, options?: ClickOptions) { return this.locator(selector).click(options); }
  async dblclick(selector: string, options?: ClickOptions) { return this.locator(selector).dblclick(options); }
  async fill(selector: string, value: string) { return this.locator(selector).fill(value); }
  async type(selector: string, text: string) { return this.locator(selector).pressSequentially(text); }
  async press(selector: string, key: string) { return this.locator(selector).press(key); }
  async check(selector: string) { return this.locator(selector).check(); }
  async uncheck(selector: string) { return this.locator(selector).uncheck(); }
  async hover(selector: string) { return this.locator(selector).hover(); }
  async focus(selector: string) { return this.locator(selector).focus(); }
  async selectOption(selector: string, values: string | string[]) { return this.locator(selector).selectOption(values); }
  async setInputFiles(selector: string, files: Files) { return this.locator(selector).setInputFiles(files); }
  async textContent(selector: string) { return this.locator(selector).textContent(); }
  async innerText(selector: string) { return this.locator(selector).innerText(); }
  async innerHTML(selector: string) { return this.locator(selector).innerHTML(); }
  async inputValue(selector: string) { return this.locator(selector).inputValue(); }
  async getAttribute(selector: string, name: string) { return this.locator(selector).getAttribute(name); }
  async isVisible(selector: string) { return this.locator(selector).isVisible(); }
  async isChecked(selector: string) { return this.locator(selector).isChecked(); }
  async waitForSelector(selector: string, options: { state?: "attached" | "detached" | "visible" | "hidden"; timeout?: number } = {}) {
    await this.locator(selector).waitFor(options);
    return null;
  }
  async $eval(selector: string, fn: (el: Element, arg: any) => unknown, arg?: unknown) { return this.locator(selector).first().evaluate(fn, arg); }
  async $$eval(selector: string, fn: (els: Element[], arg: any) => unknown, arg?: unknown) { return this.locator(selector).evaluateAll(fn, arg); }

  // A getter, as mouse is, so the calls inside go through the view of the page that code asked.
  get keyboard() { return {
    press: (combo: string) => this.pressKey(combo),
    type: (text: string) => this.typeKeys(text),
    insertText: (text: string) => this.insertChars(text),
  }; }

  private async pressKey(combo: string): Promise<void> {
    const parts = combo.split("+");
    const key = parts.length > 1 && parts.at(-1) === "" ? "+" : parts.pop()!;
    const mods = [...new Set(parts.filter(Boolean).map(part => modNames[part] ?? part.toLowerCase()))];
    const [chars, code] = keys[key] ?? [key.length === 1 ? key : "", codeFor(key)];
    // Playwright takes Meta+Z for the Z key alone, and adding Shift would turn that undo into a redo, so only a capital on its own gets one.
    if (!mods.length && key.length === 1 && key !== key.toLowerCase()) mods.push("shift");
    const all = mods.join() === "cmd" && key.toLowerCase() === "a";
    const menuKey = all || (mods.includes("cmd") && menuKeys.includes(key.toLowerCase()));
    const before = await this.inputTarget("keyup", null);
    if (menuKey) await this.hush(before.frame, "globalThis.__hushInput.keydown = null").catch(() => {});
    const lower = chars.toLowerCase();
    const event = { kind: menuKey ? "shortcut" : "key", chars: mods.includes("shift") ? chars.toUpperCase() : lower, unmod: lower, code, mods };
    const settled = await this.inputSettled(before, () => this.call("input", event).catch(error => { throw menuKey && /^bad_args: /.test(error.message) ? olderHush() : error; }));
    if (!menuKey) return;
    const claimed = await this.hush(before.frame, "return globalThis.__hushInput.keydown?.defaultPrevented ?? null").catch(() => null);
    if (claimed) return;
    if (all) return this.perform("selectAll:");
    // A wait that ended with no record of the key lost its page to a navigation or a dialog, so nothing says the key went unclaimed.
    if (claimed === null && settled) return;
    throw new MissingError(`The page didn't claim ${combo}, and Hush runs no copy, cut, paste or undo for an agent. Read the page before you press it again, ` +
      "read text with innerText() or inputValue(), and write it with insertText() or fill()");
  }

  private async typeKeys(text: string): Promise<void> { for (const char of text) await this.pressKey(char === "\n" ? "Enter" : char); }

  private async insertChars(text: string): Promise<void> {
    await this.inputSettled(await this.inputTarget("input", null), () => this.call("input", { kind: "insert", text }));
  }

  get mouse() { return {
    click: async (x: number, y: number, options: { clickCount?: number; button?: string } = {}) => this.clickAt({ x, y }, options.clickCount ?? 1, [], options.button),
    dblclick: async (x: number, y: number) => this.clickAt({ x, y }, 2),
    move: async (x: number, y: number, options: { steps?: number } = {}) => this.moveTo({ x, y }, options.steps),
    down: (options: { button?: string; clickCount?: number } = {}) => this.mouseDown(options),
    up: (options: { button?: string; clickCount?: number } = {}) => this.mouseUp(options),
    // The web view takes no synthetic wheel, so the page scrolls itself.
    wheel: async (dx: number, dy: number) => { await this.hush(null, "window.scrollBy(dx, dy); return true", { dx, dy }); },
  }; }

  private async mouseDown(options: { button?: string; clickCount?: number }): Promise<void> {
    const button = mouseButton(options.button, "page.mouse.down");
    const { x, y } = this.pointer;
    this.pressIn((await this.inputTarget("mouseup", { x, y }, "held")).frame);
    await this.call("input", { kind: "down", x, y, button, clicks: options.clickCount ?? 1 });
    await this.seen();
  }

  private async mouseUp(options: { button?: string; clickCount?: number }): Promise<void> {
    const { x, y, held } = this.pointer;
    const button = mouseButton(options.button ?? held.at(-1)?.button, "page.mouse.up");
    const { frame, seq } = held.find(press => press.button === button) ?? this.pointer;
    const refused = () => this.wire.feed.since(seq, this.id).some(event => event.type === "drag_refused");
    const before = await this.inputTargetIn(frame, "mouseup", { x, y });
    await this.inputSettled(before, () => this.call("input", { kind: "up", x, y, button, clicks: options.clickCount ?? 1 }), refused);
    if (refused()) {
      throw new MissingError("the page began a native drag there (a draggable element, a link, an image or selected text), which Hush's WebKit engine "
        + "can't carry since it would follow the user's own pointer, so the drop never came. Drag something the page moves with its own mouse handlers, "
        + "or do what the drop does another way");
    }
  }

  // A full page prints as one PDF page, since a shot of the view leaves everything past the viewport white.
  async screenshot(options: { path?: string; fullPage?: boolean; clip?: { x: number; y: number; width: number; height: number } } = {}): Promise<Buffer> {
    const shot = await this.shot(options, `${this.id}-last.png`);
    const bytes = Buffer.from(readShot(shot.path), "base64");
    if (options.path) copyShot(shot.path, options.path);
    return bytes;
  }

  async shot(options: { fullPage?: boolean; clip?: { x: number; y: number; width: number; height: number }; jpeg?: number; width?: number },
             file: string): Promise<{ path: string; width: number; height: number; bytes: number }> {
    const rect = options.clip ? [options.clip.x, options.clip.y, options.clip.width, options.clip.height] : undefined;
    return this.call("shot", { file: file.slice(file.lastIndexOf("/") + 1), rect, full: options.fullPage === true, jpeg: options.jpeg, width: options.width }, 30_000);
  }

  async setViewportSize(size: { width: number; height: number }) {
    const set = await this.call("size", { width: size.width, height: size.height }).catch(error => {
      if (!/^bad_verb: /.test(error.message)) throw error;
      throw new MissingError("page.setViewportSize() isn't available in this Hush, so it waits for the user to restart Hush into its update");
    });
    await poll(async () => {
      const [width, height] = await this.hush(null, "return [innerWidth, innerHeight]");
      return width === set.width && height === set.height;
    }, 5000, "page.setViewportSize");
  }

  async waitForTimeout(ms: number) {
    if (!this.wire.stopped) await sleep(ms);
    if (this.wire.stopped) await never();
  }

  async waitForURL(match: string | RegExp | ((url: URL) => boolean), options: LoadWait = {}) {
    const until = loadState("waitForURL", "waitUntil", options.waitUntil);
    const timeout = options.timeout ?? this.navigationTimeout, deadline = Date.now() + timeout;
    const there = async () => urlMatches(match, this.address) && (until !== "load" || !(await this.call("state")).loading);
    await settled(this.wire, (async () => {
      do {
        await poll(there, Math.max(0, deadline - Date.now()), "page.waitForURL", timeout);
        if (until !== "load") await this.landed("waitForURL", deadline, timeout);
        if (until === "domcontentloaded") await this.parsed("waitForURL", this.wire.feed.seq, ["finish", "fail"], deadline, timeout);
      } while (!urlMatches(match, this.address));
    })());
  }

  async waitForLoadState(state?: string, options: { timeout?: number } = {}) {
    const until = loadState("waitForLoadState", "state", state);
    const timeout = options.timeout ?? this.navigationTimeout;
    if (until === "load") return poll(async () => !(await this.call("state")).loading, timeout, "page.waitForLoadState");
    await settled<unknown>(this.wire, until === "commit" ? Promise.resolve() : this.parsed("waitForLoadState", this.wire.feed.seq, ["finish", "fail"], Date.now() + timeout, timeout));
  }

  // The ai snapshot with each iframe's own snapshot under its line, the way Playwright stitches frames.
  async ariaSnapshot(options: { mode?: "ai"; track?: string } = {}): Promise<string> {
    return (await this.snapshotFrame(null, null, options.track ?? "hush")).join("\n");
  }

  private async snapshotFrame(frame: string | null, iframe: string | null, track: string): Promise<string[]> {
    // An agent from before marks can have left its own refs on the elements, so a script run without a mark takes them off first.
    const snap = await this.hush(frame, `const node = document.body; if (!node) return { full: "", iframeRefs: [], iframeDepths: {} };
      const inj = __hush();
      if (!inj.hushMark) for (const el of inj.querySelectorAll(inj.parseSelector("*"), document)) delete el._ariaRef;
      const refPrefix = inj.hushMark ??= mark, snap = inj.incrementalAriaSnapshot(node, { mode: "ai", refPrefix, track }), given = ${givenRefs} ??= new Map();
      for (const [ref, el] of given) if (!el.deref()) given.delete(ref);
      for (const [ref, el] of inj._lastAriaSnapshotForQuery.elements) if (!given.has(ref)) given.set(ref, new WeakRef(el));
      return { ...snap, mark: refPrefix };`, { mark: nextMark(), track });
    const document = { frame, iframe }, lines: string[] = [];
    if (snap.mark) this.gave(snap.mark, document);
    for (const line of (snap.full as string).split("\n")) {
      const match = line.match(/^(\s*)- iframe (?:\[active\] )?\[ref=([^\]]*)\]/);
      if (!match || !(match[2]! in snap.iframeDepths)) { lines.push(line); continue; }
      const inside = `aria-ref=${match[2]}`;
      const child = await this.frameFor(frame, inside).catch(() => null);
      const inner = child ? await this.snapshotFrame(child, inside, track).catch(error => [`- <frame unreadable: ${error.message}>`]) : [];
      // A page can hold more frames than it remembers documents, so a document stays newer than the frames read inside it.
      this.gave(snap.mark, document);
      lines.push(inner.length ? line + ":" : line);
      for (const childLine of inner) lines.push(match[1] + "  " + childLine);
    }
    return lines;
  }

  private gave(mark: string, document: { frame?: string | null; iframe: string | null }) {
    this.documents.delete(mark);
    this.documents.set(mark, document);
    if (this.documents.size > mostDocuments) this.documents.delete(this.documents.keys().next().value!);
  }

  // The frame an action runs a selector in: the one that gave its first ref, or the page itself.
  frameOf(selector: string): string | null {
    const ref = refIn(selector);
    if (!ref) return null;
    const frame = this.documents.get(markOf(ref))?.frame;
    if (frame === undefined) throw new Error(notCurrent(ref));
    return frame;
  }

  // The same for a question, which gets undefined when an iframe around the ref left. A page load forgets every frame's name, so this looks each iframe up again.
  async placeOf(selector: string): Promise<string | null | undefined> {
    const ref = refIn(selector);
    if (!ref) return null;
    const gave = this.documents.get(markOf(ref));
    if (!gave) throw new Error(notCurrent(ref));
    if (gave.iframe === null) return null;
    const parent = await this.placeOf(gave.iframe);
    return parent === undefined ? undefined : this.frameAt(parent, gave.iframe, true).catch(ifLeft(undefined));
  }

  async stillShows(ref: string): Promise<boolean> {
    const frame = await this.placeOf(`aria-ref=${ref}`);
    return frame !== undefined && this.hush(frame, `return ${givenRefs}?.has(ref) === true`, { ref }).catch(ifLeft(false));
  }

  // What `prelude` takes to find a selector's elements, with the marks whose refs it may use.
  lookup(selector: string, asks = false) {
    const known = [...selector.matchAll(/aria-ref=(\w{4})/g)].map(match => match[1]!).filter(mark => asks ? this.documents.has(mark) : this.documents.get(mark)?.frame !== undefined);
    return { selector, known, asks, gone: false };
  }

  async frameFor(parent: string | null, selector: string): Promise<string> {
    const name = await this.frameAt(parent, selector);
    if (!name) throw new Error(`no frame behind ${selector}`);
    return name;
  }

  // A frame keeps its name while its iframe keeps its ref, so a child's refs stay stable from one snapshot to the next.
  async frameAt(parent: string | null, selector: string, asks = false): Promise<string | undefined> {
    const known = [...this.frameInfos.values()].find(frame => frame.parent === parent && frame.iframe === selector);
    const name = known?.name ?? uuid();
    const listed = await this.call("frames", {
      parent: parent ?? undefined, names: [name], args: this.lookup(selector, asks),
      body: `${prelude}
        const el = find(true);
        if (!el && left) return [];
        if (!el || !el.contentWindow) throw new Error("no iframe matches " + selector);
        return [window.webkit.createJSHandle(el.contentWindow)];`,
    });
    if (!listed.length || !listed[0].url) return undefined;
    this.frameInfos.set(name, { name, parent, iframe: selector });
    return name;
  }

  // Another document can be in a frame's iframe by now, so this puts the frame's name on the one that is there. It throws when an iframe left.
  async findAgain(name: string): Promise<void> {
    const info = this.frameInfos.get(name);
    if (!info) throw new Error(`frame ${name} is gone`);
    if (info.parent) await this.findAgain(info.parent);
    await this.frameFor(info.parent, info.iframe);
  }

  // Where a frame's points are in the view, frame by frame up to the top.
  async toView(frame: string | null, points: Point[], asks = false): Promise<Point[]> {
    if (!frame) return points;
    const info = this.frameInfos.get(frame);
    if (!info) throw new Error(`frame ${frame} is gone, so take a new snapshot`);
    const placed = await this.hush(info.parent, `${framePoints}
      ${prelude}
      const el = find(true);
      if (!el) throw new Error("no iframe matches " + selector);
      return { flat, points: points.map(point => outOf(el, point)) };`, { ...this.lookup(info.iframe, asks), points });
    if (placed.flat) this.tellFlat();
    return this.toView(info.parent, placed.points, asks);
  }

  private tellFlat() {
    if (this.toldFlat) return;
    this.toldFlat = true;
    this.wire.log({ event: "no_point_conversion", page: this.id, note: "WebKit's point conversion is missing, so a control in a frame is placed from the frame's own box" });
  }

  // A frame's own scroll leaves the page around it where it was, so each iframe above a control scrolls into view too.
  async revealFrame(frame: string | null) {
    for (let info = frame ? this.frameInfos.get(frame) : undefined; info; info = info.parent ? this.frameInfos.get(info.parent) : undefined) {
      await this.hush(info.parent, `${prelude} find(true)?.scrollIntoView({ block: "nearest", inline: "nearest", behavior: "instant" });`,
        this.lookup(info.iframe, true));
    }
  }

  async hush(frame: string | null, body: string, args: Record<string, unknown> = {}): Promise<any> {
    // Awaited so a refusal's stack still reaches the script's line.
    return await this.call("js", { body, args, frame: frame ?? undefined });
  }

  async perform(selector: "selectAll:" | "deleteBackward:") {
    const { sent } = await this.call("input", { kind: "selector", selector });
    if (!sent) throw olderHush();
  }

  // A click, a Tab or the page's own script can move the focus to another frame, so each press looks from the top for the frame it goes to.
  private async inputTarget(type: string, spot: Point | null, series = "at", frame: string | null = null, depth = 1): Promise<InputTarget> {
    const here = await this.hush(frame, `globalThis.__hushListen?.(); ${reached} ${framePoints} ${disabledUnder}
      const there = spot && el?.contentWindow ? into(el, spot) : null;
      return { last: globalThis.__hushInput[type], disabled, there, flat: flat && there !== null, inside: Boolean(el?.contentWindow && (there || !spot)) };`,
      { type, spot }).catch(() => null);
    if (here?.flat) this.tellFlat();
    // A press on an iframe's border or padding stays with the page around it.
    if (here?.inside) {
      const [inside] = await this.call("frames", { parent: frame ?? undefined, names: [`${this.inputFrames}-${series}${depth}`], args: { spot },
        body: `${reached} return el?.contentWindow ? [window.webkit.createJSHandle(el.contentWindow)] : [];` }).catch(() => []);
      if (inside?.main === false) return { ...await this.inputTarget(type, here.there, series, inside.name, depth + 1), spot };
    }
    return { type, spot, frame, last: here?.last ?? -1, disabled: here?.disabled ?? undefined };
  }

  private async inputTargetIn(frame: string | null, type: string, spot: Point | null): Promise<InputTarget> {
    const last = await this.hush(frame, "return globalThis.__hushInput[type]", { type }).catch(() => null);
    return { type, spot, frame, last: last ?? -1 };
  }

  // The page handles input after Hush returns, so this waits until it heard it, or until a navigation or a dialog came. It answers false when neither did.
  private async inputSettled(before: InputTarget, send: () => Promise<unknown>, ended: () => boolean = () => false): Promise<boolean> {
    const { type, spot, frame } = before;
    const sent = Date.now();
    await send();
    const seq = this.wire.feed.seq;
    const until = Date.now() + 2000;
    const interrupted = () => this.wire.feed.since(seq, this.id).some(event => (event.type === "nav" && event.phase !== "policy") || event.type === "dialog");
    while (Date.now() < until) {
      if (interrupted() || ended()) return true;
      const { last } = await this.inputTargetIn(frame, type, spot);
      if (last > before.last || last < 0) return true;
      // Tab can move the focus to another frame between its key down and its key up, and that frame can hear the key up in the millisecond it was sent.
      const { last: now } = await this.inputTarget(type, spot, "now");
      if (now >= sent && now > before.last) return true;
      await sleep(15);
    }
    this.wire.log({ event: "unheard", page: this.id, input: type });
    return false;
  }

  // WebKit merges a held move into the one before it until the page took that one, and a script's answer comes back sooner, so each waits a frame's time.
  private async seen() {
    await sleep(16);
    await this.hush(null, "return 0").catch(() => {});
  }

  // A held button turns each move into a drag, and the steps give a page that tracks the pointer more than one move to read.
  async moveTo(point: Point, steps = 1) {
    const { x, y } = this.pointer, held = this.holding.at(-1);
    const count = Math.max(1, Math.floor(steps));
    for (let step = 1; step <= count; step++) {
      const at = step === count ? point : { x: x + (point.x - x) * step / count, y: y + (point.y - y) * step / count };
      await this.call("input", held ? { kind: "drag", ...at, button: held } : { kind: "move", ...at });
      if (held) await this.seen();
    }
  }

  async clickAt(point: Point, count = 1, mods: string[] = [], button?: string) {
    const seq = this.wire.feed.seq;
    const press = { ...point, mods, button: mouseButton(button, "click") };
    const send = (kind: string, clicks: number) => () => this.call("input", { kind, ...press, clicks });
    let target: InputTarget | undefined;
    if (press.button === "right" || mods.includes("ctrl")) {
      // WebKit drops a mouse up that comes while it still asks for the page's menu, so the button lets go once the page saw contextmenu.
      for (let n = 1; n <= count; n++) {
        const before = await this.inputTarget("contextmenu", point);
        this.pressIn(before.frame);
        await this.inputSettled(before, send("down", n));
        await this.inputSettled(await this.inputTargetIn(before.frame, "mouseup", point), send("up", n));
      }
    } else {
      target = await this.inputTarget("mouseup", point);
      await this.inputSettled(target, send("click", count));
    }
    if (this.wire.feed.since(seq, this.id).some(event => event.type === "dialog")) return;
    await this.settleNavigation(seq);
    if (!target?.disabled) return;
    // A disabled control still gets the pointer events, so a page can act on those and navigate or ask something.
    if (this.wire.feed.since(seq, this.id).some(event => (event.type === "nav" && event.main !== false) || event.type === "dialog")) return;
    const { through, click, left, born } = target.disabled;
    const now = await this.hush(target.frame, "return { click: globalThis.__hushInput.click, left: globalThis.__hushInput.left, born: performance.timeOrigin }").catch(() => null);
    // Hush tells of no navigation in a frame, so its document says whether it is leaving, and a new one has another birth.
    if (now?.born === born && now.left === left && (through || now.click === click)) this.wire.missed(this.id, point, through);
  }

  // A click that starts a navigation waits for it to commit, like Playwright's click. A same-document move or a
  // download never commits, so a policy check with no provisional start soon after ends the wait.
  async settleNavigation(seq: number) {
    await sleep(60);
    const mine = (event: WkEvent) => event.page === this.id && event.type === "nav" && event.main !== false;
    if (!this.wire.feed.since(seq, this.id).some(event => mine(event) && ["policy", "start", "blocked"].includes(event.phase))) return;
    const started = await this.wire.feed.wait(event => mine(event) && ["start", "blocked", "fail", "commit"].includes(event.phase), 500, seq).catch(() => null);
    if (!started || started.phase !== "start") return;
    await this.wire.feed.wait(event => (mine(event) && ["commit", "fail", "blocked"].includes(event.phase)) || (event.page === this.id && event.type === "dialog"),
      this.navigationTimeout, started.seq).catch(() => {});
  }
}

class FrameScope {
  readonly proxy: FrameScope;

  constructor(readonly host: Page, readonly selector: string, readonly parent: FrameScope | null) {
    this.proxy = strict<FrameScope>(this, "frameLocator", {}, method => entered(host, method, next => this.on(next)));
    return this.proxy;
  }

  on(host: Page): FrameScope { return new FrameScope(host, this.selector, this.parent && this.parent.on(host)); }

  async name(): Promise<string> { return this.host.frameFor(this.parent ? await this.parent.name() : this.host.frameOf(this.selector), this.selector); }
  // The same for a question, which gets undefined when a ref names the iframe and it left.
  async place(): Promise<string | undefined> {
    const parent = this.parent ? await this.parent.place() : await this.host.placeOf(this.selector);
    return parent === undefined ? undefined : this.host.frameAt(parent, this.selector, true);
  }
  locator(selector: string) { return new Locator(this.host, selector, this); }
  getByRole(role: string, options: { name?: Text; exact?: boolean } = {}) { return this.locator(roleSelector(role, options)); }
  getByText(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:text=${quoteText(text, options.exact)}`); }
  getByLabel(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:label=${quoteText(text, options.exact)}`); }
  getByPlaceholder(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[placeholder=${quoteAttr(text, options.exact)}]`); }
  getByAltText(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[alt=${quoteAttr(text, options.exact)}]`); }
  getByTitle(text: Text, options: { exact?: boolean } = {}) { return this.locator(`internal:attr=[title=${quoteAttr(text, options.exact)}]`); }
  getByTestId(id: Text) { return this.locator(`internal:testid=[data-testid=${quoteAttr(id, true)}]`); }
  frameLocator(selector: string) { return new FrameScope(this.host, selector, this); }
  nth(index: number) { return new FrameScope(this.host, `${this.selector} >> nth=${index}`, this.parent); }
  first() { return this.nth(0); }
  last() { return this.nth(-1); }
}

const noFrames = (what: string) =>
  new MissingError(`${what}() isn't available in Hush's WebKit engine, so reach into a frame with page.frameLocator(selector)`);

function mouseButton(button: string | undefined, what: string): string {
  if (button === undefined || button === "left" || button === "right") return button ?? "left";
  throw new MissingError(`${what} with button "${button}" isn't available in Hush's WebKit engine, which sends the left and right buttons only`);
}

type LoadWait = { timeout?: number; waitUntil?: string };
type EventWait = { timeout?: number; predicate?: (value: any) => unknown } | ((value: any) => unknown);
type ClickOptions = { clickCount?: number; button?: string; modifiers?: string[]; position?: Point; timeout?: number; force?: boolean };
type Files = string | string[] | FilePayload | FilePayload[];

const snapshotAgain = "so take a new snapshot";
const notCurrent = (ref: string) => `the ref ${ref} isn't from a current snapshot of this page, ${snapshotAgain}`;

// Every check runs against the page as it is now and retries until the timeout, as Playwright's auto-wait does.
// No wait brings a ref's element back, so an action throws at once for a ref it can't use, while a question goes on without the element.
// WebKit still runs scripts in a frame that was clicked in after its iframe left, and only a missing defaultView shows that.
const prelude = `const inj = __hush(), parsed = inj.parseSelector(selector), elements = new Map();
  let left = gone;
  const take = ref => {
    const el = !known.includes(ref.slice(0, 4)) ? undefined : asks ? ${givenRefs}?.get(ref)?.deref() ?? null : inj._lastAriaSnapshotForQuery?.elements.get(ref);
    if (el === undefined) throw new Error(\`${notCurrent("${ref}")}\`);
    if (el?.isConnected && el.ownerDocument === document && document.defaultView) elements.set(ref, el);
    else if (asks) left = true;
    else throw new Error("the element with the ref " + ref + " left the page, ${snapshotAgain}");
  };
  const walk = ({ parts }) => { for (const { name, body } of parts) name === "aria-ref" ? take(body) : body?.parsed && walk(body.parsed); };
  if (!gone) walk(parsed);
  const under = query => {
    const last = inj._lastAriaSnapshotForQuery;
    inj._lastAriaSnapshotForQuery = { elements };
    try { return query(); } finally { inj._lastAriaSnapshotForQuery = last; }
  };
  const find = strict => gone ? undefined : under(() => inj.querySelector(parsed, document, strict));
  const all = () => gone ? [] : under(() => inj.querySelectorAll(parsed, document));`;

// Hush puts its code before its words, and an error from inside the page has none.
const codeOf = (error: Error) => /^([a-z][a-z0-9_]*): /.exec(error.message)?.[1];
// WebKit's error for a frame that left has no code either and doesn't say so. Hush says no_frame once it forgot the frame's name.
const frameMayHaveLeft = (error: Error) => !(error instanceof ToolError || error instanceof MissingError) && [undefined, "no_frame"].includes(codeOf(error));
const refIn = (selector: string) => /^aria-ref=(\S+)/.exec(selector)?.[1];
// A page can load forever, so it forgets the oldest documents past this many.
const mostDocuments = 1000;
const ifLeft = <T>(answer: T) => (error: Error): T => { if (frameMayHaveLeft(error)) return answer; throw error; };

export class Locator {
  readonly proxy: Locator;

  constructor(readonly host: Page, readonly selector: string, readonly scope: FrameScope | null) {
    this.proxy = strict<Locator>(this, "locator", {}, method => entered(host, method, next => new Locator(next, selector, scope && scope.on(next))));
    return this.proxy;
  }

  page() { return this.host.proxy; }
  private chain(more: string) { return new Locator(this.host, `${this.selector} >> ${more}`, this.scope); }
  locator(selector: string) { return this.chain(selector); }
  getByRole(role: string, options: { name?: Text; exact?: boolean } = {}) { return this.chain(roleSelector(role, options)); }
  getByText(text: Text, options: { exact?: boolean } = {}) { return this.chain(`internal:text=${quoteText(text, options.exact)}`); }
  getByLabel(text: Text, options: { exact?: boolean } = {}) { return this.chain(`internal:label=${quoteText(text, options.exact)}`); }
  getByPlaceholder(text: Text, options: { exact?: boolean } = {}) { return this.chain(`internal:attr=[placeholder=${quoteAttr(text, options.exact)}]`); }
  getByTestId(id: Text) { return this.chain(`internal:testid=[data-testid=${quoteAttr(id, true)}]`); }
  nth(index: number) { return this.chain(`nth=${index}`); }
  first() { return this.nth(0); }
  last() { return this.nth(-1); }
  filter(options: { hasText?: Text; hasNotText?: Text; visible?: boolean } = {}) {
    let next: Locator = this;
    if (options.hasText !== undefined) next = next.chain(`internal:has-text=${quoteText(options.hasText)}`);
    if (options.hasNotText !== undefined) next = next.chain(`internal:has-not-text=${quoteText(options.hasNotText)}`);
    if (options.visible !== undefined) next = next.chain(`visible=${options.visible}`);
    return next;
  }

  private async frame(): Promise<string | null> {
    return this.scope ? this.scope.name() : this.host.frameOf(this.selector);
  }

  // For what only asks about the page, so an element that left with its document is no error here.
  private async ask<T>(body: string, args: Record<string, unknown> = {}): Promise<{ frame: string | null; value: T }> {
    const { host, scope } = this, ref = scope ? undefined : refIn(this.selector);
    const look = async (frame: string | null | undefined) => ({
      frame: frame ?? null,
      value: await host.hush(frame ?? null, `${prelude}\n${body}`, { ...host.lookup(this.selector, true), ...args, gone: frame === undefined }) as T,
    });
    try {
      return await look(scope ? await scope.place() : await host.placeOf(this.selector));
    } catch (error: any) {
      if (!ref || !frameMayHaveLeft(error) || error.message.includes(snapshotAgain) || await host.stillShows(ref)) throw error;
      return look(undefined);
    }
  }

  private async run<T>(body: string, args: Record<string, unknown> = {}): Promise<T> {
    const frame = await this.frame();
    try {
      return await this.host.hush(frame, `${prelude}\n${body}`, { ...this.host.lookup(this.selector), ...args });
    } catch (error: any) {
      if (!frame || this.scope || !frameMayHaveLeft(error) || error.message.includes(snapshotAgain)) throw error;
      const left = await this.host.findAgain(frame).then(() => this.host.hush(frame, prelude, this.host.lookup(this.selector))).then(() => false, frameMayHaveLeft);
      throw left ? new Error(notCurrent(refIn(this.selector)!)) : error;
    }
  }

  // Retries a check that answers { wait: reason } until it answers anything else or the timeout passes.
  private async retry<T>(action: string, body: string, args: Record<string, unknown> = {}, timeout = this.host.defaultTimeout, asks = false): Promise<T> {
    const until = Date.now() + timeout;
    let last = "";
    for (;;) {
      let result: any;
      try {
        result = asks ? (await this.ask(body, args)).value : await this.run(body, args);
      } catch (error: any) {
        // Hush's refusal on a lent tab won't lift while the action waits, so it ends the action at once.
        if (error instanceof ToolError || error instanceof MissingError) throw error;
        const code = codeOf(error);
        // A busy page frees up, and a frameLocator looks its frame up again on each try. No other refusal lifts by waiting.
        const lifts = !code || code === "timeout" || (code === "no_frame" && this.scope !== null);
        // A strict mode violation or a bad selector won't fix itself, so it ends the action at once.
        if (!lifts || error.message.includes(snapshotAgain) || /strict mode violation|Unexpected token|Unknown engine|cannot be filled|is not an <input>/.test(error.message)) {
          throw new Error(`locator.${action}: ${error.message}`);
        }
        result = { wait: error.message };
      }
      if (!result || result.wait === undefined) return result;
      last = result.wait;
      if (Date.now() > until) throw new TimeoutError(`locator.${action}: Timeout ${timeout}ms exceeded.\nCall log:\n  - waiting for ${this.selector}\n  - ${last}`);
      await sleep(100);
    }
  }

  private readonly ready = (states: string[]) => `const el = find(true); if (!el) return { wait: "no element matches" };
    for (const state of ${JSON.stringify(states)}) { const s = inj.elementState(el, state); if (!s.matches) return { wait: "element is " + s.received }; }`;

  async click(options: ClickOptions = {}) {
    mouseButton(options.button, "locator.click");
    const checks = options.force ? ["visible"] : ["visible", "enabled"];
    const target = await this.retry<{ point: Point }>("click", `${this.ready(checks)}
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
      const box = el.getClientRects()[0] ?? el.getBoundingClientRect();
      const point = position ? { x: box.left + position.x, y: box.top + position.y } : { x: box.left + box.width / 2, y: box.top + box.height / 2 };
      if (!force) { const hit = inj.expectHitTarget(point, el); if (hit !== "done") return { wait: hit.hitTargetDescription + " intercepts pointer events" }; }
      return { point };`, { position: options.position ?? null, force: options.force ?? false }, options.timeout);
    // A frame that hasn't loaded yet fails its lookup, so it's named only once the wait above has found the control in it.
    const [point] = await this.host.toView(await this.frame(), [target.point]);
    const mods = (options.modifiers ?? []).map(name => modNames[name] ?? name.toLowerCase());
    await this.host.clickAt(point!, options.clickCount ?? 1, mods, options.button);
  }

  async dblclick(options: ClickOptions = {}) { return this.click({ ...options, clickCount: 2 }); }
  async tap(options: ClickOptions = {}) { return this.click(options); }

  async fill(value: string, options: { timeout?: number } = {}) {
    const result = await this.retry<string>("fill", `${this.ready(["visible", "enabled", "editable"])}
      const r = inj.fill(el, value); return r === "error:notconnected" ? { wait: "element is not attached" } : r;`, { value }, options.timeout);
    if (result !== "needsinput") return;
    // Playwright types through the platform after selecting the old text, and Hush's insertText is that path.
    if (value) await this.host.keyboard.insertText(value);
    else await this.host.perform("deleteBackward:");
  }

  async clear() { return this.fill(""); }

  async focus() {
    await this.retry("focus", `const el = find(true); if (!el) return { wait: "no element matches" }; inj.focusNode(el); return true;`);
  }

  async blur() {
    await this.retry("blur", `const el = find(true); if (!el) return { wait: "no element matches" }; el.blur(); return true;`);
  }

  async press(key: string) {
    await this.focus();
    await this.host.keyboard.press(key);
  }

  async pressSequentially(text: string) {
    await this.focus();
    await this.host.keyboard.type(text);
  }

  async type(text: string) { return this.pressSequentially(text); }

  async check() { if (!(await this.isChecked())) await this.click(); }
  async uncheck() { if (await this.isChecked()) await this.click(); }
  async setChecked(checked: boolean) { return checked ? this.check() : this.uncheck(); }

  async selectOption(values: string | string[] | { value?: string; label?: string; index?: number } | { value?: string; label?: string; index?: number }[]) {
    const list = Array.isArray(values) ? values : [values];
    const options = list.map(value => typeof value === "string" ? { valueOrLabel: value } : value);
    return this.retry("selectOption", `${this.ready(["visible", "enabled"])}
      const r = inj.selectOptions(el, options); return typeof r === "string" && r.startsWith("error:") ? { wait: r } : r;`, { options });
  }

  // The bytes travel to the injected script, which sets them the way Playwright does when it reads the files itself.
  async setInputFiles(files: Files) {
    const list = (Array.isArray(files) ? files : [files]) as (string | FilePayload)[];
    const read = readUploads(list.filter((file): file is string => typeof file === "string"), this.host.wire.tasksRoot).values();
    const payloads = list.map(file => typeof file === "string"
      ? { ...read.next().value!, mimeType: mimeFor(file), lastModifiedMs: Date.now() }
      : { name: file.name, mimeType: file.mimeType, buffer: file.buffer.toString("base64"), lastModifiedMs: Date.now() });
    await this.retry("setInputFiles", `const el = find(true); if (!el) return { wait: "no element matches" };
      const r = inj.setInputFiles(el, payloads); return r ? { wait: r } : true;`, { payloads });
  }

  async hover(options: { timeout?: number } = {}) {
    const target = await this.retry<{ point: Point }>("hover", `${this.ready(["visible"])}
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
      const box = el.getBoundingClientRect(); return { point: { x: box.left + box.width / 2, y: box.top + box.height / 2 } };`, {}, options.timeout);
    const [point] = await this.host.toView(await this.frame(), [target.point]);
    await this.host.moveTo(point!);
  }

  // Playwright moves to the target twice, since a page often reads the drop place from the move after the first.
  async dragTo(target: Locator, options: { timeout?: number } = {}) {
    await this.hover(options);
    await this.host.mouse.down();
    try {
      await target.hover(options);
      await target.hover(options);
    } finally {
      await this.host.mouse.up();
    }
  }

  async scrollIntoViewIfNeeded(options: { timeout?: number } = {}) {
    await this.retry("scrollIntoViewIfNeeded", `const el = find(true); if (!el) return { wait: "no element matches" };
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" }); return true;`, {}, options.timeout);
  }

  async waitFor(options: { state?: "attached" | "detached" | "visible" | "hidden"; timeout?: number } = {}) {
    const state = options.state ?? "visible";
    await this.retry("waitFor", `const el = find(true);
      const ok = state === "attached" ? !!el : state === "detached" ? !el : state === "visible" ? !!el && inj.elementState(el, "visible").matches
        : !el || !inj.elementState(el, "visible").matches;
      return ok ? true : { wait: "element is not " + state };`, { state }, options.timeout, state === "hidden" || state === "detached");
  }

  async textContent(): Promise<string | null> { return this.retry("textContent", `const el = find(true); return el ? el.textContent : { wait: "no element matches" };`); }
  async innerText(): Promise<string> { return this.retry("innerText", `const el = find(true); return el ? el.innerText : { wait: "no element matches" };`); }
  async innerHTML(): Promise<string> { return this.retry("innerHTML", `const el = find(true); return el ? el.innerHTML : { wait: "no element matches" };`); }
  async inputValue(): Promise<string> {
    return this.retry("inputValue", `const el = find(true); if (!el) return { wait: "no element matches" };
      const t = inj.retarget(el, "follow-label"); return t && "value" in t ? t.value : { wait: "not an input" };`);
  }
  async getAttribute(name: string): Promise<string | null> {
    return this.retry("getAttribute", `const el = find(true); return el ? el.getAttribute(name) : { wait: "no element matches" };`, { name });
  }
  async isVisible(): Promise<boolean> { return (await this.ask<boolean>(`const el = find(true); return !!el && inj.elementState(el, "visible").matches;`)).value; }
  async isHidden(): Promise<boolean> { return !(await this.isVisible()); }
  async isEnabled(): Promise<boolean> {
    return this.retry("isEnabled", `const el = find(true); return el ? inj.elementState(el, "enabled").matches : { wait: "no element matches" };`);
  }
  async isDisabled(): Promise<boolean> { return !(await this.isEnabled()); }
  async isEditable(): Promise<boolean> {
    return this.retry("isEditable", `const el = find(true); return el ? inj.elementState(el, "editable").matches : { wait: "no element matches" };`);
  }
  async isChecked(): Promise<boolean> {
    return this.retry("isChecked", `const el = find(true); return el ? inj.elementState(el, "checked").matches : { wait: "no element matches" };`);
  }
  async count(): Promise<number> { return (await this.ask<number>(`return all().length;`)).value; }
  async all(): Promise<Locator[]> {
    const count = await this.count(), { host: { proxy }, scope } = this;
    return Array.from({ length: count }, (_, i) => new Locator(proxy, `${this.selector} >> nth=${i}`, scope && scope.on(proxy)));
  }
  async allInnerTexts(): Promise<string[]> { return (await this.ask<string[]>(`return all().map(el => el.innerText);`)).value; }
  async allTextContents(): Promise<string[]> { return (await this.ask<string[]>(`return all().map(el => el.textContent ?? "");`)).value; }
  async ariaSnapshot(): Promise<string> {
    // Playwright forgets the page's refs at any snapshot, also one that gives none, so they go back in place after it.
    return this.retry("ariaSnapshot", `const el = find(true); if (!el) return { wait: "no element matches" };
      const last = inj._lastAriaSnapshotForQuery; try { return inj.ariaSnapshot(el, { mode: "default" }); } finally { inj._lastAriaSnapshotForQuery = last; }`);
  }

  // A handle reads undefined in another world and a node snapshot is a detached copy, so an event with a name only this call
  // knows carries the live element into the page world, where the function sees the page's own globals.
  async evaluate<T>(fn: (el: Element, arg: any) => T, arg?: unknown): Promise<T> {
    const name = `node-${uuid()}`;
    await this.retry("evaluate", `return find(true) ? true : { wait: "no element matches" };`);
    const frame = await this.frame();
    const ran: Promise<T> = this.host.call("js", { frame: frame ?? undefined, world: "page", args: { name, arg: arg ?? null },
      body: `const el = await new Promise((resolve, reject) => {
          const take = event => { clearTimeout(late); event.stopImmediatePropagation(); event.preventDefault(); resolve(event.composedPath()[0]); };
          const late = setTimeout(() => { removeEventListener(name, take, true); reject(new Error("the page didn't take the element")); }, 6000);
          addEventListener(name, take, { capture: true, once: true });
        });
        return await (${fn.toString()})(el, arg);` }, 600_000);
    const given = this.retry("evaluate", `const el = find(true); if (!el) return { wait: "no element matches" };
      return el.dispatchEvent(new CustomEvent(name, { composed: true, cancelable: true })) ? { wait: "the page didn't take the element" } : {};`, { name }, 5000);
    ran.catch(() => {});
    given.catch(() => {});
    await Promise.race([given, ran]);
    return ran;
  }

  // Hush's world shares the page's DOM but not its globals, so the function gets every element and none of the page's own variables.
  async evaluateAll<T>(fn: (els: Element[], arg: any) => T, arg?: unknown): Promise<T> {
    // With the ref's document gone the function would run in the page's own document or in one nobody sees, so it doesn't run at all.
    return (await this.ask<T>(`if (gone || !document.defaultView) throw new Error("the element of this ref left the page, ${snapshotAgain}");
      const els = all(); return await (${fn.toString()})(els, arg);`, { arg: arg ?? null })).value;
  }

  // Hush arms the stage in the document that holds the control, so the mark answers the control's frame, and a clear answers only for a control that held one.
  async mark(value: string | null): Promise<{ frame: string | null } | null> {
    const { frame, value: done } = await this.ask<boolean>(`const el = find(true); if (!el) return false;
      if (value !== null) { el.setAttribute("data-hush-stage", value); return true; }
      const held = el.hasAttribute("data-hush-stage"); el.removeAttribute("data-hush-stage"); return held;`, { value });
    return done ? { frame } : null;
  }

  async boundingBox(): Promise<{ x: number; y: number; width: number; height: number } | null> {
    const { frame, value: box } = await this.ask<any>(`const el = find(true); if (!el) return null; const r = el.getBoundingClientRect(); return { x: r.left, y: r.top, width: r.width, height: r.height };`);
    if (!box || !frame) return box;
    const right = box.x + box.width, bottom = box.y + box.height;
    const corners = await this.host.toView(frame, [{ x: box.x, y: box.y }, { x: right, y: box.y }, { x: right, y: bottom }, { x: box.x, y: bottom }], true).catch(ifLeft(null));
    if (!corners) return null;
    const xs = corners.map(corner => corner.x), ys = corners.map(corner => corner.y);
    const x = Math.min(...xs), y = Math.min(...ys);
    return { x, y, width: Math.max(...xs) - x, height: Math.max(...ys) - y };
  }

  async clip(): Promise<{ x: number; y: number; width: number; height: number }> {
    await this.scrollIntoViewIfNeeded({ timeout: 5000 });
    const box = await this.boundingBox();
    if (!box) throw new Error("locator.screenshot: the element is gone");
    return box;
  }

  async screenshot(options: { path?: string } = {}): Promise<Buffer> {
    return this.host.screenshot({ path: options.path, clip: await this.clip() });
  }
}

function mimeFor(path: string): string {
  const ext = path.split(".").pop()?.toLowerCase() ?? "";
  return ({ png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg", gif: "image/gif", pdf: "application/pdf", txt: "text/plain",
    csv: "text/csv", json: "application/json", html: "text/html", zip: "application/zip" } as Record<string, string>)[ext] ?? "application/octet-stream";
}
