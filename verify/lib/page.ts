import type { Page } from "playwright-core";

// One page as debug.pages lists it.
export type PageEntry = {
  id: number;
  tab: string | null;
  url: string | null;
  title: string | null;
  visibility: string;
  loading: boolean;
  commits: number;
  zoom: number;
  frame: { x: number; y: number; w: number; h: number } | null;
};

// What a ControlPage needs from the instance, so this file needs no import of hush.ts.
export type PageHost = {
  call(verb: string, args?: Record<string, unknown>, timeoutMs?: number): Promise<any>;
  click(x: number, y: number, button?: "left" | "right" | "middle" | "back", count?: number, modifiers?: string[]): Promise<any>;
  listPages(): Promise<PageEntry[]>;
  handle(entry: PageEntry): Page;
};

type Wait = { timeout?: number; polling?: number };

// Playwright's modifier names, as debug.click names them.
const modifierNames: Record<string, string> = { Shift: "shift", Meta: "cmd", ControlOrMeta: "cmd", Alt: "opt", Control: "ctrl" };

// Properties a test runner or an await reads on any object, which must stay undefined so the proxy below doesn't break them.
const introspection = new Set(["then", "toJSON", "asymmetricMatch", "$$typeof", "nodeType", "constructor", "inspect", "valueOf", "toString"]);

// The objects Playwright hangs off a page, each with methods of its own.
const groups = new Set(["mouse", "keyboard", "touchscreen", "request", "coverage", "clock", "accessibility"]);

// A page driven through Hush's control socket, since WebKit has no CDP. It answers the Page methods the scenarios use,
// and any other one throws `not on WebKit: <method>`, so a failure names the gap.
export class ControlPage {
  private gone = false;

  private constructor(private readonly host: PageHost, readonly id: number, private entry: PageEntry) {}

  static make(host: PageHost, entry: PageEntry): Page {
    const page = new ControlPage(host, entry.id, entry);
    return new Proxy(page, {
      get(target, name, receiver) {
        if (typeof name === "symbol" || name in target) return Reflect.get(target, name, receiver);
        if (introspection.has(name)) return undefined;
        if (groups.has(name)) {
          return new Proxy({}, { get: (_, method) => typeof method === "symbol" ? undefined : () => { throw new Error(`not on WebKit: ${name}.${method}`); } });
        }
        return () => { throw new Error(`not on WebKit: ${name}`); };
      },
    }) as unknown as Page;
  }

  note(entry: PageEntry | undefined) {
    if (entry) this.entry = entry;
    else this.gone = true;
  }

  url(): string {
    return this.entry.url ?? "about:blank";
  }

  isClosed(): boolean {
    return this.gone;
  }

  private async fresh(): Promise<PageEntry> {
    const entry = (await this.host.listPages()).find(p => p.id === this.id);
    if (!entry) throw new Error(`page ${this.id} at ${this.url()} is closed`);
    return entry;
  }

  async title(): Promise<string> {
    return (await this.fresh()).title ?? "";
  }

  // A string runs as an expression and a function runs with arg, the way Playwright's evaluate takes them.
  async evaluate(fn: string | ((arg: any) => any), arg?: unknown): Promise<any> {
    const call = typeof fn === "string" ? `(${fn})` : `(${fn.toString()})(${arg === undefined ? "undefined" : JSON.stringify(arg)})`;
    return (await this.host.call("debug.eval", { page: this.id, js: `return await ${call};` })).value;
  }

  async waitForFunction(fn: string | ((arg: any) => any), arg?: unknown, opts: Wait = {}): Promise<any> {
    const end = performance.now() + (opts.timeout ?? 30000);
    let last: unknown;
    while (performance.now() < end) {
      try {
        const value = await this.evaluate(fn, arg);
        if (value) return value;
      } catch (error) {
        last = error;
      }
      await Bun.sleep(typeof opts.polling === "number" ? opts.polling : 50);
    }
    throw new Error(`waitForFunction timed out on ${this.url()}${last ? `, last error ${last}` : ""}`);
  }

  // The load counts as done once the page committed past where it was and stopped loading, and a change of the # alone never commits.
  private async settle(commits: number, target: string | null, timeoutMs: number, from?: string | null): Promise<void> {
    const end = performance.now() + timeoutMs;
    let entry = this.entry;
    while (performance.now() < end) {
      entry = await this.fresh();
      this.entry = entry;
      // A new task page's blank load can still commit after the next load was asked for, so a commit that leaves the page where it was is not this load's.
      const moved = from === undefined || entry.url !== from || from === target;
      if (!entry.loading && ((entry.commits > commits && moved) || (target !== null && entry.url === target))) return;
      await Bun.sleep(50);
    }
    throw new Error(`page ${this.id} never finished its load, last at ${entry.url}, loading ${entry.loading}`);
  }

  async goto(url: string, opts: Wait = {}): Promise<null> {
    const from = (await this.fresh()).url;
    const { commits } = await this.host.call("debug.load", { page: this.id, url });
    await this.settle(commits, url, opts.timeout ?? 30000, from);
    return null;
  }

  // The page closes the way a script's window.close() closes it, and like Playwright's close this waits until it is gone.
  async close(): Promise<void> {
    await this.host.call("debug.close", { page: this.id });
    await this.waitForEvent("close", { timeout: 5000 });
  }

  async reload(opts: Wait = {}): Promise<null> {
    const { commits } = await this.fresh();
    await this.evaluate(() => { setTimeout(() => location.reload(), 0); });
    await this.settle(commits, null, opts.timeout ?? 30000);
    return null;
  }

  async goBack(opts: Wait = {}): Promise<null> {
    const before = await this.fresh();
    await this.evaluate(() => { setTimeout(() => history.back(), 0); });
    const end = performance.now() + (opts.timeout ?? 30000);
    while (performance.now() < end) {
      const entry = await this.fresh();
      this.entry = entry;
      if (!entry.loading && entry.url !== before.url) return null;
      await Bun.sleep(50);
    }
    throw new Error(`page ${this.id} never went back from ${before.url}`);
  }

  async waitForLoadState(state: "load" | "domcontentloaded" | "networkidle" = "load", opts: Wait = {}): Promise<void> {
    const ready = state === "domcontentloaded" ? ["interactive", "complete"] : ["complete"];
    await this.waitForFunction(states => states.includes(document.readyState), ready, opts);
    const end = performance.now() + (opts.timeout ?? 30000);
    while ((await this.fresh()).loading) {
      if (performance.now() > end) throw new Error(`page ${this.id} at ${this.url()} kept loading`);
      await Bun.sleep(50);
    }
  }

  async focus(selector: string): Promise<void> {
    await this.waitForFunction(sel => { const el = document.querySelector(sel); if (!el) return false; (el as HTMLElement).focus(); return true; }, selector);
  }

  // Sets the value through the element's own setter, so a framework's value tracking sees the change, then fires what typing fires.
  async fill(selector: string, value: string): Promise<void> {
    await this.waitForFunction(([sel, text]) => {
      const el = document.querySelector(sel) as HTMLInputElement | HTMLTextAreaElement | null;
      if (!el) return false;
      el.focus();
      if (el.isContentEditable) el.textContent = text;
      else Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), "value")!.set!.call(el, text);
      el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: text }));
      el.dispatchEvent(new Event("change", { bubbles: true }));
      return true;
    }, [selector, value]);
  }

  // A real click at the element's center through debug.click, so Hush sees input the way the user's mouse gives it.
  async click(selector: string, opts: { button?: "left" | "right" | "middle"; clickCount?: number; modifiers?: string[]; timeout?: number } = {}): Promise<void> {
    const at = await this.waitForFunction(sel => {
      const el = document.querySelector(sel);
      if (!el) return null;
      el.scrollIntoView({ block: "center", inline: "center" });
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0 ? { x: r.x + r.width / 2, y: r.y + r.height / 2 } : null;
    }, selector, { timeout: opts.timeout });
    const entry = await this.fresh();
    // A task's page shows in no pane, so its click goes in the way the agent's own input does.
    if (!entry.frame) {
      if (opts.button || opts.clickCount || opts.modifiers?.length) throw new Error(`not on WebKit: a click with options on page ${this.id}, which no pane in the main window shows`);
      await this.host.call("debug.pointer", { page: this.id, x: at.x, y: at.y, click: true });
      return;
    }
    const modifiers = (opts.modifiers ?? []).map(name => modifierNames[name] ?? name);
    await this.host.click(entry.frame.x + at.x * entry.zoom, entry.frame.y + at.y * entry.zoom, opts.button ?? "left", opts.clickCount ?? 1, modifiers);
  }

  // Only the move, which debug.pointer hands the page as a mouse move in its own CSS pixels.
  get mouse(): unknown {
    const { host, id } = this;
    const mouse = { move: async (x: number, y: number) => { await host.call("debug.pointer", { page: id, x, y }); } };
    return new Proxy(mouse, {
      get: (target, name) => typeof name === "symbol" || name in target ? Reflect.get(target, name)
        : introspection.has(name) ? undefined : () => { throw new Error(`not on WebKit: mouse.${name}`); },
    });
  }

  // Hush answers a page's dialogs itself, so a listener that only holds a dialog has nothing to do.
  on(event: string, _listener: unknown): this {
    if (event !== "dialog") throw new Error(`not on WebKit: on("${event}")`);
    return this;
  }

  off(event: string, _listener: unknown): this {
    if (event !== "dialog") throw new Error(`not on WebKit: off("${event}")`);
    return this;
  }

  // A popup is the first page that wasn't listed when the wait began, and a close is this page leaving the list.
  async waitForEvent(event: string, opts: Wait = {}): Promise<any> {
    const end = performance.now() + (opts.timeout ?? 30000);
    if (event === "close") {
      while (performance.now() < end) {
        if (!(await this.host.listPages()).some(p => p.id === this.id)) return this;
        await Bun.sleep(50);
      }
      throw new Error(`page ${this.id} never closed`);
    }
    if (event === "popup") return newPage(this.host, end, `page ${this.id} opened no popup`);
    throw new Error(`not on WebKit: waitForEvent("${event}")`);
  }

  // Every page lands in one context, so its only event is a new page anywhere.
  context(): unknown {
    const host = this.host;
    const context = {
      waitForEvent(event: string, opts: Wait = {}) {
        if (event !== "page") throw new Error(`not on WebKit: context().waitForEvent("${event}")`);
        return newPage(host, performance.now() + (opts.timeout ?? 30000), "no new page");
      },
    };
    return new Proxy(context, {
      get: (target, name) => typeof name === "symbol" || name in target ? Reflect.get(target, name)
        : introspection.has(name) ? undefined : () => { throw new Error(`not on WebKit: context().${name}`); },
    });
  }
}

// A caller starts the wait and its action in one Promise.all, and the wait's list goes out on the socket first, so the action's page is new to it.
async function newPage(host: PageHost, end: number, failure: string): Promise<Page> {
  const known = new Set((await host.listPages()).map(p => p.id));
  while (performance.now() < end) {
    const fresh = (await host.listPages()).find(p => !known.has(p.id));
    if (fresh) return host.handle(fresh);
    await Bun.sleep(50);
  }
  throw new Error(failure);
}
