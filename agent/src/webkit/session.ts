import { compile, config, now, prepare, readShot, setTimeout, shotNames, sleep, uuid } from "#edge";
import { Cancelled, type Call } from "../call";
import { Clock } from "../clock";
import { ControlError, type ControlClient } from "../control";
import { compareSnapshots, type SnapshotChange } from "../diff";
import { withRun, type HushLink } from "../link";
import { describeRef, findRef, type RefDesc } from "../script";
import type { Secrets } from "../secrets";
import {
  ToolError, clip, clipChange, crashLine, describe, eventCap, failureCode, helperNames, hostOf,
  proofSnapshotCap, render, sha12, stageLost, textCap, toolSnapshotCap, valueSnapshotCap, within,
  type Executed, type Frame, type Proof, type ShotOptions, type StartArgs, type Started, type TaskEvent,
} from "../session";
import { failedLoads, type FailedLoad } from "../loads";
import { shownURL } from "../urls";
import { noRouting, watchInstead } from "./network";
import { Feed, MissingError, never, Page, refusalPause, refused, settled, strict, WkDialog, type Locator, type Wire, type WkEvent } from "./page";

type Entry = { id: string; agent: string; page: Page; seeded: Promise<void>; snapshot?: string; snapshotURL?: string; dialog?: Held; filledURL?: string };
type Held = { dialog: WkDialog; kind: string; message: string };
type Outcome = { value?: unknown; failure?: unknown };
type Script = { from: number; refused?: ControlError; stopped?: true; over?: true; bound: WeakSet<object>; wire: ScriptWire; ear?: ScriptWire; wires: Map<Entry, ScriptWire>; context: Context; open: number };
// Who a call is for. Only a listener that hears an event right now counts as one, so a takeover refuses what it does after an await, as it does
// any other code a script left running. The session's own calls have none.
type Asker = { script: Script; listener: boolean };
type Work = (page: Page | undefined, context: Context) => Promise<unknown>;
type HandBack = { page?: string; did?: string };
// Hush says what the user did with an ask. An older one says nothing.
const hadIt = (back: HandBack | undefined) => back?.did ?? "the user had this page and handed it back";
type Paused = { run: Promise<Outcome>; script: Script; code: string; from: string | null; started: number; claimed: boolean };

// The user has the page or closed the task, so Hush refuses the rest of a script too.
const stopsScript = new Set(["paused", "task_closed"]);

// The scripts of every task that run and were not stopped.
const live = new Set<Script>();

const frameWidth = 800;
const frameBytes = 700_000;
// A Space's profile once took 42 s to open on a Mac short of memory, so a start waits well past the control client's 15 s.
const startLimit = 60_000;

// WebKit has no CDP, so each page of a task is driven through Hush's wk verbs and reports its changes on the control connection.
export class WebKitSession implements Wire {
  readonly feed = new Feed();
  private byId = new Map<string, Entry>();
  private byAgent = new Map<string, Entry>();
  private pageCount = 1;
  private current: Entry | undefined;
  private queue: TaskEvent[] = [];
  private dropped = 0;
  private paused: Paused | undefined;
  private readonly running: Script[] = [];
  // The script whose listener hears an event right now.
  hearing: Script | undefined;
  // Hush reports a new page before it answers the task.open that asked, so the report of a stopped script's page finds that script here.
  private readonly opening = new Set<{ script?: Script }>();
  private readonly clocks = new Set<Clock>();
  // A script that was running when the user had the page stops too, even when another call heard of the hand back.
  private handBacks = 0;
  private touches = 0;
  private owed: HandBack | undefined;
  // The page the last result showed, so a hand back can say it is gone.
  private seen: Entry | undefined;
  private dialogWaiters = new Set<(entry: Entry) => void>();
  private staged: { entry: Entry; ref: string } | undefined;
  private notes: Map<string, RefDesc | null> | undefined;
  private replayRefs: Record<string, RefDesc | null> | undefined;
  // Hush reports a crash by URL after it closed the page, so a page that closed leaves its id here for that report.
  private closedAt = new Map<string, string>();
  private timedOut: string[] = [];
  private readonly shotName: () => string;
  private stop: () => void = () => {};
  defaultTimeout = 10_000;
  navigationTimeout = 25_000;
  gone = false;
  slept = false;
  allow: string[];
  private readonly unclose: () => void;

  private constructor(readonly started: Started, private readonly link: HushLink, private readonly control: ControlClient,
                      allow: string[], private readonly secrets: Secrets) {
    this.allow = allow;
    this.shotName = shotNames(link.tasksRoot, started.task);
    // A hush-agent runs many tasks on one connection, so an ended task takes its listener off it.
    this.unclose = control.onClose(() => { this.gone = true; });
  }

  static async start(link: HushLink, args: StartArgs, secrets: Secrets): Promise<WebKitSession> {
    const control = await link.control();
    await control.call("wk.prepare", prepare());
    // A task's first page reports itself while task.start still runs, so its lines wait here for the session.
    const early: Record<string, any>[] = [];
    let sink = (event: Record<string, any>) => { early.push(event); };
    const stop = control.onEvent(event => { if (event.task === args.name) sink(event); });
    try {
      const started: Started = await control.call("task.start", {
        name: args.name, space: args.space, allow: args.allow, take: args.take ?? false, run: config.run,
      }, startLimit).catch((error: unknown) => {
        if (!(error instanceof ControlError) || error.code !== "timeout") throw error;
        throw new ToolError("still_opening", `Hush hasn't opened the ${args.space} Space's profile in ${startLimit / 1000} s, which happens when the Mac is ` +
          "short of memory, so call task_start again with the same name to keep waiting");
      });
      const session = new WebKitSession(started, link, control, args.allow, secrets);
      session.stop = stop;
      const { targetIDs } = await control.call("task.pages", { name: started.task });
      // A resumed task's pages sit where the last session left them, so the reply waits for each one's address.
      await Promise.all((targetIDs as string[]).map(agent => session.track(agent, false).seeded));
      session.current = [...session.byId.values()][0];
      sink = event => session.heard(event);
      for (const event of early) session.heard(event);
      return session;
    } catch (error) {
      stop();
      throw error;
    }
  }

  // A tab the user lent has no task to start, so the session takes its one page from Hush and drives it where it shows.
  static async lend(link: HushLink, name: string, secrets: Secrets): Promise<WebKitSession> {
    const control = await link.control();
    const lent = await lentInfo(control, name);
    await control.call("wk.prepare", prepare());
    const started: Started = { task: name, space: lent.space, resumed: true, paused: null, lent: true };
    const session = new WebKitSession(started, link, control, [], secrets);
    session.stop = control.onEvent(event => { if (event.task === name) session.heard(event); });
    const { targetIDs } = await control.call("task.pages", { name }).catch((error: unknown) => {
      session.stop();
      throw error instanceof ControlError ? new ToolError(error.code, error.reason) : error;
    });
    session.current = session.track((targetIDs as string[])[0]!, false);
    await session.current.seeded;
    return session;
  }

  get name() {
    return this.started.task;
  }

  get tasksRoot() {
    return this.link.tasksRoot;
  }

  // A lend can end and its name go to another tab between two calls, so each call asks Hush which page the name holds.
  async checkLent() {
    if (!this.started.lent || this.gone) return;
    let lent: { page?: string | null };
    try {
      lent = await lentInfo(this.control, this.name);
    } catch (error) {
      await this.detach();
      throw error;
    }
    if (lent.page && this.current && lent.page !== this.current.agent) await this.detach();
  }

  where(): string | null {
    const page = this.current?.page;
    return page && !page.closed ? page.url() : null;
  }

  noteRefs() {
    this.notes = new Map();
  }

  takeRefs(): Record<string, RefDesc | null> {
    const notes = this.notes;
    this.notes = undefined;
    return Object.fromEntries(notes ?? []);
  }

  mapRefs(refs: Record<string, RefDesc | null>, keep: boolean) {
    this.replayRefs = keep ? { ...this.replayRefs, ...refs } : refs;
  }

  pages() {
    return [...this.byId.values()].map(entry => ({ id: entry.id, url: entry.page.url(), current: entry === this.current }));
  }

  // Only a script stops, and its calls come through its ScriptWire.
  readonly stopped = false;

  bind<T>(listener: (value: T) => void): (value: T) => void {
    return listener;
  }

  context() {
    return undefined;
  }

  private script(): Script {
    const script = { from: this.handBacks, bound: new WeakSet(), wires: new Map(), open: 0 } as unknown as Script;
    script.wire = new ScriptWire(this, script);
    script.context = new Context(script.wire).proxy;
    return script;
  }

  newest(): Script | undefined {
    return this.running.findLast(script => !script.stopped);
  }

  handle(agent: string): string {
    const entry = this.byAgent.get(agent);
    return entry ? `use("${entry.id}")` : "context.newPage()";
  }

  // Each page gets its own wire, since a page can go to a later script while the rest stay.
  private view(entry: Entry, asker?: Asker): Page {
    if (!asker) return entry.page.proxy;
    const { wires } = asker.script;
    let wire = wires.get(entry);
    if (!wire) wires.set(entry, wire = new ScriptWire(this, asker.script));
    return entry.page.as(wire);
  }

  // A page keeps its listeners for as long as it is open, so a stopped script's go now with all they hold.
  private halt(script: Script) {
    script.stopped = true;
    live.delete(script);
    for (const { page } of this.byId.values()) page.drop(script.bound);
  }

  async call(page: string, verb: string, args: Record<string, unknown> = {}, ms?: number, asker?: Asker): Promise<any> {
    if (asker?.script.stopped) return never();
    try {
      this.check();
      this.refuseStopped(asker);
    } catch (error) {
      if (asker) await sleep(refusalPause);
      throw error;
    }
    const script = asker?.listener ? undefined : asker?.script;
    let touches = asker && verb !== "fields";
    if (touches) this.touch();
    try {
      // Hush lets only the Ask Claude chat that lent a tab act in it, so a lent tab's verbs say which chat is asking.
      return await this.control.call(`wk.${verb}`, withRun({ name: this.name, page, ...args, ...(script ? { script: true } : {}) }), ms ?? 15_000);
    } catch (error) {
      if (!(error instanceof ControlError)) throw error;
      // Hush ends a call with its step, so the code got no answer that could hold a field.
      if (error.code === "cancelled") touches = false;
      if (error.code === "js") throw new Error(error.reason);
      if (error.code === "not_on_webkit") throw new MissingError(error.reason);
      if (stopsScript.has(error.code) && script) script.refused = error;
      if (["paused", "read_only", "taken_back", "lent_tab", "lent_dialog", "size_refused", "unknown_task", "task_closed", "tab_asleep", "task_held"].includes(error.code)) {
        throw new ToolError(error.code, error.reason);
      }
      throw new Error(`${error.code}: ${error.reason}`);
    } finally {
      // The answer can hold a field that a read made meanwhile came too early for.
      if (touches) this.touch();
    }
  }

  async newPage(asker?: Asker): Promise<Page> {
    const seq = this.feed.seq;
    if (asker?.script.stopped) return never();
    try {
      this.refuseStopped(asker);
    } catch (error) {
      await sleep(refusalPause);
      throw error;
    }
    const opening = { script: asker?.script };
    this.opening.add(opening);
    const { targetID } = await this.control.call("task.open", { name: this.name, url: "about:blank" }).catch((error: unknown) => {
      if (!(error instanceof ControlError) || !stopsScript.has(error.code)) throw error;
      if (asker && !asker.listener) asker.script.refused = error;
      throw new ToolError(error.code, error.reason);
    }).finally(() => this.opening.delete(opening));
    const entry = this.track(targetID, true, !this.current || !asker?.script.stopped);
    // The blank page's own load would end a goto that starts before it finishes, so the page is handed over loaded.
    await this.feed.wait(e => e.page === targetID && e.type === "nav" && e.phase === "finish", 2000, seq).catch(() => {});
    return this.view(entry, asker);
  }

  async nextPage(after: number, ms: number, asker?: Asker): Promise<Page> {
    const event = await this.feed.wait(e => e.type === "page" && this.byAgent.has(e.page!), ms, after).catch(() => {
      throw new Error(`waitForEvent: Timeout ${ms}ms exceeded while waiting for event "popup"`);
    });
    return this.view(this.byAgent.get(event.page!)!, asker);
  }

  dialogFor(page: Page): Promise<WkDialog> {
    return new Promise(resolve => page.once("dialog", resolve));
  }

  // task_start's url runs as a script does, so its block, failed load and dialog read as they do from execute.
  async open(url: string, call?: Call): Promise<Executed> {
    const first = this.current;
    // A new task's blank page can still be loading, and its end would pass for the end of this load.
    if (first?.page.url() === "about:blank") {
      await this.feed.wait(e => e.page === first.agent && e.type === "nav" && e.phase === "finish", 2000, 0).catch(() => {});
    }
    return this.execute(async (page, context) => { await (page ?? await context.newPage()).goto(url); }, undefined, call);
  }

  async execute(code: string | Work, timeoutMs = 30_000, call?: Call): Promise<Executed> {
    await this.act(call);
    await this.collect();
    const open = this.openDialog();
    if (open) {
      throw new ToolError("dialog_open", `${open.id} has a ${open.dialog!.kind} open, so answer it with the dialog tool first`,
        await this.proof(), await this.drain());
    }
    const script = this.script();
    if (call?.cancelled) throw new Cancelled();
    const run = this.run(code, timeoutMs, script);
    const paused: Paused = { run, script, code: String(code), from: this.current?.page.url() ?? null, started: now(), claimed: true };
    return this.follow(paused, call);
  }

  async dialog(accept: boolean, text?: string, page?: string, call?: Call): Promise<Executed> {
    await this.act(call);
    await this.collect();
    let entry: Entry | undefined;
    try {
      entry = page ? this.pick(page) : this.openDialog();
    } catch (error) {
      if (!(error instanceof ToolError)) throw error;
      throw new ToolError(error.code, error.message, await this.proof(), await this.drain());
    }
    const held = entry?.dialog;
    if (!entry || !held) {
      throw new ToolError("no_dialog", `${page ?? `task ${this.name}`} has no dialog open, so check events for one Hush dismissed`,
        await this.proof(), await this.drain());
    }
    // Nothing has reached the page yet, so a cancelled answer leaves the dialog open and its code waiting.
    if (call?.cancelled) throw new Cancelled();
    entry.dialog = undefined;
    this.pace();
    const paused = this.paused;
    this.paused = undefined;
    if (paused) paused.claimed = true;
    const seq = this.feed.seq;
    await (accept ? held.dialog.accept(text) : held.dialog.dismiss()).catch((error: unknown) => {
      const reason = clip(error instanceof Error ? error.message : String(error), textCap);
      this.push({ type: "answer_failed", page: entry.id, kind: held.kind, reason });
      // A dialog Hush no longer has open would hold every later execute, so it isn't put back.
      if (reason.startsWith("no_dialog:") || this.feed.since(seq, entry.agent).some(event => event.type === "dialog_closed" || event.type === "closed")) return;
      entry.dialog = held;
      this.pace();
    });
    this.log({ event: "dialog", page: entry.id, kind: held.kind, accept });
    if (paused) return this.follow(paused, call);
    return { proof: await this.proof(), events: await this.drain(), ms: 0 };
  }

  private async follow(paused: Paused, call?: Call): Promise<Executed> {
    let stop = () => {};
    const opened = new Promise<"dialog">(resolve => {
      const waiter = () => resolve("dialog");
      this.dialogWaiters.add(waiter);
      stop = () => this.dialogWaiters.delete(waiter);
    });
    let first: Outcome | "dialog";
    try {
      const next = this.openDialog() ? Promise.resolve("dialog" as const) : Promise.race([paused.run, opened]);
      first = await (call ? call.wait(next, () => this.halt(paused.script)) : next);
    } catch (error) {
      if (error instanceof Cancelled) this.logCancelled(paused);
      throw error;
    } finally {
      stop();
    }
    if (first === "dialog") {
      paused.claimed = false;
      this.paused = paused;
      paused.run.then(outcome => this.finishedLate(paused, outcome));
      const proof = await this.proof();
      const events = await this.drain();
      // The client never hears this call paused, so nothing may go on once the dialog is answered.
      if (call?.cancelled && this.paused === paused) {
        this.paused = undefined;
        paused.claimed = true;
        this.halt(paused.script);
        this.logCancelled(paused);
        throw new Cancelled();
      }
      this.log({ event: "execute", code: sha12(paused.code), from: paused.from, paused: true });
      return { proof, events, ms: Math.round(now() - paused.started), paused: true };
    }
    return this.settle(paused, first, call);
  }

  private logCancelled(paused: Paused) {
    this.log({ event: "execute", code: sha12(paused.code), from: paused.from, ms: Math.round(now() - paused.started), ok: false, cancelled: true });
  }

  private async run(code: string | Work, timeoutMs: number, script: Script): Promise<Outcome> {
    let late = (_: ToolError) => {};
    const ranOut = new Promise<never>((_, reject) => { late = reject; });
    const clock = new Clock(timeoutMs, () => {
      this.halt(script);
      late(this.ranPast(timeoutMs));
    });
    this.clocks.add(clock);
    this.running.push(script);
    live.add(script);
    this.pace();
    try {
      const run = typeof code === "string" ? compile(helperNames, code) : code as ReturnType<typeof compile>;
      const { wire, context } = script;
      return { value: await Promise.race([ranOut, run(
        this.current && this.view(this.current, { script, listener: false }),
        context,
        () => wire.pages(),
        (id: string) => wire.use(id),
        async () => (await wire.snapshot({ full: true })).text,
        (id: string) => wire.ref(id),
        (options?: ShotOptions) => wire.screenshot(options ?? {}),
        (method: string, params?: object) => wire.cdp(method, params),
      )]) };
    } catch (failure) {
      return { failure };
    } finally {
      clock.stop();
      this.clocks.delete(clock);
      this.running.splice(this.running.indexOf(script), 1);
      live.delete(script);
      script.over = true;
      // The next step on a lent tab can be another session's, so what this code left running stops here.
      if (this.started.lent) {
        if (script.open && !script.stopped) this.push({ type: "unawaited", count: script.open });
        this.halt(script);
      }
    }
  }

  // A dialog holds the page until somebody answers it, so the code's time stops with it.
  private pace() {
    const held = this.openDialog() !== undefined;
    for (const clock of this.clocks) held ? clock.hold() : clock.run();
  }

  private ranPast(timeoutMs: number): ToolError {
    return new ToolError("timeout", `the code ran past ${timeoutMs} ms, so it was stopped, and nothing it does from here reaches the page. ` +
      "A step already sent can still land, and so can code it left running in the page with page.evaluate, so read the page before the next step");
  }

  private async settle(paused: Paused, { value, failure }: Outcome, call?: Call): Promise<Executed> {
    const script = paused.script, refused = script.refused;
    const ms = Math.round(now() - paused.started);
    if (refused && call) {
      const planned = this.current;
      // An older Hush refuses the wait too, so the script's own result stands.
      const back = await this.waitForHandBack(call).catch((error: unknown) => {
        if (!(error instanceof ControlError) || error.code !== "paused") throw error;
        return undefined;
      });
      if (back || script.from !== this.handBacks) {
        this.log({ event: "execute", code: sha12(paused.code), from: paused.from, ms, ok: false, ...this.why(failure ?? refused) });
        const how = failure ? "The script stopped when the user took the page" : "The script caught the refusal and went on";
        const where = failure ? describe(failure).replace(refused.reason, "").trim() : "";
        throw await this.handedBack(back?.page, planned,
          `${hadIt(back)}. ${how}, and nothing after that ran on the page.${where ? `\n${where}` : ""}`);
      }
    }
    const proof = await this.proof(value === undefined || failure ? proofSnapshotCap : valueSnapshotCap);
    const events = await this.drain();
    this.log({ event: "execute", code: sha12(paused.code), from: paused.from, to: proof.page ? shownURL(proof.url) : null, ms, ok: !failure, ...this.why(failure) });
    const blocked = events.flatMap(event => (event.type === "blocked" ? [event.url] : []));
    const crashed = events.find(event => event.type === "crashed");
    if (failure && crashed?.type === "crashed") {
      throw new ToolError("page_crashed", `${crashed.page ?? "the page"} at ${crashed.url} ${crashLine(crashed.reason)}, ` +
        "so Hush closed it. Open it again with context.newPage()", proof, events);
    }
    if (failure && blocked.length) {
      throw new ToolError("blocked_origin", `${blocked.join(", ")} isn't on task ${this.name}'s allow list ` +
        `(${this.allow.join(", ") || "empty"}), so Hush stopped the navigation`, proof, events);
    }
    if (failure) {
      const code = failure instanceof MissingError ? "not_on_webkit" : failureCode(failure);
      const text = code === "path_not_allowed" ? describe(failure).replace(/^[\s\S]*?path_not_allowed: /, "") : describe(failure);
      throw new ToolError(code, text, proof, events);
    }
    return { value: render(value), proof, events, ms };
  }

  private finishedLate(paused: Paused, outcome: Outcome) {
    if (paused.claimed) return;
    // Code that pauses twice waits here twice, so the first one through reports it.
    paused.claimed = true;
    if (this.paused === paused) this.paused = undefined;
    const { value } = outcome, failure = outcome.failure ?? paused.script.refused;
    this.push(failure ? { type: "finished", ok: false, error: describe(failure) } : { type: "finished", ok: true, value: render(value) });
    this.log({ event: "execute", code: sha12(paused.code), from: paused.from, ms: Math.round(now() - paused.started), ok: !failure, late: true, ...this.why(failure) });
  }

  // The log keeps a hash of the code, so the error is the only trace of why a step failed.
  private why(failure: unknown): { error?: string } {
    return failure ? { error: this.secrets.scrub(clip(describe(failure), textCap)) } : {};
  }

  private openDialog(): Entry | undefined {
    return [...this.byId.values()].find(entry => entry.dialog);
  }

  async snapshot(options: { page?: string; full?: boolean; cap?: number } = {}, asker?: Asker): Promise<{ page: string; change: SnapshotChange; text: string }> {
    const entry = this.pick(options.page);
    this.refuseDialog(entry);
    const text = await capture(this.view(entry, asker));
    await this.collect(entry, asker);
    const url = entry.page.url();
    const before = options.full || entry.snapshotURL !== url ? undefined : entry.snapshot;
    // The next result compares with the last text a caller got, and nobody reads a stopped script's.
    if (!asker?.script.stopped) Object.assign(entry, { snapshot: text, snapshotURL: url });
    return { page: entry.id, change: clipChange(compareSnapshots(before, text), options.cap ?? toolSnapshotCap), text };
  }

  touch() {
    this.touches++;
    this.secrets.unread.add(this);
  }

  // False when a field that code could have read may be missing from the secrets.
  async collect(only?: Entry, asker?: Asker): Promise<boolean> {
    const touches = this.touches, touched = this.secrets.unread.has(this);
    let read = true;
    for (const entry of only ? [only] : [...this.byId.values()]) {
      if (entry.page.closed) continue;
      if (entry.dialog) {
        if (touched) read = false;
        continue;
      }
      const fields = await within(1500, this.view(entry, asker).call("fields") as Promise<{ values: string[]; filled: boolean }>,
        () => new Error("the fields took over 1.5 s")).catch(() => null);
      if (!fields) {
        read = false;
        continue;
      }
      this.secrets.add(fields.values);
      const url = entry.page.url();
      if (fields.filled && entry.filledURL !== url) {
        entry.filledURL = url;
        this.push({ type: "filled", page: entry.id, host: hostOf(url) });
      }
    }
    if (read && !only && touches === this.touches) this.secrets.unread.delete(this);
    return read;
  }

  async proof(cap = proofSnapshotCap): Promise<Proof> {
    const entry = this.current;
    const none: Proof = { page: null, url: "", title: "", snapshot: { kind: "none" } };
    if (!entry || entry.page.closed) return none;
    this.seen = entry;
    const title = entry.dialog ? "" : await within(2000, entry.page.title(), () => new Error("no title")).catch(() => "");
    let snapshot: Proof["snapshot"];
    try {
      snapshot = entry.dialog ? { kind: "skipped", text: `${entry.id} has a ${entry.dialog.kind} open` }
        : (await this.snapshot({ page: entry.id, cap })).change;
    } catch (error) {
      snapshot = { kind: "error", text: describe(error) };
    }
    return { page: entry.id, url: entry.page.url(), title, failed: await this.failed(entry), snapshot };
  }

  async failedLoads(page?: string): Promise<{ url: string; failed: FailedLoad[] }> {
    const entry = this.pick(page);
    return { url: entry.page.url(), failed: await this.failed(entry) };
  }

  private async failed(entry: Entry): Promise<FailedLoad[]> {
    if (entry.page.closed) return [];
    const state = await within(1500, entry.page.call("state") as Promise<{ failed?: unknown }>, () => new Error("no state")).catch(() => null);
    return failedLoads(state?.failed);
  }

  async frame(): Promise<Frame | null> {
    const entry = this.current;
    if (!entry || entry.page.closed) return null;
    const url = entry.page.url();
    if (entry.dialog) return { url, title: "", shot: null };
    const title = await within(2000, entry.page.title(), () => new Error("no title")).catch(() => "");
    const shot = await within(2000, (async () => {
      const taken = await entry.page.shot({ jpeg: 0.7, width: frameWidth }, `frame-${entry.agent}.jpg`);
      const data = readShot(taken.path);
      return data.length <= frameBytes ? data : null;
    })(), () => new Error("no shot")).catch(() => null);
    return { url, title, shot };
  }

  async screenshot(options: ShotOptions, asker?: Asker): Promise<string> {
    const entry = this.pick(options.page);
    this.refuseDialog(entry);
    const file = this.shotName();
    const clip = options.ref ? await this.ref(options.ref, entry, asker).clip() : undefined;
    return (await this.view(entry, asker).shot({ fullPage: !clip && (options.fullPage ?? false), clip }, file)).path;
  }

  async cdp(_method: string, _params: object = {}, _page?: string): Promise<unknown> {
    throw new ToolError("not_on_webkit", "this Hush runs its pages on WebKit, which has no CDP, so do it in execute with page.evaluate or a locator, " +
      `and to see the network, ${watchInstead}`);
  }

  // With a call, a page the user holds keeps it open until the hand back. Without one, Hush refuses at once.
  async act(call?: Call, planned = this.seen ?? this.current) {
    this.check();
    let back: HandBack | undefined;
    try {
      if (call) back = await this.waitForHandBack(call);
      else await this.control.call("task.act", withRun({ name: this.name }));
    } catch (error) {
      if (error instanceof ControlError && error.code === "paused") {
        throw new ToolError(error.code, error.reason, await this.proof(), await this.drain());
      }
      throw error;
    }
    if (back) throw await this.handedBack(back.page, planned, `${hadIt(back)}, so nothing ran`);
  }

  private async waitForHandBack(call: Call): Promise<HandBack | undefined> {
    // Hush tells of a hand back once, so a call that can't pass it on must not ask.
    if (call.cancelled) throw new Cancelled();
    const asked: Promise<HandBack | undefined> = this.control.call("task.act", withRun({ name: this.name, wait: true, call: call.id }), 0)
      .then(reply => (reply?.handed_back ? reply : undefined));
    let back: HandBack | undefined;
    try {
      back = await call.wait(asked, () => this.unwait(call.id));
    } catch (error) {
      if (error instanceof Cancelled) asked.then(late => late && this.keep(late), () => {});
      throw error;
    }
    if (call.cancelled) {
      if (back) this.keep(back);
      throw new Cancelled();
    }
    back ??= this.owed;
    this.owed = undefined;
    return back;
  }

  private keep(back: HandBack) {
    this.owed = back;
    // Hush has nothing left to refuse a running script with, so this stops it.
    this.handBacks++;
  }

  // Hush takes a call as running from its first task.act until this, so the tool that made it says when it ends.
  ended(call?: Call) {
    if (call) this.unwait(call.id);
  }

  // An older Hush has no task.unwait and ends an ask's wait at its wait_s, so a refusal here means nothing.
  private unwait(id: string) {
    this.control.call("task.unwait", { call: id }).catch(() => {});
  }

  private async handedBack(page: string | undefined, planned: Entry | undefined, head: string): Promise<ToolError> {
    this.handBacks++;
    // The user may have picked another of the task's pages, so the result shows the one they had.
    const had = page ? this.byAgent.get(page) : undefined;
    if (had) this.current = had;
    const proof = await this.proof(), events = await this.drain();
    // A crash closes the page too, and its own event names the page.
    const closed = planned?.page.closed && !events.some(event => event.type === "crashed");
    return new ToolError("handed_back", head + (closed ? `\npage ${planned.id} is gone, the user closed it` : ""), proof, events);
  }

  // An answer reads the page fresh, so only the scripts already running have to stop.
  private gaveBack() {
    this.handBacks++;
    this.owed = undefined;
  }

  // What a script left running can't be told from a later script that uses its page, so once the user had the page that page stays with the script that ended.
  dead(script: Script): boolean {
    return script.stopped === true || (script.over === true && this.userHad(script));
  }

  userHad({ refused, from }: Script): boolean {
    return refused !== undefined || from !== this.handBacks;
  }

  // Once a takeover refuses one of a script's steps, or passes while it makes none, no later step of its code reaches the page, even after the script ended.
  private refuseStopped(asker?: Asker) {
    if (!asker || asker.listener) return;
    const { script } = asker;
    if (script.from !== this.handBacks) script.refused ??= new ControlError("paused", "the user had this page and handed it back, so nothing ran");
    if (script.refused) throw new ToolError(script.refused.code, script.refused.reason);
  }

  // With no waitS the ask waits as long as the user takes, and asking again tells them nothing new.
  private async ask(verb: string, args: Record<string, unknown>, waitS: number | undefined, call?: Call): Promise<any> {
    // Hush answers one ask within 600 s, so a longer wait asks again.
    const seconds = waitS ?? Math.max(1, config.sliceMs / 1000);
    const id = uuid();
    const asks = async () => {
      for (;;) {
        try {
          // Hush always answers by wait_s on a clock that stops while the Mac sleeps, so a timer here would fire first.
          return await this.control.call(verb, { ...args, wait_s: seconds, call: id }, 0);
        } catch (error) {
          const pending = error instanceof ControlError && error.code.endsWith("_pending");
          if (!pending || waitS !== undefined || call?.cancelled) throw error;
        }
      }
    };
    return (call ? call.wait(asks(), () => {}) : asks()).catch(error => {
      // Hush can still hold a call that ended here and would give the user's answer to nobody, so tell it to drop the call.
      this.unwait(id);
      throw error;
    });
  }

  async handoff(message: string, waitS?: number, call?: Call): Promise<{ answer: "done" | "cancelled"; proof: Proof; events: TaskEvent[] }> {
    this.check();
    const reply = await this.ask("task.handoff", { name: this.name, message }, waitS, call).catch(async error => {
      if (error instanceof ControlError && error.code === "handoff_lost") throw new ToolError(error.code, error.reason, undefined, await this.drain());
      throw error;
    });
    this.gaveBack();
    return { answer: reply.answer === "done" ? "done" : "cancelled", proof: await this.proof(), events: await this.drain() };
  }

  async approve(summary: string, ref: string, waitS?: number, call?: Call): Promise<{ answer: "approved" | "rejected"; proof: Proof; events: TaskEvent[] }> {
    this.check();
    // The stage would outline a control on the user's own tab before Hush could refuse, so only the chat that lent it gets that far.
    if (this.started.lent && !["drive", "taken"].includes((await lentInfo(this.control, this.name)).mode)) {
      throw new ToolError("lent_tab", `${this.name} is the user's own tab, so tell the user in chat what to do`);
    }
    const entry = this.pick();
    this.refuseDialog(entry);
    this.note(ref, entry);
    if (!(await this.armed(entry, ref))) {
      const asked = await this.asking(summary);
      // An answered ask has nothing left to stage, and the user's click may have moved the page past the ref.
      if (asked !== "answered") {
        // A task or tab already waiting on this OK would hold the act until the user answers, so only another one asks.
        if (asked !== "waiting") await this.act(call);
        const old = this.staged;
        await this.stage(entry, ref).catch(async error => {
          // Arming takes the old outline off first, so an ask that still waits gets it back.
          if (old && !this.staged && asked === "waiting") await this.stage(old.entry, old.ref).catch(() => {});
          throw error;
        });
      }
    }
    const seq = this.feed.seq;
    let reply: any;
    try {
      reply = await this.ask("task.approve", withRun({ name: this.name, summary }), waitS, call);
    } catch (error) {
      // Hush can still ask the user after this call ends and drops the ask with its outline, so the outline goes only once Hush asks nothing.
      if (!(error instanceof Cancelled) && !(await this.listed().then(task => !!task?.approval, () => true))) await this.unstage();
      // The user can take the page between the act and the ask, so this waits for the hand back like the act would.
      if (error instanceof ControlError && error.code === "paused") await this.act(call, entry);
      if (error instanceof ControlError && (error.code === "paused" || error.code === "approval_lost")) {
        throw new ToolError(error.code, error.reason, await this.proof(), await this.drain());
      }
      // Hush takes Claude as still inside the call until a drain, so a failure drains too.
      if (error instanceof ControlError) throw new ToolError(error.code, error.reason, undefined, await this.drain());
      throw error;
    }
    this.gaveBack();
    await this.unstage();
    if (reply.answer === "approved") await entry.page.settleNavigation(seq);
    return { answer: reply.answer === "approved" ? "approved" : "rejected", proof: await this.proof(), events: await this.drain() };
  }

  // Hush keeps an answer no call heard until Claude reads it, and a repeat of the ask takes it.
  private async asking(summary: string): Promise<"waiting" | "answered" | undefined> {
    const task = await this.listed();
    if (task?.approval === summary.trim()) return "waiting";
    if (task?.answered === summary.trim()) return "answered";
  }

  private async listed(): Promise<{ name: string; approval?: string | null; answered?: string | null } | undefined> {
    return (await this.control.call("task.list")).find((task: { name: string }) => task.name === this.name);
  }

  private async armed(entry: Entry, ref: string): Promise<boolean> {
    if (this.staged?.entry !== entry || this.staged.ref !== ref) return false;
    return (await entry.page.call("stage", { check: true }).catch(() => ({ armed: false }))).armed === true;
  }

  // Hush's stage world holds the only handler that reports approved, so the page and the agent's code can't post one.
  private async stage(entry: Entry, ref: string) {
    const locator = this.ref(ref, entry);
    const missing = async (why: string) => new ToolError("bad_ref", `${ref} ${why}, so take a new snapshot and pass the ref of the control the user should click`,
      await this.proof(), await this.drain());
    const unlessHeld = <T>(answer: T) => (error: unknown): T => {
      if (error instanceof ToolError && error.code === "task_held") throw error;
      return answer;
    };
    const visible = await locator.isVisible().catch(unlessHeld(false));
    if (!visible) throw await missing(`isn't a visible control on ${entry.id}`);
    // Off before the mark, since taking an outline off the same control would take the new mark with it.
    await this.unstage();
    await locator.scrollIntoViewIfNeeded({ timeout: 3000 }).catch(() => {});
    const mark = uuid();
    const marked = await locator.mark(mark).catch(unlessHeld(null));
    if (!marked) throw await missing(`is gone from ${entry.id}`);
    const unmarked = async (why: string) => {
      await locator.mark(null).catch(() => {});
      return missing(why);
    };
    // A frame can go the moment its control is marked, before anything in it could say so, so Hush asks WebKit whether it still exists.
    const went = async () => marked.frame !== null
      && (await entry.page.call("stage", { gone: true, frame: marked.frame }).catch(error => ({ gone: closedPage(error) }))).gone === true
      && new ToolError("approval_lost", stageLost, await this.proof(), await this.drain());
    if (!(await this.shows(entry, locator, marked.frame))) {
      throw (await went()) || await unmarked(`sits in a part of its frame that ${entry.id} doesn't show, so the user can't click it`);
    }
    // Hush keeps the pill it lays over a lent tab off this box.
    const box = await locator.boundingBox().catch(() => null);
    const { armed, lost } = await entry.page.call("stage", { mark, frame: marked.frame ?? undefined, box: box ?? undefined })
      .catch(error => { if (closedPage(error)) return { armed: false, lost: true }; throw error; });
    if (lost) throw new ToolError("approval_lost", stageLost, await this.proof(), await this.drain());
    if (!armed) {
      // Only the agent's ref can tell a control the arm can't reach from one that left, so its undo decides the answer.
      const held = await locator.mark(null).catch(() => null);
      throw (await went()) || (!held && new ToolError("approval_lost", stageLost, await this.proof(), await this.drain()))
        || await missing("sits where approve can't outline it");
    }
    this.staged = { entry, ref };
  }

  // The user can only click what the page shows, and a frame can hold its control outside the part its page shows.
  private async shows(entry: Entry, locator: Locator, frame: string | null): Promise<boolean> {
    if (!frame) return true;
    await entry.page.revealFrame(frame).catch(() => {});
    const box = await locator.boundingBox().catch(() => null);
    if (!box) return false;
    const view = await entry.page.hush(null, "return { w: innerWidth, h: innerHeight }");
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    return x >= 0 && y >= 0 && x <= view.w && y <= view.h;
  }

  private async unstage() {
    const stage = this.staged;
    this.staged = undefined;
    if (!stage || stage.entry.page.closed) return;
    await stage.entry.page.call("stage", { off: true }).catch(() => {});
  }

  async drain(): Promise<TaskEvent[]> {
    const held: any[] = await this.control.call("task.events", { name: this.name, settle_ms: 5000 })
      .then((reply: any) => reply.events ?? [], () => []);
    for (const event of held) this.fromHush(event);
    if (held.some(event => ["approval_done", "approval_rejected", "approval_lost"].includes(event.type))) await this.unstage();
    const events: TaskEvent[] = this.dropped ? [{ type: "dropped", count: this.dropped }, ...this.queue] : this.queue;
    this.queue = [];
    this.dropped = 0;
    const holding = [...this.byId.values()].flatMap(({ id, page }) => page.holding.map((button): TaskEvent => ({ type: "holding", page: id, button })));
    return [...events, ...holding];
  }

  private fromHush(event: any) {
    const text = (value: unknown) => clip(String(value ?? ""), textCap);
    switch (event.type) {
      case "blocked":
        return this.push({ type: "blocked", url: text(event.url) });
      case "owned":
        return this.push({ type: "owned", host: text(event.host), space: text(event.space) });
      case "crashed": {
        const url = String(event.url ?? "");
        const page = this.closedAt.get(url);
        // The page's close came first and says less, so the crash takes its place.
        if (page) this.queue = this.queue.filter(e => !(e.type === "closed" && e.page === page));
        return this.push({ type: "crashed", ...(page ? { page } : {}), url: text(url),
          reason: event.reason === "out_of_memory" ? "out_of_memory" : "crashed" });
      }
      case "refused":
        return this.push({ type: "refused", kind: event.kind, ...(event.detail ? { detail: text(event.detail) } : {}),
          ...(event.origin ? { origin: text(event.origin) } : {}) });
      case "download":
        return this.push({ type: "download", state: event.state, url: text(event.url), path: String(event.path ?? ""),
          ...(event.reason ? { reason: String(event.reason) } : {}) });
      case "paused":
        return this.push({ type: "paused", reason: text(event.reason) });
      case "resumed":
        return this.push({ type: "resumed" });
      case "handoff_done":
      case "handoff_cancelled":
      case "handoff_lost":
        return this.push({ type: "handoff", answer: event.type === "handoff_done" ? "done" : event.type === "handoff_lost" ? "lost" : "cancelled" });
      case "approval_done":
      case "approval_rejected":
      case "approval_lost":
        return this.push({ type: "approval", answer: event.type === "approval_done" ? "approved" : event.type === "approval_lost" ? "lost" : "rejected" });
      case "dialog_timeout": {
        const kind = String(event.kind).toLowerCase();
        const page = this.timedOut.shift();
        return this.push({ type: "dialog_timeout", ...(page ? { page } : {}), kind, message: text(event.message) });
      }
    }
  }

  // Every pushed line for this task lands here, and its effects come before any wait hears it.
  private heard(line: Record<string, any>) {
    const entry = typeof line.page === "string" ? this.byAgent.get(line.page) : undefined;
    // A lent tab is the user's, so the session never adopts a tab it opens and its dialogs stay with the user.
    if (this.started.lent && (line.type === "page" || line.type === "dialog")) return;
    switch (line.type) {
      case "page":
        this.track(line.page, true, !this.current || ![...this.opening].some(({ script }) => script?.stopped));
        break;
      case "closed":
        if (entry) this.forget(entry);
        break;
      case "nav":
        if (!entry) break;
        entry.page.heard(line as WkEvent);
        if (line.phase === "commit" && entry !== this.current) this.push({ type: "navigated", page: entry.id, url: clip(String(line.url ?? ""), textCap) });
        break;
      case "url":
        entry?.page.heard(line as WkEvent);
        break;
      case "dialog":
        if (entry) this.held(entry, line);
        break;
      case "dialog_closed":
        if (entry?.dialog) {
          entry.dialog = undefined;
          this.pace();
          if (line.timeout) this.timedOut.push(entry.id);
        }
        break;
      case "console":
        // The page can post to its own world's handler, so only error levels count and the text stays a console line.
        if (entry && line.world === "page" && line.level === "error") {
          this.push({ type: "console", page: entry.id, text: clip(String(line.text ?? ""), textCap) });
        }
        break;
      case "pageerror":
        if (entry && line.world === "hush") this.push({ type: "pageerror", page: entry.id, text: clip(String(line.message ?? ""), textCap) });
        break;
      case "request":
      case "response":
      case "requestfinished":
      case "requestfailed":
        // A page loads hundreds of these and no wait reads them from the feed, so they skip it and leave room for the lines waits need.
        entry?.page.network.heard(line);
        return;
    }
    this.feed.push(line);
  }

  private track(agent: string, announce: boolean, current = announce): Entry {
    const known = this.byAgent.get(agent);
    if (known) return known;
    const page = new Page(this, agent, "about:blank");
    // A page that opened mid-load already has an address, which the next report only repeats.
    const seeded = page.call("state").then(state => { if (state?.url && page.address === "about:blank") page.address = state.url; }, () => {});
    const entry: Entry = { id: `p${this.pageCount++}`, agent, page, seeded };
    entry.page.defaultTimeout = this.defaultTimeout;
    entry.page.navigationTimeout = this.navigationTimeout;
    this.byAgent.set(agent, entry);
    this.byId.set(entry.id, entry);
    if (current) this.current = entry;
    if (announce) this.push({ type: "page", page: entry.id });
    return entry;
  }

  private forget(entry: Entry) {
    entry.page.heard({ type: "closed", seq: 0 });
    this.byAgent.delete(entry.agent);
    this.byId.delete(entry.id);
    this.pace();
    this.closedAt.set(entry.page.url(), entry.id);
    if (this.closedAt.size > 20) this.closedAt.delete(this.closedAt.keys().next().value!);
    this.push({ type: "closed", page: entry.id });
    if (this.current === entry) this.current = [...this.byId.values()].at(-1);
    if (this.staged?.entry === entry) this.staged = undefined;
  }

  // The agent's own handler gets the first try, as with Playwright's, and a dialog it leaves waits for the dialog tool.
  private held(entry: Entry, line: Record<string, any>) {
    const kind = String(line.kind ?? "alert");
    const message = String(line.message ?? "");
    let answered: "accepted" | "dismissed" | undefined;
    const dialog = new WkDialog(entry.page, kind, message, String(line.default ?? ""), how => { answered ??= how; });
    const event = { type: "dialog" as const, page: entry.id, kind, message: clip(message, textCap),
      ...(kind === "prompt" ? { default: clip(String(line.default ?? ""), textCap) } : {}) };
    entry.page.emit("dialog", dialog);
    setTimeout(() => {
      if (answered) return this.push({ ...event, answered });
      entry.dialog = { dialog, kind, message };
      this.pace();
      this.push(event);
      for (const waiter of [...this.dialogWaiters]) waiter(entry);
    }, 0);
  }

  // The user or another session can end the task between two calls, and nothing tells this one.
  async live(): Promise<boolean> {
    return this.control.call("task.pages", { name: this.name })
      .then(() => true, error => !(error instanceof ControlError && ["task_closed", "unknown_task"].includes(error.code)));
  }

  async detach() {
    this.gone = true;
    this.stop();
    this.unclose();
  }

  setTimeouts(timeout?: number, navigation?: number) {
    if (timeout !== undefined) this.defaultTimeout = timeout;
    if (navigation !== undefined) this.navigationTimeout = navigation;
    for (const entry of this.byId.values()) {
      if (timeout !== undefined) entry.page.defaultTimeout = timeout;
      if (navigation !== undefined) entry.page.navigationTimeout = navigation;
    }
  }

  allPages(asker?: Asker): Page[] {
    return [...this.byId.values()].map(entry => this.view(entry, asker));
  }

  use(id: string, asker: Asker): Page {
    const entry = this.pick(id);
    if (!asker.script.stopped) this.current = entry;
    return this.view(entry, asker);
  }

  ref(id: string, entry = this.pick(), asker?: Asker): Locator {
    const want = this.replayRefs?.[id];
    if (!want) {
      this.note(id, entry, asker);
      return this.view(entry, asker).locator(`aria-ref=${id}`);
    }
    const found = entry.snapshot ? findRef(entry.snapshot, want) : null;
    if (!found) throw new ToolError("ref_gone", `the ${want.role}${want.name ? ` "${want.name}"` : ""} is gone`);
    return this.view(entry, asker).locator(`aria-ref=${found}`);
  }

  private note(id: string, entry: Entry, asker?: Asker) {
    if (this.notes && !asker?.script.stopped && !this.notes.has(id)) this.notes.set(id, entry.snapshot ? describeRef(entry.snapshot, id) : null);
  }

  private pick(id?: string): Entry {
    this.check();
    const entry = id ? this.byId.get(id) : this.current;
    if (entry) return entry;
    if (!id) throw new ToolError("no_page", `task ${this.name} has no open page, so open one with context.newPage()`);
    const known = [...this.byId.keys()].join(", ") || "none";
    throw new ToolError("unknown_page", `task ${this.name} has no page ${id}, its pages are ${known}`);
  }

  private check() {
    if (this.gone && this.started.lent) throw new ToolError("unknown_task", `${this.name} went back to the user, so check task_list for lent tabs`);
    if (this.slept) throw new ToolError("hush_gone", `task ${this.name} went to sleep after sitting idle, so call task_start again to wake it with its pages`);
    if (this.gone) throw new ToolError("hush_gone", `task ${this.name} lost its connection to Hush, so call task_start again`);
  }

  private refuseDialog(entry: Entry) {
    if (entry.dialog) throw new ToolError("dialog_open", `${entry.id} has a ${entry.dialog.kind} open, so answer it with the dialog tool first`);
  }

  private push(event: TaskEvent) {
    if (this.queue.length >= eventCap) {
      this.queue.shift();
      this.dropped++;
    }
    this.queue.push(event);
  }

  log(entry: Record<string, unknown>) {
    this.control.call("task.log", { name: this.name, entry }).catch(() => {});
  }

  missed(page: string, at: { x: number; y: number }, through: boolean) {
    const entry = this.byAgent.get(page);
    if (entry) this.push({ type: "missed", page: entry.id, x: Math.round(at.x), y: Math.round(at.y), through });
  }
}

// The task as one script holds it. Its pages, locators and listeners all carry one of these, so a stop finds the script however its code came to run.
class ScriptWire implements Wire {
  private inner?: ScriptWire;
  constructor(private readonly session: WebKitSession, private script: Script, private readonly listener = false, readonly outside?: ScriptWire) {}

  get within(): ScriptWire | undefined { return this.outside ? undefined : this.inner ??= new ScriptWire(this.session, this.script, this.listener, this); }

  async counted<T>(call: () => Promise<T>): Promise<T> {
    const { script } = this.asker();
    script.open++;
    try {
      return await call();
    } finally {
      script.open--;
    }
  }

  get ear(): ScriptWire | undefined {
    const { hearing } = this.session;
    return this.listener || this.outside || !hearing ? undefined : hearing.ear ??= new ScriptWire(this.session, hearing, true);
  }

  private asker(): Asker {
    if (this.outside) return this.outside.asker();
    const { hearing } = this.session;
    if (this.listener) return { script: this.script, listener: true };
    if (hearing) return { script: hearing, listener: true };
    // The page of a script that ended goes to the one that runs now, so that one's stop reaches it too.
    if (this.script.over && !this.session.dead(this.script)) this.script = this.session.newest() ?? this.script;
    return { script: this.script, listener: false };
  }

  get feed() { return this.session.feed; }
  get tasksRoot() { return this.session.tasksRoot; }
  get defaultTimeout() { return this.session.defaultTimeout; }
  get stopped() {
    const { script, listener } = this.asker();
    return listener ? script.stopped === true : this.session.dead(script);
  }

  bind<T>(listener: (value: T) => void): (value: T) => void {
    const { session } = this, { script } = this.asker();
    // What a listener's wait hands back can be kept past the event, so it goes out on the script's own wire.
    const wire = this.listener ? script.wire : this.outside ?? this;
    const bound = (value: T) => {
      if (script.stopped) return;
      const own = value instanceof Page || value instanceof WkDialog ? value.as(wire) as T : value;
      const outer = session.hearing;
      session.hearing = script;
      session.touch();
      try {
        listener(own);
      } finally {
        session.hearing = outer;
      }
    };
    script.bound.add(bound);
    return bound;
  }

  // The script that asks can be another task's, so any that runs counts.
  refusal(page?: string) {
    if (!live.size) return undefined;
    const { script } = this.asker();
    if (script.refused?.code === "task_closed") return new ToolError(script.refused.code, script.refused.reason);
    const kept = page ? "page" : "context";
    let why = this.session.started.lent ? `a lent tab's ${kept} works in one step only` : `code that was stopped kept this ${kept}`;
    if (this.session.userHad(script)) why = page ? "the user had this page since the code that kept it ran" : "the user had this task's pages since the code that kept this context ran";
    return new ToolError("page_stopped", `${why}, so ${page ? `take it again with ${this.session.handle(page)}` : "use this script's own"}`);
  }

  async call(page: string, verb: string, args?: Record<string, unknown>, ms?: number): Promise<any> {
    return await this.session.call(page, verb, args, ms, this.asker());
  }
  context() { return this.asker().script.context; }
  newPage() { return this.session.newPage(this.asker()); }
  nextPage(after: number, ms: number) { return this.session.nextPage(after, ms, this.asker()); }
  dialogFor(page: Page) { return this.session.dialogFor(page); }
  log(entry: Record<string, unknown>) { this.session.log(entry); }
  missed(page: string, at: { x: number; y: number }, through: boolean) { this.session.missed(page, at, through); }

  pages() { return this.session.pages(); }
  allPages() { return this.session.allPages(this.asker()); }
  use(id: string) { return this.session.use(id, this.asker()); }
  ref(id: string) { return this.session.ref(id, undefined, this.asker()); }
  snapshot(options: { full?: boolean }) { return this.session.snapshot(options, this.asker()); }
  screenshot(options: ShotOptions) { return this.session.screenshot(options, this.asker()); }
  cdp(method: string, params?: object) { return this.session.cdp(method, params); }
  setTimeouts(timeout?: number, navigation?: number) { if (!this.stopped) this.session.setTimeouts(timeout, navigation); }
}

// The parts of Playwright's BrowserContext that execute code reaches for.
class Context {
  readonly proxy: Context;
  constructor(private readonly session: ScriptWire) {
    this.proxy = strict<Context>(this, "context", {}, method => refused(session, undefined, method) ?? method);
  }
  pages() { return this.session.allPages(); }
  newPage() { return this.session.newPage(); }
  setDefaultTimeout(ms: number) { this.session.setTimeouts(ms); }
  setDefaultNavigationTimeout(ms: number) { this.session.setTimeouts(undefined, ms); }
  route(): never { throw noRouting("context.route"); }
  unroute(): never { throw noRouting("context.unroute"); }
  unrouteAll(): never { throw noRouting("context.unrouteAll"); }
  routeFromHAR(): never { throw noRouting("context.routeFromHAR"); }
  routeWebSocket(): never { throw noRouting("context.routeWebSocket"); }
  setExtraHTTPHeaders(): never { throw noRouting("context.setExtraHTTPHeaders"); }
  setOffline(): never { throw noRouting("context.setOffline"); }
  async waitForEvent(name: string, options: { timeout?: number } = {}) {
    if (name !== "page") throw new MissingError(`context.waitForEvent("${name}") isn't available in Hush's WebKit engine`);
    return await settled(this.session, this.session.nextPage(this.session.feed.seq, options.timeout ?? this.session.defaultTimeout));
  }
  on(name: string): never {
    if (["request", "response", "requestfinished", "requestfailed"].includes(name)) {
      throw new MissingError(`context.on("${name}") isn't available in Hush's WebKit engine, so listen on each page with page.on("${name}")`);
    }
    throw new MissingError(`context.on("${name}") isn't available in Hush's WebKit engine, so read the page events in each result or use context.waitForEvent("page")`);
  }
}

// A page that closed answers unknown_page or no_page, so a stage that fails that way lost its control with the page.
function closedPage(error: unknown): boolean {
  return error instanceof Error && /^(unknown_page|no_page): /.test(error.message);
}

async function lentInfo(control: ControlClient, name: string): Promise<{ space: string; mode: string; page?: string | null }> {
  try {
    return await control.call("task.lent", withRun({ name }));
  } catch (error) {
    if (error instanceof ControlError) throw new ToolError(error.code, error.reason);
    throw error;
  }
}

async function capture(page: Page): Promise<string> {
  const take = () => within(6000, page.ariaSnapshot({ mode: "ai" }), () => new Error("the snapshot took over 6 s"));
  try {
    return await take();
  } catch (error) {
    // A navigation that lands mid-snapshot takes the document away, so wait for the new one once.
    if (/dialog_open/.test(String(error)) || error instanceof ToolError) throw error;
    await page.waitForLoadState("load", { timeout: 5000 }).catch(() => {});
    return take();
  }
}
