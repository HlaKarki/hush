import type { Page } from "playwright-core";
import { expect } from "bun:test";
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { homedir } from "node:os";
import { ControlClient } from "../../agent/src/control";
import { ownCrash, reportName } from "./crashes";
import { ControlPage, type PageEntry } from "./page";
import { keepUnindexed, pruneRuns } from "./runs";
import { start, type Instance } from "./spawner";
import { served } from "./speaker";

export const repo = join(import.meta.dir, "../..");
// HUSH_BUNDLE points a run at another build, like the Release app before it goes into /Applications.
export const bundle = resolve(process.env.HUSH_BUNDLE ?? join(repo, "build/Build/Products/Debug/Hush.app"));
export const app = join(bundle, "Contents/MacOS/Hush");
export function buildCommit(): string {
  const read = Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", "Print :HushCommit", join(bundle, "Contents/Info.plist")]);
  return read.exitCode === 0 ? read.stdout.toString().trim() : "unknown";
}
// A launch registers the bundle with Launch Services, and a Release build shares the user's bundle id, so the user's links
// could open it instead of the user's own Hush until quit unregisters it.
const unregisterOnQuit = process.env.HUSH_BUNDLE !== undefined && bundle.startsWith(repo + "/");
export const lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";
const probeSource = join(repo, "verify/tools/macprobe.swift");
const probeBinary = join(repo, "verify/.build/macprobe");
const crashDir = join(homedir(), "Library/Logs/DiagnosticReports");

export function macprobe(...args: string[]): any {
  if (!existsSync(probeBinary) || statSync(probeBinary).mtimeMs < statSync(probeSource).mtimeMs) {
    mkdirSync(join(repo, "verify/.build"), { recursive: true });
    const built = Bun.spawnSync(["swiftc", "-O", probeSource, "-o", probeBinary]);
    if (built.exitCode !== 0) throw new Error(`macprobe build failed: ${built.stderr}`);
  }
  const out = Bun.spawnSync([probeBinary, ...args]);
  if (out.exitCode !== 0) throw new Error(`macprobe ${args[0]} failed: ${out.stderr}`);
  return JSON.parse(out.stdout.toString());
}

export const teamOf = (app: string) =>
  /^TeamIdentifier=(?!not set$)(.+)$/m.exec(Bun.spawnSync(["codesign", "-dv", app]).stderr.toString())?.[1] ?? null;

// One folder per `bun test` process, so screenshots and logs from a run sit together.
const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\..*/, "").replace("T", "-");
// Hush reports absolute paths, so a relative HUSH_RUN_DIR is resolved here to compare equal.
export const runDir = process.env.HUSH_RUN_DIR ? resolve(process.env.HUSH_RUN_DIR) : join(repo, "verify/runs", stamp);
keepUnindexed(join(repo, "verify/runs"));
mkdirSync(runDir, { recursive: true });
pruneRuns(join(repo, "verify/runs"), runDir, 10);

function crashReports(since: number, pid: number): string[] {
  if (!existsSync(crashDir)) return [];
  return readdirSync(crashDir)
    .filter(n => reportName.test(n) && statSync(join(crashDir, n)).mtimeMs >= since)
    .map(n => join(crashDir, n))
    .filter(path => ownCrash(readFileSync(path, "utf8"), pid));
}

export type QuitStep = "apple event" | "exit wait" | "group kill" | "reap";
export type QuitResult = {
  exit: number | null; quitMs: number; crashes: string[]; failLines: string[]; frontmostWasHush: boolean; outlived: string[];
  failed: { step: QuitStep; reason: string } | null;
};
type Proc = { pid: number; ppid: number; pgid: number; start: number; path: string };

// Separate checks stop at the first field that fails and hid the FAIL lines behind a bad exit, so one toEqual shows every field at once.
export function expectQuit(quit: QuitResult, want: { exit?: number; failLines?: unknown[] } = {}) {
  // A log line's time stamp differs every run, so each line compares from its FAIL on.
  const failLines = quit.failLines.map(line => line.slice(Math.max(0, line.indexOf("FAIL "))));
  expect({ exit: quit.exit, crashes: quit.crashes, failLines, frontmostWasHush: quit.frontmostWasHush, failed: quit.failed })
    .toEqual({ exit: want.exit ?? 0, crashes: [], failLines: want.failLines ?? [], frontmostWasHush: false, failed: null });
}

// A test that fails before its quit leaves its instance running, so a relaunch on its profile stops it.
const live = new Set<Hush>();

// The instance leads its own group, so the group kill takes along any helper in it, where a kill of the pid alone would leave it running.
function stop(proc: Instance) {
  try {
    process.kill(-proc.pid, "SIGKILL");
  } catch {}
  proc.kill(9);
}

export class Hush {
  readonly startedAt = Date.now();
  private shots = 0;

  private constructor(
    readonly name: string,
    readonly dir: string,
    readonly proc: Instance,
    readonly bootMs: number,
    readonly control: ControlClient,
    private readonly spawnedAt: number,
  ) {}

  // cdp: false lets the tabs a relaunch restores sleep, the way they do for the user.
  // dir reuses an earlier instance's folder, so a scenario can restart Hush on the same profile and tasks.
  // bundle runs a copy of the build, so a scenario can let Hush replace the app it runs from.
  static async launch(name: string, opts: { cdp?: boolean; args?: string[]; dir?: string; bundle?: string; env?: Record<string, string> } = {}): Promise<Hush> {
    const app = join(opts.bundle ?? bundle, "Contents/MacOS/Hush");
    if (!existsSync(app)) throw new Error(`no Hush build at ${app}, run scripts/check or xcodebuild first`);
    for (const old of live) if (old.dir === opts.dir && old.alive()) stop(old.proc);
    const dir = opts.dir ?? join(runDir, `${name}-${Math.random().toString(36).slice(2, 6)}`);
    // Hush binds control.sock.new first, and macOS binds a path of 103 bytes at most, so a longer folder fails here by name before the wait times out.
    if (Buffer.byteLength(join(dir, "control.sock.new")) > 103) throw new Error(`${dir} is too long a folder for a socket, so set HUSH_RUN_DIR to a short one like /tmp/hush-run`);
    mkdirSync(dir, { recursive: true });
    // A killed Hush leaves its socket behind, so the wait below would find the old file with nobody listening.
    rmSync(join(dir, "control.sock"), { force: true });
    const t0 = performance.now();
    const spawnedAt = Date.now();
    const awake = opts.cdp === false ? [] : ["--hush-restored-awake"];
    const proc = await start([app, "--hush-test", dir, ...awake, ...(opts.args ?? [])], { ...process.env, ...opts.env });
    const sock = join(dir, "control.sock");
    const giveUp = (what: string) => {
      stop(proc);
      return new Error(`Hush gave no ${what} in 20 s, log at ${dir}/hush.log`);
    };
    while (!existsSync(sock)) {
      if (proc.exitCode !== null) throw new Error(`Hush exited ${proc.exitCode} during boot, log at ${dir}/hush.log`);
      if (proc.signalCode !== null) throw new Error(`Hush ended during boot with ${proc.signalCode}, log at ${dir}/hush.log`);
      if (performance.now() - t0 > 20000) throw giveUp("control socket");
      await Bun.sleep(25);
    }
    // The harness uses hush-agent's own client, so every scenario also checks how hush-agent connects.
    const control = await ControlClient.connect(sock).catch(error => {
      stop(proc);
      throw error;
    });
    const bootMs = Math.round(performance.now() - t0);
    // Captures follow the Mac's appearance, so this pins one for a run that needs to see the other.
    if (process.env.HUSH_APPEARANCE) {
      await control.call("debug.appearance", { name: process.env.HUSH_APPEARANCE }).catch(error => {
        stop(proc);
        throw error;
      });
    }
    const hush = new Hush(name, dir, proc, bootMs, control, spawnedAt);
    live.add(hush);
    await hush.listPages();
    return hush;
  }

  get pid() {
    return this.proc.pid;
  }

  pages(): Page[] {
    return [...this.handles.values()];
  }

  // One handle per page for as long as the page lives, so a test can compare pages the way it compares Playwright's.
  private handles = new Map<number, Page>();

  // pages() is synchronous like Playwright's, so it answers from the list each state read or wait last saw.
  private notePages(entries: PageEntry[]) {
    const live = new Set(entries.map(e => e.id));
    for (const [id, handle] of this.handles) {
      if (!live.has(id)) {
        (handle as unknown as ControlPage).note(undefined);
        this.handles.delete(id);
      }
    }
    for (const entry of entries) this.handle(entry);
  }

  handle(entry: PageEntry): Page {
    const known = this.handles.get(entry.id);
    if (known) {
      (known as unknown as ControlPage).note(entry);
      return known;
    }
    const made = ControlPage.make(this, entry);
    this.handles.set(entry.id, made);
    return made;
  }

  async listPages(): Promise<PageEntry[]> {
    const { pages } = await this.call("debug.pages");
    this.notePages(pages);
    return pages;
  }

  page(): Page {
    const page = this.pages()[0];
    if (!page) throw new Error("Hush has no page");
    return page;
  }

  call(verb: string, args: Record<string, unknown> = {}, timeoutMs?: number) {
    return this.control.call(verb, args, timeoutMs);
  }

  async state(): Promise<any> {
    const s = await this.call("debug.state");
    this.notePages(s.pages);
    return s;
  }

  // The Accessibility API sees no window while the screen is locked and lists only the active Space's windows, and either
  // can start mid-run, for one when the user is in a full-screen app, so a check asks right before it reads the tree.
  async axHidden(): Promise<string | null> {
    if (macprobe("trusted").locked) return "the screen is locked";
    return (await this.state()).window?.activeSpace === false ? "Hush's window is off the active Space" : null;
  }

  // The title's history is a dropdown under the header, so this opens it through the title button first.
  async chatList(): Promise<any> {
    let last = -1;
    // The panel slides in, so the click waits until it holds still inside the window.
    const s = await this.waitFor("the chat panel at rest", s => {
      const { x, w } = s.answerCard.frame, still = x === last && x + w <= s.window.frame.w;
      last = x;
      return still || s.answerCard.historyMenu != null;
    });
    if (!s.answerCard.historyMenu) {
      const button = s.answerCard.titleButton.frame;
      await this.click(button.x + button.w / 2, button.y + button.h / 2);
    }
    return this.waitFor("the title's history", s => s.answerCard.historyMenu != null);
  }

  async chatRow(name: string): Promise<any> {
    const s = await this.chatList();
    return s.answerCard.historyMenu.groups.flatMap((g: any) => g.rows).find((r: any) => r.name === name);
  }

  // A row's menu opens from the ⋯ that shows under the pointer, so a menu pick hovers the row first.
  async chatMenu(name: string, title: string): Promise<any> {
    let s = await this.chatList();
    const at = (s: any) => s.answerCard.historyMenu.groups.flatMap((g: any) => g.rows).find((r: any) => r.name === name);
    const row = at(s);
    if (!row) throw new Error(`the history has no ${name}, rows ${JSON.stringify(s.answerCard.historyMenu.groups)}`);
    await this.hover(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
    s = await this.waitFor(`${name}'s menu button`, s => !!at(s)?.more);
    const more = at(s).more;
    return this.menu(more.x + more.w / 2, more.y + more.h / 2, title);
  }

  // Every row's title as the dropdown shows it, for a check on the whole list.
  async chatTitles(): Promise<string[]> {
    const s = await this.chatList();
    return s.answerCard.historyMenu.groups.flatMap((g: any) => g.rows.map((r: any) => r.title));
  }

  async waitFor(what: string, test: (state: any) => boolean, timeoutMs = 15000): Promise<any> {
    const end = performance.now() + timeoutMs;
    let last: any;
    while (performance.now() < end) {
      last = await this.state();
      if (test(last)) return last;
      await Bun.sleep(50);
    }
    throw new Error(`timed out waiting for ${what}${await this.hiccupReport()}, last state ${JSON.stringify(last)}`);
  }

  // A wait often times out on a hiccup that left no log line, so the error names a report of the trace saved at that moment.
  private async hiccupReport(): Promise<string> {
    const saved = await this.call("debug.trace", { save: true }, 5000).catch(() => null);
    return saved?.path ? `, hiccup report at ${saved.path}` : "";
  }

  // The whole window as the user would see it, drawn by Hush itself, so it works locked and offscreen.
  async capture(label: string, task?: string, window?: "pip" | "little" | "popup" | number): Promise<string> {
    const path = join(this.dir, `${String(++this.shots).padStart(2, "0")}-${label}.png`);
    const shot = await this.call("debug.capture", { path, ...(task ? { task } : {}), ...(window ? { window } : {}) });
    // A label cut off at its edge is easy to miss in a PNG, so every capture fails on one.
    if (shot.clipped?.length) throw new Error(`the ${label} capture has clipped labels: ${JSON.stringify(shot.clipped)}`);
    return path;
  }

  // Click and capture aimed at the Picture in Picture panel, in its own points from the top left.
  pip() {
    return {
      click: (x: number, y: number) => this.call("debug.click", { x, y, window: "pip" }),
      capture: (label: string) => this.capture(label, undefined, "pip"),
    };
  }

  // The input and capture verbs aimed at the newest Little window, in its own points from the top left.
  little() {
    const window = "little";
    return {
      click: (x: number, y: number) => this.call("debug.click", { x, y, window }),
      key: (key: string, ...modifiers: string[]) => this.call("debug.key", { key, modifiers, window }),
      type: (text: string) => this.call("debug.type", { text, window }),
      menu: (x: number, y: number, title: string) => this.call("debug.menu", { x, y, title, window }),
      capture: (label: string) => this.capture(label, undefined, window),
    };
  }

  // The input and capture verbs aimed at one BrowserWindow, in its own points from the top left. 0 is the main window and each
  // later number is the next window debug.state's windows lists, so a private window is 1 unless another was opened before it.
  window(index: number) {
    const window = index;
    return {
      click: (x: number, y: number) => this.call("debug.click", { x, y, window }),
      key: (key: string, ...modifiers: string[]) => this.call("debug.key", { key, modifiers, window }),
      type: (text: string) => this.call("debug.type", { text, window }),
      menu: (x: number, y: number, title: string) => this.call("debug.menu", { x, y, title, window }),
      capture: (label: string) => this.capture(label, undefined, window),
      state: async () => (await this.state()).windows[index],
    };
  }

  // The same verbs aimed at the newest pop-up window.
  popup() {
    const window = "popup";
    return {
      click: (x: number, y: number) => this.call("debug.click", { x, y, window }),
      key: (key: string, ...modifiers: string[]) => this.call("debug.key", { key, modifiers, window }),
      type: (text: string) => this.call("debug.type", { text, window }),
      capture: (label: string) => this.capture(label, undefined, window),
    };
  }

  // The input and capture verbs aimed at a task's page in the card. The helper opens the card once, when it is made,
  // and every later input fails loudly if something took it away, so a scenario can test the card staying or leaving.
  panel(task: string) {
    const hush = this;
    const opening = (async () => {
      const now = await hush.state();
      if (now.tasks.find((t: any) => t.name === task)?.shownInCard !== true) await hush.call("debug.claudePage", { task });
      return hush.waitFor("Claude's page in the card", s => {
        const t = s.tasks.find((x: any) => x.name === task);
        return t?.shownInCard === true && t.card != null && t.pages.some((p: any) => p.shown && p.visibility === "visible");
      });
    })();
    const ready = async () => {
      await opening;
      const { shown } = await hush.call("debug.claudePage", {}) as any;
      if (shown !== task) throw new Error(`the card stopped showing ${task}, so the input has nowhere to land`);
    };
    return {
      open: () => opening,
      click: async (x: number, y: number) => { await ready(); return hush.click(x, y); },
      key: async (key: string, ...modifiers: string[]) => { await ready(); return hush.key(key, ...modifiers); },
      type: async (text: string) => { await ready(); return hush.type(text); },
      menu: async (x: number, y: number, title: string) => { await ready(); return hush.menu(x, y, title); },
      capture: async (label: string) => { await ready(); return hush.capture(label); },
    };
  }

  key(key: string, ...modifiers: string[]) {
    return this.call("debug.key", { key, modifiers });
  }

  // A key from key() keeps its modifiers down, so flags() with the ones still held lets go of the rest.
  flags(...modifiers: string[]) {
    return this.call("debug.flags", { modifiers });
  }

  // x and y are window points from the top left, the same frame as a capture.
  // hold keeps the button down that many ms, so work the mouse down queued runs before the up, as with the user's click.
  click(x: number, y: number, button: "left" | "right" | "middle" | "back" = "left", count = 1, modifiers: string[] = [], hold = 0) {
    return this.call("debug.click", { x, y, button, count, modifiers, hold });
  }

  // Points as in click.
  // press false continues a drag held with release false.
  drag(from: [number, number], to: [number, number], opts: { press?: boolean; release?: boolean } = {}) {
    return this.call("debug.drag", { from, to, ...opts });
  }

  // A two-finger trackpad swipe at a point as in click. dx is finger travel, positive to the right, over ms in 16 ms steps.
  // release false holds the fingers down, press false goes on with a held swipe, and hold rests them that many ms before the lift.
  swipe(x: number, y: number, dx: number, opts: { ms?: number; hold?: number; press?: boolean; release?: boolean; cancel?: boolean } = {}) {
    return this.call("debug.swipe", { x, y, dx, ...opts });
  }

  // Mouse wheel notches 30 ms apart at a point as in click, in lines signed like AppKit's deltas, so dx below 0 scrolls
  // toward what's to the right. pixels sends points instead of lines, as a trackpad does, and press clicks a point in the
  // same main thread turn before the first notch.
  wheel(x: number, y: number, dx: number, opts: { dy?: number; count?: number; pixels?: boolean; press?: [number, number] } = {}) {
    return this.call("debug.wheel", { x, y, dx, dy: opts.dy ?? 0, count: opts.count ?? 1, pixels: opts.pixels, press: opts.press });
  }

  type(text: string) {
    return this.call("debug.type", { text });
  }

  // Scrolls the sidebar's tab list so the point y from its top shows at the top, since a wheel notch never moves it in a test window.
  scrollSidebar(y: number) {
    return this.call("debug.scroll", { y });
  }

  // A test can't move the user's cursor, so this hands the point straight to the hidden sidebar's pointer check.
  hover(x: number, y: number) {
    return this.call("debug.hover", { x, y });
  }

  // Picks an item from the context menu of whatever is at the point, without the menu's own mouse tracking.
  menu(x: number, y: number, title: string) {
    return this.call("debug.menu", { x, y, title });
  }

  // Reads a main menu submenu, like "View" or "View > Developer", as items, checked and dim, without opening it.
  // A window number reads it as that window validates it, 0 being the main window.
  mainMenu(title: string, window?: number) {
    return this.call("debug.mainMenu", { title, window });
  }

  // A test instance can't open a real menu, so this draws one item's view from the menu at the point into a PNG.
  async menuShot(x: number, y: number, title: string, label: string): Promise<any> {
    const path = join(this.dir, `${String(++this.shots).padStart(2, "0")}-${label}.png`);
    return { path, ...(await this.call("debug.menuView", { x, y, title, path })) };
  }

  // Goes through Cmd+L, typing and Return, the same path the user's keyboard takes.
  async open(url: string) {
    await this.key("l", "cmd");
    await this.waitFor("address focus", s => s.responder.inAddress);
    await this.key("a", "cmd");
    await this.type(url);
    await this.key("return");
  }

  // Goes through Cmd+T, the command bar and Return, so the address opens a new tab after the open tabs.
  async newTab(url: string) {
    await this.key("t", "cmd");
    await this.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
    await this.type(url);
    await this.key("return");
  }

  alive(): boolean {
    return this.proc.exitCode === null && this.proc.signalCode === null;
  }

  // The page for one of a task's target IDs.
  async pageFor(targetID: string): Promise<Page> {
    const id = Number(/^webkit-(\d+)$/.exec(targetID)?.[1]);
    const entry = (await this.listPages()).find(p => p.id === id);
    if (!entry) throw new Error(`no WebKit page for target ${targetID}`);
    return this.handle(entry);
  }

  // A new page or navigation can land a moment after Hush shows it, so this waits.
  async waitForPage(what: string, test: (page: Page) => boolean, timeoutMs = 5000): Promise<Page> {
    const end = performance.now() + timeoutMs;
    while (performance.now() < end) {
      await this.listPages();
      const page = this.pages().find(test);
      if (page) return page;
      await Bun.sleep(25);
    }
    throw new Error(`no page for ${what} after ${timeoutMs} ms, pages at ${this.pages().map(p => p.url()).join(", ")}`);
  }

  log(): string {
    const path = join(this.dir, "hush.log");
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  }

  // WebKit's helpers run in the instance's pid domain, which goes with it, so only a list
  // taken while the instance runs names them all.
  private kin(): Proc[] {
    const all = macprobe("procs") as Proc[];
    const ours = new Set([this.pid, ...served(this.pid)]);
    for (let grew = true; grew; ) {
      grew = false;
      for (const p of all) {
        if (ours.has(p.pid) || !(ours.has(p.ppid) || p.pgid === this.pid)) continue;
        ours.add(p.pid);
        grew = true;
      }
    }
    return all.filter(p => p.pid !== this.pid && ours.has(p.pid));
  }

  // A helper still running 2 s after its instance is a leak, so each one gets a SIGKILL, and one that survives that too is a FAIL line.
  private async reap(kin: Proc[], exitAt: number) {
    const known = new Map(kin.map(p => [p.pid, p.start]));
    // A helper spawned after the list joins the group, and a pid's next owner starts after the instance was gone.
    const ours = (p: Proc) => p.pid !== this.pid && (known.get(p.pid) === p.start || (p.pgid === this.pid && p.start >= this.spawnedAt && p.start <= exitAt));
    const left = async (ms: number) => {
      const end = performance.now() + ms;
      let found = (macprobe("procs") as Proc[]).filter(ours);
      while (found.length && performance.now() < end) {
        await Bun.sleep(100);
        found = (macprobe("procs") as Proc[]).filter(ours);
      }
      return found;
    };
    const outlived = await left(2000);
    // A listed pid can have a new owner by the kill while the group's id can't be reused, so the group's members go by the group kill.
    if (outlived.some(p => p.pgid === this.pid)) stop(this.proc);
    for (const p of outlived) {
      if (p.pgid === this.pid) continue;
      try {
        process.kill(p.pid, "SIGKILL");
      } catch {}
    }
    return { outlived, leftovers: outlived.length ? await left(2000) : [] };
  }

  private stray(p: Proc, quitAt: number) {
    const s = Math.abs(p.start - quitAt) / 1000;
    const when = p.start >= quitAt ? `${s.toFixed(1)} s after the quit began` : `${s.toFixed(1)} s before the quit`;
    return `${p.path.split("/").pop() || "a process"} ${p.pid} outlived instance ${this.pid}: started ${when}, parent ${p.ppid}, group ${p.pgid}`;
  }

  // A crash takes no quit, so this SIGKILLs the instance's group the way its parent watch does, and answers a FAIL line for each helper left.
  async kill(): Promise<string[]> {
    const kin = this.kin();
    const at = Date.now();
    stop(this.proc);
    await this.proc.exited;
    live.delete(this);
    return (await this.reap(kin, Date.now())).leftovers.map(p => `FAIL ${this.stray(p, at)}`);
  }

  private answer?: Promise<QuitResult>;

  // A second quit found the instance gone and wrote a 0 ms quit with no kin over the first one's result.json, so every call gets the first answer.
  quit(timeoutSecs = 20): Promise<QuitResult> {
    return (this.answer ??= this.end(timeoutSecs));
  }

  private async end(timeoutSecs: number): Promise<QuitResult> {
    let front: any;
    let t0 = performance.now();
    let quitAt = Date.now();
    let watcher: Subprocess | undefined;
    let kin: Proc[] = [];
    let asked: QuitResult["failed"] = null;
    let failed: QuitResult["failed"] = null;
    // AppKit turns a quit event down while a sheet is up, so whether Hush heard the quit tells a refused quit from a slow one.
    const heard = () => this.log().split("\n").filter(line => line.endsWith(" terminate requested")).length;
    let before = 0;
    try {
      front = macprobe("front");
      this.control.close();
      kin = this.kin();
      t0 = performance.now();
      quitAt = Date.now();
      // The engine waits for its network helper to exit and its watchdog ends a wait over 10 s with exit 2, so a quit still running at 6 s
      // leaves both processes' stacks beside the log.
      const sampled = `sleep 6; kill -0 ${this.pid} 2>/dev/null || exit 0; helper=$(/usr/bin/pgrep -P ${this.pid} -f NetworkService | head -1); ` +
        `[ -n "$helper" ] && /usr/bin/sample $helper 3 -file "$0/slow-quit-network.txt" & /usr/bin/sample ${this.pid} 3 -file "$0/slow-quit.txt"; wait`;
      watcher = Bun.spawn(["/bin/sh", "-c", sampled, this.dir], { stdout: "ignore", stderr: "ignore" });
      before = heard();
      if (this.alive()) {
        try {
          const answer = macprobe("quit", String(this.pid), String(timeoutSecs));
          if (!answer.ok) asked = { step: answer.step, reason: answer.reason };
        } catch (error) {
          asked = { step: "apple event", reason: String(error) };
        }
      }
    } finally {
      if (performance.now() - t0 < 6000) watcher?.kill();
      else await Promise.race([watcher?.exited, Bun.sleep(8000)]);
      // A probe that throws would leave the instance running into later scenarios, so it ends here either way.
      if (this.alive()) {
        await Promise.race([this.proc.exited, Bun.sleep(1000)]);
        if (this.alive()) {
          failed = asked ?? { step: "exit wait", reason: `pid ${this.pid} still ran 1 s after macOS answered its quit` };
          if (heard() === before) failed = { ...failed, reason: `${failed.reason}, and hush.log has no terminate requested line since the quit began` };
          stop(this.proc);
          if (!(await Promise.race([this.proc.exited.then(() => true), Bun.sleep(5000).then(() => false)]))) {
            failed = { step: "group kill", reason: `pid ${this.pid} still ran 5 s after its group's SIGKILL, which came since ${failed.step} failed: ${failed.reason}` };
          }
        }
      }
      live.delete(this);
    }
    const exit = this.alive() ? null : await this.proc.exited;
    const quitMs = Math.round(performance.now() - t0);
    const exitAt = Date.now();
    const { outlived, leftovers } = await this.reap(kin, exitAt);
    if (leftovers.length) failed ??= { step: "reap", reason: `${leftovers.length} of the instance's processes outlived their SIGKILL` };
    const result: QuitResult = {
      exit,
      quitMs,
      crashes: crashReports(this.startedAt, this.proc.pid),
      failLines: [...this.log().split("\n").filter(l => / FAIL /.test(l)), ...leftovers.map(p => `FAIL ${this.stray(p, quitAt)}`)],
      frontmostWasHush: front.pid === this.pid,
      outlived: outlived.map(p => this.stray(p, quitAt)),
      failed,
    };
    const census = { pid: this.pid, quitAt, exitAt, kin: kin.length };
    writeFileSync(join(this.dir, "result.json"), JSON.stringify({ name: this.name, bootMs: this.bootMs, ...result, ...census }, null, 1));
    if (unregisterOnQuit) Bun.spawnSync([lsregister, "-u", bundle]);
    return result;
  }

  // Profiles are tens of MB, so a passing scenario keeps only its log and screenshots.
  dropProfile() {
    rmSync(join(this.dir, "User Data"), { recursive: true, force: true });
  }
}
