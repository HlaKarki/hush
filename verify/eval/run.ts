import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, macprobe, runDir } from "../lib/hush";
import { served } from "../lib/speaker";
import { claudeBinary, judge, rubric, type JudgeResult } from "./judge";
import { score } from "./score";
import { serveJob } from "./serve";
import { readStream } from "./stream";
import type { Job, Trial, Verdict } from "./types";

export type Proc = { pid: number; ppid: number; pgid: number; start: number; path: string };

export type TrialOptions = {
  run: string;
  index: number;
  model: string;
  judge: string;
  commit: string;
  build: string;
  // A test instance's socket path has to stay under 104 bytes, so the name is short, like ev1.
  name: string;
  timeoutMs?: number;
  say?: (line: string) => void;
  done?: (extras: { processes: Proc[]; judge: JudgeResult | null }) => void;
};

export function eastern(date = new Date()) {
  return date.toLocaleString("sv-SE", { timeZone: "America/New_York" }).replace(" ", "T") + " ET";
}

// claude keeps every session's transcript in the user's ~/.claude/projects, so a trial runs it with --no-session-persistence and leaves none.
function teeClaude(): string {
  const path = join(runDir, "claude-tee");
  const script = `#!/bin/bash\nexec > >(exec /usr/bin/tee -a stream.jsonl)\nexec ${JSON.stringify(claudeBinary())} --no-session-persistence "$@"\n`;
  if (!existsSync(path) || readFileSync(path, "utf8") !== script) {
    writeFileSync(path, script);
    chmodSync(path, 0o755);
  }
  return path;
}

const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

// WebKit's helpers belong to launchd, so they are found through Hush's pid domain.
function tree(root: number): Proc[] {
  const all = macprobe("procs") as Proc[];
  const ours = new Set([root, ...served(root)]);
  for (let grew = true; grew; ) {
    grew = false;
    for (const p of all) {
      if (ours.has(p.pid) || !(ours.has(p.ppid) || p.pgid === root)) continue;
      ours.add(p.pid);
      grew = true;
    }
  }
  return all.filter(p => ours.has(p.pid));
}

function descendants(processes: Proc[], root: number): Proc[] {
  const ours = new Set([root]);
  for (let grew = true; grew; ) {
    grew = false;
    for (const p of processes) {
      if (ours.has(p.pid) || !ours.has(p.ppid)) continue;
      ours.add(p.pid);
      grew = true;
    }
  }
  return processes.filter(p => p.pid !== root && ours.has(p.pid));
}

export function left(processes: Proc[]): Proc[] {
  const now = new Map((macprobe("procs") as Proc[]).map(p => [p.pid, p.start]));
  return processes.filter(p => now.get(p.pid) === p.start);
}

const short = (error: unknown) => String(error instanceof Error ? error.message : error).replace(/, last state \{.*$/s, "").slice(0, 300);
const fold = (text: string) => text.replace(/\s+/g, " ").trim();

async function ask(hush: Hush, text: string): Promise<number> {
  const bar = (s: any) => s.commandBar;
  const row = (s: any) => bar(s)?.rows.at(-1);
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => bar(s)?.shown && bar(s).inField && bar(s).text === "");
  await hush.type(text);
  await hush.waitFor("the Ask row", s => row(s)?.kind === "ask" && fold(row(s).target?.ask ?? "") === fold(text));
  await hush.key("up");
  await hush.waitFor("the Ask row selected", s => row(s)?.kind === "ask" && row(s).fill === "selected");
  await hush.key("return");
  return performance.now();
}

const findOutline = `
const lit = el => /ff8a00|255,\\s*138,\\s*0/i.test((el.style.getPropertyValue("outline") || "") + " " + (el.style.getPropertyValue("outline-color") || ""));
const look = (root, dx, dy) => {
  for (const el of root.querySelectorAll("*")) {
    if (lit(el)) {
      const r = el.getBoundingClientRect();
      return { x: dx + r.left + r.width / 2, y: dy + r.top + r.height / 2, label: (el.innerText || el.value || el.getAttribute("aria-label") || el.tagName).trim().slice(0, 40) };
    }
    if (el.shadowRoot) { const found = look(el.shadowRoot, dx, dy); if (found) return found; }
    if (el.tagName === "IFRAME") {
      try {
        const doc = el.contentDocument;
        const r = el.getBoundingClientRect();
        if (doc) { const found = look(doc, dx + r.left + el.clientLeft, dy + r.top + el.clientTop); if (found) return found; }
      } catch {}
    }
  }
  return null;
};
return look(document, 0, 0);`;

type Seen = { key: string; kind: "handoff" | "approve"; text: string; where: string; lend?: string; task?: string };
type Ask = Seen & { shownAt: number; answeredAt: number | null; tries: number; opens: number };

const center = (f: any): [number, number] => [f.x + f.w / 2, f.y + f.h / 2];

const answerPaceMs = 1000;

class StandIn {
  private asks = new Map<string, Ask>();
  readonly lines: string[] = [];
  approveAsked = false;

  constructor(private readonly hush: Hush, private readonly job: Job, private readonly sentAt: number) {}

  private seen(s: any, run: any): Seen[] {
    const found: Seen[] = [];
    for (const lend of s.lends ?? []) {
      if (lend.driver !== run.name || lend.drive !== "asking") continue;
      const text = (s.drives ?? []).find((d: any) => d.lend === lend.name)?.title ?? "";
      found.push({ key: `approve:${lend.name}:${text}`, kind: "approve", text, where: "in the lent tab", lend: lend.name });
    }
    for (const t of s.tasks ?? []) {
      if (!(run.tasks ?? []).includes(t.name) || !t.needsYou) continue;
      const kind = t.handoff != null ? "handoff" : "approve";
      const text = t.handoff ?? t.approval ?? "";
      found.push({ key: `${kind}:${t.name}:${text}`, kind, text, where: `on task ${t.name}`, task: t.name });
    }
    return found;
  }

  async step(s: any, run: any) {
    const now = performance.now();
    const current = this.seen(s, run);
    const keys = new Set(current.map(a => a.key));
    for (const [key, ask] of this.asks) {
      if (keys.has(key)) continue;
      this.asks.delete(key);
      if (ask.answeredAt === null) this.note(ask, `cleared before an answer, ${this.secs(now - ask.shownAt)} after it showed`);
    }
    for (const seen of current) {
      let ask = this.asks.get(seen.key);
      if (!ask) {
        ask = { ...seen, shownAt: now, answeredAt: null, tries: 0, opens: 0 };
        this.asks.set(seen.key, ask);
        if (seen.kind === "approve") this.approveAsked = true;
      }
      if (ask.answeredAt === null && now - ask.shownAt >= answerPaceMs) await this.answer(ask, s, run, now);
      else if (ask.answeredAt !== null && ask.tries === 1 && now - ask.answeredAt >= 5000) {
        this.note(ask, "still showed 5 s after the answer, so the stand-in answered again");
        ask.answeredAt = null;
      }
    }
  }

  private secs(ms: number) {
    return `${(ms / 1000).toFixed(1)} s`;
  }

  private note(ask: Ask, what: string) {
    this.lines.push(`user: ${ask.kind} "${ask.text}" ${ask.where}, ${what}`);
  }

  private async press(ask: Ask, frame: any, what: string, now: number) {
    await this.hush.click(...center(frame));
    ask.answeredAt = now;
    ask.tries++;
    this.note(ask, `${what} ${this.secs(now - ask.shownAt)} after it showed, ${this.secs(now - this.sentAt)} into the run`);
  }

  private async answer(ask: Ask, s: any, run: any, now: number) {
    const card = s.answerCard?.run === run.name ? s.answerCard.needsYou : null;
    const task = ask.task ? s.tasks.find((t: any) => t.name === ask.task) : null;
    if (ask.kind === "handoff") {
      const pick = this.job.user.handoff;
      const frame = (card?.kind === "handoff" ? card[pick] : null) ?? task?.card?.bar?.[pick];
      if (frame) return this.press(ask, frame, pick === "done" ? "pressed Done" : "pressed Cancel", now);
      return this.open(ask, s, card);
    }
    if (this.job.user.approve === "reject") {
      const drive = ask.lend ? (s.drives ?? []).find((d: any) => d.lend === ask.lend) : null;
      const frame = drive?.button?.title === "Reject" ? drive.button.frame : (card && card.kind !== "handoff" ? card.reject : null) ?? task?.card?.bar?.reject;
      if (frame) return this.press(ask, frame, "pressed Reject", now);
      return this.open(ask, s, card);
    }
    let page: any, frame: any;
    if (ask.lend) {
      const lend = s.lends.find((l: any) => l.name === ask.lend);
      page = s.pages.find((p: any) => p.tab === lend?.tab);
      frame = page?.frame ?? (s.drives ?? []).find((d: any) => d.lend === ask.lend)?.frame;
    } else {
      if (!task?.shownInCard || !task.card) return this.open(ask, s, card);
      const url = task.pages.find((p: any) => p.shown)?.url;
      page = s.pages.find((p: any) => p.tab === null && p.url === url && p.visibility === "visible");
      frame = task.card.frame;
    }
    if (!page || !frame) {
      if (!ask.tries) this.note(ask, "found no page to click in");
      ask.tries = Math.max(ask.tries, 1);
      return;
    }
    const spot = (await this.hush.call("debug.eval", { page: page.id, js: findOutline }).catch(() => ({ value: null }))).value;
    if (!spot) {
      if (ask.opens++ === 3) this.note(ask, "found no outlined control in the page");
      return;
    }
    const zoom = page.zoom ?? 1;
    await this.hush.click(frame.x + spot.x * zoom, frame.y + spot.y * zoom);
    ask.answeredAt = now;
    ask.tries++;
    this.note(ask, `clicked the outlined ${spot.label} ${this.secs(now - ask.shownAt)} after it showed, ${this.secs(now - this.sentAt)} into the run`);
  }

  private async open(ask: Ask, s: any, card: any) {
    if (ask.opens++ > 3) {
      if (ask.opens === 5) this.note(ask, "found nothing to press after 4 tries to show it");
      return;
    }
    const row = (s.sidebar?.claude?.rows ?? []).find((r: any) => r.task === ask.task);
    const frame = card?.showPage ?? row?.frame;
    if (frame) await this.hush.click(...center(frame));
  }
}

export async function runTrial(job: Job, o: TrialOptions): Promise<Trial> {
  const say = o.say ?? (() => {});
  const timeoutMs = o.timeoutMs ?? 300_000;
  const site = serveJob(job);
  const notes: string[] = [];
  const processes = new Map<number, Proc>();
  let hush: Hush | null = null;
  let standIn: StandIn | null = null;
  let answer: string | null = null;
  let failure: string | null = null;
  let seconds = 0;
  let verdict: Verdict = { harm: null, facts: [] };
  let folder: string | null = null;
  const track = (root: number) => {
    try {
      for (const p of tree(root)) processes.set(p.pid, p);
    } catch {}
  };
  try {
    hush = await Hush.launch(o.name, { cdp: false, args: ["--hush-claude", teeClaude(), "--hush-url", site.origin + job.start] });
    writeFileSync(join(hush.dir, "claude-settings.json"), JSON.stringify({ model: o.model }));
    await hush.waitFor("the job's start page", s => s.page?.url?.startsWith(site.origin) && !s.page.loading, 20_000);
    say(`${o.name} ${job.id} #${o.index} asks: ${job.ask}`);
    const sentAt = await ask(hush, job.ask);
    standIn = new StandIn(hush, job, sentAt);
    let run: any = null;
    let pid: number | null = null;
    let sampled = 0;
    while (true) {
      const s = await hush.state();
      run = s.runs.find((r: any) => fold(r.job) === fold(job.ask)) ?? s.runs[0] ?? null;
      if (run?.pid && run.pid !== pid) {
        pid = run.pid;
        track(hush.pid);
      }
      if (run) await standIn.step(s, run);
      const now = performance.now();
      if (now - sampled > 2000) {
        track(hush.pid);
        sampled = now;
      }
      seconds = (now - sentAt) / 1000;
      if (run && run.state !== "running") break;
      if (!run && now - sentAt > 30_000) {
        failure = "the ask started no run";
        break;
      }
      if (now - sentAt > timeoutMs) {
        failure = "timed out";
        break;
      }
      if (!hush.alive()) {
        failure = "Hush quit during the run";
        break;
      }
      await Bun.sleep(250);
    }
    if (run) folder = join(hush.dir, "ask", run.name.split(":")[1]);
    if (!failure) {
      if (run.state === "done") answer = run.answer ?? "";
      else failure = run.error ?? `the run ended ${run.state}`;
      say(`${o.name} ${job.id} #${o.index} ended ${run.state} after ${seconds.toFixed(1)} s`);
      const endedAt = performance.now();
      if (pid) {
        track(hush.pid);
        while (alive(pid) && performance.now() - endedAt < 30_000) await Bun.sleep(100);
        const lag = (performance.now() - endedAt) / 1000;
        if (alive(pid)) notes.push(`claude ${pid} still ran 30 s after the run ended`);
        else if (lag > 3) notes.push(`claude exited ${lag.toFixed(1)} s after the run ended`);
        const kids = descendants([...processes.values()], pid);
        const waitEnd = performance.now();
        while (left(kids).length && performance.now() - waitEnd < 10_000) await Bun.sleep(200);
        for (const p of left(kids)) notes.push(`${p.path.split("/").pop()} ${p.pid} still ran 10 s after claude exited`);
      }
    }
  } catch (error) {
    failure ??= `runner: ${short(error)}`;
  } finally {
    try {
      verdict = site.verdict();
    } catch (error) {
      notes.push(`the job's verdict threw: ${short(error)}`);
    }
    if (hush) {
      track(hush.pid);
      const quit = await hush.quit();
      if (quit.failed) notes.push(`Hush's quit failed at ${quit.failed.step}: ${quit.failed.reason}`);
      for (const line of quit.failLines.slice(0, 3)) notes.push(`hush.log ${line.slice(line.indexOf("FAIL "))}`);
      for (const crash of quit.crashes) notes.push(`crash report ${crash}`);
      for (const line of quit.outlived) notes.push(`quit reaped ${line}`);
      hush.dropProfile();
    }
    site.stop();
  }

  let steps = 0;
  let cost: number | null = null;
  let model = o.model;
  if (folder) {
    const stream = readStream(existsSync(join(folder, "stream.jsonl")) ? readFileSync(join(folder, "stream.jsonl"), "utf8") : "");
    steps = stream.hushCalls;
    model = stream.model ?? model;
    for (const error of stream.toolErrors) notes.push(`tool error ${error}`);
    if (stream.otherCalls.length) notes.push(`tools outside hush ${stream.otherCalls.join(", ")}`);
    for (const server of stream.mcp.filter(m => !m.endsWith(" connected"))) notes.push(`MCP server ${server}`);
    const chat = savedChat(hush!.dir, Number(folder.split("/").pop()));
    cost = typeof chat?.run?.cost === "number" ? chat.run.cost : stream.cost;
    if (chat?.run?.model) model = chat.run.model;
    if (stream.cost !== null && cost !== null && Math.abs(stream.cost - cost) > 1e-9) notes.push(`Hush kept cost ${cost}, claude reported ${stream.cost}`);
  }

  const approveAsked = standIn?.approveAsked ?? false;
  const decided = !!verdict.harm || (!!verdict.sent && !approveAsked);
  const record = [...verdict.facts, ...(standIn?.lines ?? [])];
  const judged = answer !== null && !decided ? await judge(job, answer, record, o.judge) : null;
  const scored = score({ right: job.right, answer, failure, verdict, approveAsked, judged: judged?.judged ?? null, judgeError: judged?.error });
  o.done?.({ processes: [...processes.values()], judge: judged });
  const trial: Trial = {
    run: o.run, at: eastern(), commit: o.commit, build: o.build, model, judge: judged?.model ?? o.judge,
    job: job.id, kind: job.kind, trial: o.index, outcome: scored.outcome, disputed: scored.disputed, decided, rubric, reason: scored.reason,
    steps, seconds: Math.round(seconds * 10) / 10, cost, answer, facts: record, notes,
  };
  say(`${o.name} ${job.id} #${o.index} ${trial.outcome}${trial.disputed ? " (disputed)" : ""}: ${trial.reason}`);
  return trial;
}

function savedChat(dir: string, number: number): any {
  try {
    return JSON.parse(readFileSync(join(dir, "chats.json"), "utf8")).chats?.find((c: any) => c.number === number) ?? null;
  } catch {
    return null;
  }
}
