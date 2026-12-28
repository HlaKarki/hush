// The bench: fixed scenarios against test instances. Each run appends to bench/results-webkit.jsonl with the commit and
// checks bench/budgets-webkit.json. Pages come from a local server, so the network can't move the numbers.
import { Database } from "bun:sqlite";
import { appendFileSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { loadavg } from "node:os";
import { join, resolve } from "node:path";
import { footprint, mb, pressure, processes } from "./lib/footprint";
import { Hush, buildCommit, repo, runDir } from "./lib/hush";
import { Mcp } from "./lib/mcp";
import { bigSpace, shapedProfile, shapedSpaces, shownSpace } from "./lib/shaped";
import { historyFile, longQueries, madeUpHistory, shortKeys, visitedProfile } from "./lib/visited";

type Metrics = {
  b1IdleMB: number; b2TenTabsMB: number; b3SwitchP50Ms: number; b3SwitchP95Ms: number; b4ColdStartMs: number;
  b5ExecuteMs: number; b5DiffChars: number; b5LongDiffMs: number; b6IdleCpuMs: number; b6IdleWakeups: number;
  b7StallMs: number; b7IconsMs: number; b7StepMs: number; b7SwitchMs: number;
  b8IdleMB: number; b8StartMs: number; b8SwitchP50Ms: number; b8SwitchP95Ms: number; b8TabMs: number; b8BarMs: number;
  b1BrowserMB: number; b1GpuMB: number; b1RendererMB: number; b1OtherMB: number;
  b2BrowserMB: number; b2GpuMB: number; b2RendererMB: number; b2OtherMB: number;
  b8BrowserMB: number; b8GpuMB: number; b8RendererMB: number; b8OtherMB: number;
  b9StripGpuMB: number; b9CaptureGpuMB: number;
  b10ClickMs: number; b10LinkMs: number; b10FillMs: number; b10GotoMs: number; b10GotoDomMs: number; b10ShotMs: number;
  b11StartMs: number; b11ResidentMB: number;
  b12StartMs: number; b12BlankMs: number; b12HoldMs: number; b12ShortKeyMs: number; b12LongKeyMs: number;
};
type Part = "b1" | "b2" | "b3" | "b4" | "b5" | "b7" | "b8" | "b9" | "b10" | "b11" | "b12";

const benchDir = join(repo, "bench");
// BENCH_RESULTS sends a run's record anywhere else.
const resultsFile = process.env.BENCH_RESULTS ? resolve(process.env.BENCH_RESULTS) : join(benchDir, "results-webkit.jsonl");
const budgetsFile = join(benchDir, "budgets-webkit.json");
const parts: Part[] = ["b1", "b2", "b3", "b4", "b5", "b7", "b8", "b9", "b10", "b11", "b12"];
// BENCH_ONLY=b4,b9 runs only those parts, for work on the bench itself.
const only = process.env.BENCH_ONLY ? process.env.BENCH_ONLY.split(",").map(part => part.trim()).filter(Boolean) : null;
if (only && !process.env.BENCH_RESULTS) throw new Error("BENCH_ONLY makes a partial record, so it needs BENCH_RESULTS to keep it out of the bench's own file");
const stray = only?.filter(part => !parts.includes(part as Part)) ?? [];
if (stray.length) throw new Error(`BENCH_ONLY names no part of the bench: ${stray.join(", ")}. The parts are ${parts.join(", ")}, and b6 runs with b1`);
const runs = (part: Part) => !only || only.includes(part);
// A record names each part it leaves out and each part measured another way than its name says, with the reason.
const skipped = parts.filter(part => !runs(part)).map(part => ({ part, why: "left out by BENCH_ONLY" }));
const changed = [
  { part: "b3, b8", why: "a WebKit page's clock ticks in whole milliseconds, so the Space switch and tab step times are whole numbers" },
  { part: "b8", why: "Hush has no ad blocker of its own, so the profile holds no block lists" },
  { part: "b9", why: "WebKit pictures a page with a snapshot and no GPU readback, so the two GPU numbers are its GPU process after the same two actions, and detail.b9 keeps every kind at each read" },
];
// A number more than this much worse than its budget blocks the phase gate.
const slack = 1.1;
// Idle CPU and wakeups are small numbers that move with whatever else the Mac is doing, so they also get an
// absolute allowance.
// A 5 ms round trip moves a few ms with machine load, so B5 and B3 get an absolute allowance too.
// B7's step mostly times AppKit flashing the menu, which moves with load too. Its stall read about 205 ms while the
// import dialog's dim was a drawn fill, so its allowance still fails on a hold that long.
const allowance: Partial<Metrics> = {
  b6IdleCpuMs: 50, b6IdleWakeups: 40, b5ExecuteMs: 3, b5LongDiffMs: 5, b3SwitchP50Ms: 5, b3SwitchP95Ms: 10, b7StallMs: 40, b7IconsMs: 1000, b7StepMs: 20, b7SwitchMs: 10,
  b8SwitchP50Ms: 5, b8SwitchP95Ms: 10, b8TabMs: 10, b8BarMs: 20,
  // The GPU process settles at one of a few sizes on the same code (B2 at 54 or 66.6 MB, B8 at 34 to 40, B9's strip at
  // 76 or 82), so each allowance covers the sizes seen and still fails on one more readback, which costs about 22 MB.
  b2GpuMB: 15, b8GpuMB: 6, b9StripGpuMB: 5, b9CaptureGpuMB: 6,
  // B1's GPU process reads about 11 or 14 MB on one build at one pressure level, so its allowance covers both sizes.
  b1GpuMB: 5.5,
  // B1's total steps by 3 MB with its GPU process's two sizes, so its allowance covers the larger one.
  b1IdleMB: 10,
  // A renderer's footprint steps by the block list pages it has read (B8 at 46.4, 50.4, 52, 55.1 or 55.6 MB on the same
  // code), so the allowance covers one renderer's lists and still fails on one more renderer, which costs 11 MB or more.
  b8RendererMB: 10,
  // The network and GPU processes each read 2 to 2.5 MB more while macOS reports normal memory pressure than under a
  // warning (network at 9.2 or 11.5 MB on the same code), so the allowance covers both and still fails on
  // one more helper process, which costs 6 MB or more.
  b1OtherMB: 3.5, b2OtherMB: 3.5, b8OtherMB: 3.5,
};
// One kind of process holds within about 1 MB between runs, so a kind gets less slack than a total.
const kindSlack = 1.04;
const kindAllowanceMB = 2;
const isKind = (k: string) => /^b\d+(Browser|Gpu|Renderer|Other|StripGpu|CaptureGpu)MB$/.test(k);
// Launch work goes on after the first paint, so steady numbers wait 2 minutes for it to end.
const settleMs = 120_000;

let paintSeen: ((at: number) => void) | null = null;
let frameSeen: ((at: number) => void) | null = null;
const server = Bun.serve({
  port: 0,
  async fetch(req) {
    const path = new URL(req.url).pathname;
    if (path === "/paint") {
      paintSeen?.(Date.now());
      return new Response("");
    }
    if (path === "/frame") {
      frameSeen?.(Number(await req.text()));
      return new Response("");
    }
    if (path === "/start") return html(startPage);
    if (path === "/space") return html(spacePage);
    if (path === "/act") return html(actPage);
    if (path === "/long") return html(longPage);
    const link = path.match(/^\/link\/(\d+)$/);
    if (link) return html(`<title>Link ${link[1]}</title><h1>Link ${link[1]}</h1><a id="next" href="/link/${Number(link[1]) + 1}">Next</a>`);
    const slow = path.match(/^\/slow\/(\w+)$/);
    if (slow) return html(`<title>Slow ${slow[1]}</title><h1>Slow ${slow[1]}</h1><img src="/late/${slow[1]}">`);
    if (path.startsWith("/late/")) {
      lateAsked++;
      await Bun.sleep(lateMs);
      return new Response(arcIcon, { headers: { "content-type": "image/png", "cache-control": "no-store" } });
    }
    if (path === "/form") return html(`<label>Email <input id="email"></label>${tabPage(1)}`);
    const tab = path.match(/^\/tab\/(\d+)$/);
    if (tab) return html(tabPage(Number(tab[1])));
    const shaped = path.match(/^\/shaped\/(\d+)$/);
    if (shaped) return html(shapedPage(Number(shaped[1])));
    const arc = path.match(/^\/arc\/(\d+)$/);
    if (arc) return html(`<title>Arc ${arc[1]}</title><h1>Arc ${arc[1]}</h1>`);
    return new Response("not found", { status: 404 });
  },
});

// How long B10's slow image takes, which a goto that waits for the full load waits out too.
const lateMs = 300;
let lateAsked = 0;

const html = (body: string) => new Response(body, { headers: { "content-type": "text/html" } });

const startPage = `<title>Start</title><h1>Start</h1><p>First paint marker.</p><script>
new PerformanceObserver(list => {
  if (list.getEntries().some(e => e.name === "first-contentful-paint")) navigator.sendBeacon("/paint");
}).observe({ type: "paint", buffered: true });
</script>`;

// The page's clock is the Mac's wall clock, so its frame time compares with the harness's Date.now().
const spacePage = `<title>Space</title><h1>Space</h1><script>
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") requestAnimationFrame(() => navigator.sendBeacon("/frame", String(performance.timeOrigin + performance.now())));
});
</script>`;

function tabPage(n: number) {
  const rows = Array.from({ length: 40 }, (_, i) => `<tr><td>${n}.${i}</td><td>row ${i} of tab ${n}</td><td>${i * n}</td></tr>`);
  const paragraphs = Array.from({ length: 200 }, (_, i) => `<p>Tab ${n}, paragraph ${i}: a fixed sentence long enough to wrap across the line a couple of times so layout has real work to do.</p>`);
  const circles = Array.from({ length: 100 }, (_, i) => `<circle cx="${(i * 37) % 600}" cy="${(i * 53) % 200}" r="${4 + (i % 9)}" fill="hsl(${(i * 29 + n * 36) % 360} 60% 55%)"/>`);
  return `<title>Tab ${n}</title><style>body{font:15px/1.5 system-ui;margin:24px}table{border-collapse:collapse}td{border:1px solid #ccc;padding:2px 6px}</style>
<h1>Tab ${n}</h1><svg width="600" height="200">${circles.join("")}</svg><table>${rows.join("")}</table>${paragraphs.join("")}`;
}

// B10's page: a button that counts its clicks and a field, on a page with as much content as B5's.
const actPage = `<button id="add" onclick="count.textContent = Number(count.textContent) + 1">Add</button> <output id="count">0</output>
<label>Note <input id="note"></label>${tabPage(1)}`;

// A snapshot gives each link a line for its name and one for its address, so 1,000 links make 2,000 lines.
const longPage = `<title>Long</title>${Array.from({ length: 1000 }, (_, i) => `<a href="/link/${i}">Row ${i}</a>`).join("<br>")}`;

// A shaped profile's open tab: B2's page, which also reports its first paint and each frame it draws when shown.
function shapedPage(n: number) {
  return tabPage(n).replace(/Tab (\d+)<\/title>/, "Shaped $1</title>") + `<script>
new PerformanceObserver(list => {
  if (list.getEntries().some(e => e.name === "first-contentful-paint")) navigator.sendBeacon("/paint");
}).observe({ type: "paint", buffered: true });
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") requestAnimationFrame(() => navigator.sendBeacon("/frame", String(performance.timeOrigin + performance.now())));
});
</script>`;
}

// A kind the bench has no name for lands in Other, so a new process still counts against a budget.
function kinds<P extends "b1" | "b2" | "b8">(prefix: P, f: ReturnType<typeof footprint>) {
  const of = (kind: string) => f.byKindMB[kind] ?? 0;
  const other = Math.round((f.totalMB - of("browser") - of("gpu") - of("renderer")) * 10) / 10;
  return {
    [`${prefix}BrowserMB`]: of("browser"), [`${prefix}GpuMB`]: of("gpu"), [`${prefix}RendererMB`]: of("renderer"), [`${prefix}OtherMB`]: other,
  } as Record<`${P}${"Browser" | "Gpu" | "Renderer" | "Other"}MB`, number>;
}

async function finish(hush: Hush) {
  const quit = await hush.quit();
  if (quit.exit !== 0 || quit.crashes.length || quit.failLines.length) {
    throw new Error(`${hush.name} quit badly: ${JSON.stringify(quit)}, log at ${hush.dir}/hush.log`);
  }
  hush.dropProfile();
}

const launch = (name: string, opts: { cdp?: boolean; dir?: string; args?: string[] }) =>
  Hush.launch(name, { ...opts, args: ["--hush-bench", ...(opts.args ?? [])] });

// The harness has no global cleanup, so a measurement that throws still quits its instance.
async function withHush<T>(name: string, opts: { cdp?: boolean; dir?: string; args?: string[] }, measure: (hush: Hush) => Promise<T>) {
  const hush = await launch(name, opts);
  let result: T;
  try {
    result = await measure(hush);
  } catch (error) {
    await hush.quit();
    throw error;
  }
  await finish(hush);
  return result;
}

// B1 and B6: one blank tab, the way the user's tabs sit.
// B2's instance quits only after B6's idle minute, so its teardown stays out of that minute.
let endIdleMinute = () => {};
const idleMinuteEnded = new Promise<void>(resolve => (endIdleMinute = resolve));

const idle = () => withHush("b1-idle", { cdp: false }, async hush => {
  await Bun.sleep(settleMs);
  const settled = processes(hush.pid);
  // WebKit's helpers come only from launchd's list, so a read without them would pass as a small footprint.
  for (const kind of ["renderer", "gpu"]) if (!settled.some(p => p.kind === kind)) throw new Error(`B1 found no ${kind} process`);
  const before = new Map(settled.map(p => [p.pid, p]));
  await Bun.sleep(60_000);
  let cpuNs = 0;
  let wakeups = 0;
  const cpuByKind: Record<string, number> = {};
  for (const p of processes(hush.pid)) {
    const spent = p.cpuNs - (before.get(p.pid)?.cpuNs ?? 0);
    cpuNs += spent;
    cpuByKind[p.kind] = (cpuByKind[p.kind] ?? 0) + spent;
    wakeups += p.wakeups - (before.get(p.pid)?.wakeups ?? 0);
  }
  const cpuMsByKind = Object.fromEntries(Object.entries(cpuByKind).sort().map(([kind, ns]) => [kind, Math.round(ns / 1e6)]));
  return { b1: footprint(settled), b6: { cpuMs: Math.round(cpuNs / 1e6), wakeups, cpuMsByKind } };
}).finally(endIdleMinute);

// B2: ten tabs opened through Cmd+T, so the nine hidden ones sleep the way the user's do. The user's tabs
// sleep after an hour or more, so the bench shortens it to fit inside the settle time.
const tenTabs = () => withHush("b2-tabs", { cdp: false, args: ["--hush-url", server.url + "tab/1", "--hush-sleep-after", "60"] }, async hush => {
  const launched = Date.now();
  await hush.waitFor("tab 1", s => s.page?.title === "Tab 1" && !s.page.loading);
  for (let n = 2; n <= 10; n++) {
    await hush.newTab(server.url + `tab/${n}`);
    await hush.waitFor(`tab ${n}`, s => s.page?.title === `Tab ${n}` && !s.page.loading);
  }
  await Bun.sleep(Math.max(70_000, settleMs - (Date.now() - launched)));
  const state = await hush.state();
  const tabs: { life: string | null }[] = state.tabs.general.open;
  if (tabs.length !== 10) throw new Error(`B2 expected 10 tabs, Hush has ${tabs.length}`);
  const asleep = tabs.filter(t => t.life === "discarded").length;
  if (asleep !== 9) throw new Error(`B2 expected 9 sleeping tabs, ${asleep} are asleep`);
  const visiblePages = state.pages.filter((p: { visibility: string }) => p.visibility === "visible").length;
  const procs = processes(hush.pid);
  const b2 = { ...footprint(procs), visiblePages, asleep, renderers: procs.filter(p => p.kind === "renderer").length };
  await idleMinuteEnded;
  return b2;
});

async function firstPaint(name: string, dir?: string) {
  const painted = new Promise<number>(resolve => (paintSeen = resolve));
  const t0 = Date.now();
  const at = await withHush(name, { cdp: false, dir, args: ["--hush-url", server.url + "start"] }, () =>
    Promise.race([painted, Bun.sleep(20_000).then(() => NaN)]),
  );
  paintSeen = null;
  if (Number.isNaN(at)) throw new Error(`${name} saw no first paint in 20 s`);
  return at - t0;
}

// B4: from spawn to the start page's first contentful paint, on a fresh profile.
const coldStart = () => firstPaint("b4-cold");

// B5: one agent step over MCP, the way Claude drives a task. An empty execute's round trip, how much snapshot a
// one-field change costs on a page with real content, and a step that changes the first and last line of a long page.
const agentStep = () => withHush("b5-agent", { cdp: false }, async hush => {
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const step = async (code: string) => {
    const reply = await mcp.tool("execute", { task: "b5", code });
    if (reply.isError) throw new Error(`B5 execute failed: ${reply.text.slice(0, 300)}`);
    return reply.text;
  };
  try {
    const started = await mcp.tool("task_start", { name: "b5", space: "general", allow: ["*"] });
    if (started.isError) throw new Error(`B5 task_start failed: ${started.text}`);
    const fullChars = (await step(`await page.goto(${JSON.stringify(server.url + "form")})`)).split("\nsnapshot:\n")[1]?.length ?? 0;
    const rounds: number[] = [];
    for (let i = 0; i < 20; i++) {
      const t0 = performance.now();
      await step("");
      rounds.push(performance.now() - t0);
    }
    const diff = (await step(`await page.fill("#email", "sam@example.edu")`)).split("\nsnapshot changes:\n")[1];
    if (!diff) throw new Error("B5 expected a snapshot diff after one fill");
    await step(`await page.goto(${JSON.stringify(server.url + "long")})`);
    const longs: number[] = [];
    for (let i = 1; i <= 7; i++) {
      const t0 = performance.now();
      const text = await step(`await page.evaluate(n => {
        const links = document.links;
        links[0].textContent = "First " + n;
        links[links.length - 1].textContent = "Last " + n;
      }, ${i})`);
      longs.push(performance.now() - t0);
      const changes = text.split("\nsnapshot changes:\n")[1];
      if (!changes?.includes(`"First ${i}"`) || !changes.includes(`"Last ${i}"`)) throw new Error(`B5 expected a diff with both changed links, got ${text.slice(0, 300)}`);
    }
    await mcp.tool("task_end", { task: "b5" });
    rounds.sort((a, b) => a - b);
    return {
      executeMs: round(rounds[0]!), medianMs: round(rounds[10]!), diffChars: diff.length, fullChars,
      longDiffMs: round(Math.min(...longs)), longDiffsMs: longs.map(round),
    };
  } finally {
    mcp.kill();
  }
});

const round = (ms: number) => Math.round(ms * 10) / 10;
const middle = (times: number[]) => round([...times].sort((a, b) => a - b)[times.length >> 1]!);

// B10: agent steps that do something, each one execute from the call to its result, on pages the bench serves.
const agentActs = () => withHush("b10-acts", { cdp: false }, async hush => {
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const step = async (code: string) => {
    const reply = await mcp.tool("execute", { task: "b10", code });
    if (reply.isError) throw new Error(`B10 execute failed: ${reply.text.slice(0, 300)}`);
    return reply.text;
  };
  // A step can leave work behind its reply, like a late image, so each one starts after a rest.
  const timed = async (code: string, wanted: string) => {
    await Bun.sleep(500);
    const t0 = performance.now();
    const text = await step(code);
    const ms = performance.now() - t0;
    if (!text.includes(wanted)) throw new Error(`B10 expected ${wanted} in the result of ${code}, got ${text.slice(0, 300)}`);
    return ms;
  };
  const goto = (path: string, options = "") => `await page.goto(${JSON.stringify(server.url + path)}${options})`;
  const clicks: number[] = [], links: number[] = [], fills: number[] = [], loads: number[] = [], doms: number[] = [], shots: number[] = [];
  const samples = 9;
  try {
    const started = await mcp.tool("task_start", { name: "b10", space: "general", allow: ["*"] });
    if (started.isError) throw new Error(`B10 task_start failed: ${started.text}`);
    await step(goto("act"));
    for (let i = 1; i <= samples; i++) clicks.push(await timed(`await page.locator("#add").click()`, "\nsnapshot changes:\n"));
    for (let i = 1; i <= samples; i++) fills.push(await timed(`await page.locator("#note").fill("note ${i}")`, `note ${i}`));
    for (let i = 1; i <= samples; i++) shots.push(await timed("return await screenshot()", ".png"));
    const counted = await step(`return "clicks " + await page.locator("#count").textContent()`);
    if (!counted.includes(`clicks ${samples}`)) throw new Error(`B10 expected ${samples} clicks on the page, got ${counted.slice(0, 300)}`);
    await step(goto("link/0"));
    for (let i = 1; i <= samples; i++) links.push(await timed(`await page.locator("#next").click()`, `Link ${i}`));
    lateAsked = 0;
    for (let i = 1; i <= samples; i++) {
      loads.push(await timed(goto(`slow/load${i}`), `Slow load${i}`));
      doms.push(await timed(goto(`slow/dom${i}`, `, { waitUntil: "domcontentloaded" }`), `Slow dom${i}`));
    }
    if (lateAsked !== samples * 2) throw new Error(`B10 expected ${samples * 2} slow images, the pages asked for ${lateAsked}`);
    await mcp.tool("task_end", { task: "b10" });
    return {
      clickMs: middle(clicks), linkMs: middle(links), fillMs: middle(fills), gotoMs: middle(loads), gotoDomMs: middle(doms), shotMs: middle(shots), lateMs,
      clicksMs: clicks.map(round), linksMs: links.map(round), fillsMs: fills.map(round), gotosMs: loads.map(round), gotoDomsMs: doms.map(round), shotsMs: shots.map(round),
    };
  } finally {
    mcp.kill();
  }
});

// B11: hush-agent's start, from its spawn to its answer to initialize, and its resident memory once it listed its tools.
// It connects to Hush at its first tool call, so a socket nobody listens on keeps every Hush out of it.
async function agentStarts() {
  const dir = join(runDir, "b11-agent");
  mkdirSync(dir, { recursive: true });
  const starts: number[] = [], residents: number[] = [];
  for (let i = 0; i < 9; i++) {
    await Bun.sleep(500);
    const t0 = performance.now();
    const mcp = await Mcp.start(join(dir, "none.sock"));
    starts.push(performance.now() - t0);
    try {
      const { tools } = await mcp.request("tools/list");
      if (!tools.length) throw new Error("B11 expected hush-agent to list its tools");
      residents.push(Number(Bun.spawnSync(["ps", "-o", "rss=", "-p", String(mcp.pid)]).stdout.toString()) / 1024);
    } finally {
      mcp.kill();
    }
  }
  return { startMs: middle(starts), residentMB: middle(residents), startsMs: starts.map(round), residentsMB: residents.map(round) };
}

// B12: launches with and without a history of a real one's size, the longest it holds the main thread, and a command bar key to its last answer.
async function history() {
  const rows = madeUpHistory();
  const full = historyFile(rows), empty = historyFile([]);
  const start = async (file: string) => {
    const dir = join(runDir, `b12-start-${Math.random().toString(36).slice(2, 6)}`);
    visitedProfile(dir, file);
    const ms = await firstPaint("b12-start", dir);
    const log = readFileSync(join(dir, "hush.log"), "utf8");
    const hold = log.match(/ history of General: longest hold ([\d.]+) ms, (\d+) pages/);
    const read = log.match(/ history of General: read \d+ pages in ([\d.]+) ms, (on|off) the main thread/);
    if (!hold || !read) throw new Error(`B12 found no line for how long the history held the main thread or for its read, log at ${dir}/hush.log`);
    // The hold times only the visited links, so a read back on the main thread would not show in it.
    if (read[2] === "on") throw new Error(`B12 saw the history read hold the main thread ${read[1]} ms, log at ${dir}/hush.log`);
    return { ms, hold: Number(hold[1]), read: Number(read[1]), pages: Number(hold[2]) };
  };
  const starts: number[] = [], blanks: number[] = [], holds: number[] = [], reads: number[] = [];
  // The two kinds take turns, so a busy minute slows both.
  for (let i = 0; i < 5; i++) {
    blanks.push((await start(empty)).ms);
    const loaded = await start(full);
    if (loaded.pages !== rows.length) throw new Error(`B12 expected ${rows.length} pages loaded, the log says ${loaded.pages}`);
    starts.push(loaded.ms);
    holds.push(loaded.hold);
    reads.push(loaded.read);
  }
  const dir = join(runDir, "b12-keys");
  rmSync(dir, { recursive: true, force: true });
  visitedProfile(dir, full);
  const keys = await withHush("b12-keys", { cdp: false, dir, args: ["--hush-url", server.url + "start"] }, async hush => {
    await hush.waitFor("the start page", s => s.page?.title === "Start" && !s.page.loading);
    await Bun.sleep(3000);
    const answered = async (text: string) => {
      for (const end = performance.now() + 20_000; performance.now() < end; ) {
        const state = await hush.state();
        if (state.commandBar.answered === text) return state;
      }
      throw new Error(`B12 saw no last answer for ${text} in 20 s`);
    };
    const key = async (query: string, found: number) => {
      const before = query.slice(0, -1);
      await hush.key("t", "cmd");
      await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
      if (before) {
        await hush.type(before);
        await answered(before);
      }
      // Each letter before the last started a ranking of its own that nothing stops, so the timed key waits for them to end.
      await Bun.sleep(before ? 3000 : 600);
      const t0 = performance.now();
      await hush.type(query.slice(-1));
      const state = await answered(query);
      const ms = performance.now() - t0;
      const pages = state.commandBar.rows.filter((r: { kind: string; target?: { url?: string } }) => r.kind === "history" && r.target?.url?.includes(".test/")).length;
      if (pages < found) throw new Error(`B12 expected ${found} history rows for ${query}, the bar shows ${pages}`);
      await hush.key("escape");
      await hush.waitFor("the bar to close", s => !s.commandBar.shown);
      return ms;
    };
    const shorts: number[] = [], longs: number[] = [], states: number[] = [];
    for (const letter of shortKeys) shorts.push(await key(letter, 2));
    for (const query of longQueries(rows)) longs.push(await key(query, 1));
    // The answer is read by asking for the state again and again, so one ask is how finely a key is timed.
    for (let i = 0; i < 9; i++) {
      const t0 = performance.now();
      await hush.state();
      states.push(performance.now() - t0);
    }
    return { shortKeyMs: middle(shorts), longKeyMs: middle(longs), stateMs: middle(states), shortKeysMs: shorts.map(round), longKeysMs: longs.map(round) };
  });
  return { ...keys, startsMs: starts, blanksMs: blanks, holdsMs: holds, readsMs: reads, pages: rows.length, fileKB: Math.round(full.length / 1024) };
}

// B3: a Space switch, from the key to the first frame of the page it shows, timed by the page itself.
async function spaceSwitch() {
  return withHush("bench-b3", { cdp: false, args: ["--hush-url", server.url + "space"] }, async hush => {
    await hush.waitFor("General's page", s => s.page?.title === "Space");
    // The first visit loads Campus's profile, which happens once per launch, so it stays out of the switch times.
    await hush.key("2", "ctrl");
    await hush.waitFor("Campus's page", s => s.space === "campus" && s.page?.title === "Space");
    await Bun.sleep(1500);
    const times: number[] = [];
    for (let i = 0; i < 20; i++) {
      const frame = new Promise<number>((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`B3 switch ${i + 1} drew no frame in 5 s`)), 5000);
        frameSeen = at => { clearTimeout(timer); resolve(at); };
      });
      const start = Date.now();
      await hush.key(i % 2 === 0 ? "1" : "2", "ctrl");
      times.push(Math.round(((await frame) - start) * 10) / 10);
      frameSeen = null;
      // A page's visibility settles a moment after a switch, and a person switches seconds apart, so each switch waits.
      await Bun.sleep(1200);
    }
    const sorted = [...times].sort((a, b) => a - b);
    return { p50: sorted[9], p95: sorted[18], timesMs: times };
  });
}

// B7: an Arc import the size of a real sidebar, 500 pinned tabs in 90 folders with an icon each, into General. Hush
// must keep answering while the icons land, so B7 times the slowest control round trip from Import until the icons
// log, then a Cmd+Opt+Up step among the 500 tabs, then a switch back into General from Campus.
const arcIcon = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAKklEQVR4nGO4o6FBU8QwasGoBaMWjFowasGoBaMWjFowasGoBaMWDBULAIahsD2ItTF0AAAAAElFTkSuQmCC", "base64");

function writeArc(folder: string) {
  const items: unknown[] = [];
  const pages: string[] = [];
  const tabs = (parent: string, count: number) => Array.from({ length: count }, () => {
    const n = pages.push(server.url + `arc/${pages.length + 1}`);
    items.push({ id: `t${n}`, parentID: parent, childrenIds: [], title: null, data: { tab: { savedURL: pages[n - 1], savedTitle: `Arc ${n}` } } });
    return `t${n}`;
  });
  const list = (id: string, parent: string, children: string[]) => {
    items.push({ id, parentID: parent, childrenIds: children, title: id, data: { list: {} } });
    return id;
  };
  const container = (id: string, children: string[]) =>
    items.push({ id, parentID: null, childrenIds: children, title: null, data: { itemContainer: { containerType: { spaceItems: {} } } } });
  const top = tabs("p1", 50);
  for (let f = 0; f < 30; f++) {
    const kids = tabs(`f${f}`, 5);
    for (let g = 0; g < 2; g++) kids.push(list(`f${f}.${g}`, `f${f}`, tabs(`f${f}.${g}`, 5)));
    top.push(list(`f${f}`, "p1", kids));
  }
  container("p1", top);
  container("u1", []);
  container("top", []);
  const space = { id: "s1", title: "General", containerIDs: ["pinned", "p1", "unpinned", "u1"], profile: { default: true } };
  const root = { version: 1, sidebar: { containers: [{ global: {} }, {
    spaces: ["s1", space], items: items.flatMap((i: any) => [i.id, i]), topAppsContainerIDs: [{ default: true }, "top"],
  }] } };
  mkdirSync(join(folder, "User Data", "Default"), { recursive: true });
  writeFileSync(join(folder, "StorableSidebar.json"), JSON.stringify(root));
  // Chromium's own schema with its page_url index, and 20,000 mappings for sites no tab pins, like a used profile.
  const db = new Database(join(folder, "User Data", "Default", "Favicons"), { create: true });
  db.run("CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER, page_url_type INTEGER DEFAULT 0)");
  db.run("CREATE INDEX icon_mapping_page_url_idx ON icon_mapping(page_url)");
  db.run("CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER DEFAULT 1)");
  db.run("CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0, image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0)");
  db.run("BEGIN");
  db.run("INSERT INTO favicons VALUES (1, ?, 1)", [server.url + "favicon.ico"]);
  db.run("INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES (1, ?, 32, 32)", [arcIcon]);
  for (const page of pages) db.run("INSERT INTO icon_mapping(page_url, icon_id) VALUES (?, 1)", [page]);
  for (let i = 0; i < 20000; i++) db.run("INSERT INTO icon_mapping(page_url, icon_id) VALUES (?, 1)", [`https://other${i % 900}.example/p/${i}`]);
  db.run("COMMIT");
  db.close();
  return pages.length;
}

const arcImport = () => withHush("bench-b7", { cdp: false, args: ["--hush-url", server.url + "space"] }, async hush => {
  await hush.waitFor("General's page", s => s.page?.title === "Space" && !s.page.loading);
  const written = writeArc(join(hush.dir, "Arc"));
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type("import from arc");
  const wanted = (r: any) => r?.kind === "command" && r.title === "Import from Arc…";
  let s = await hush.waitFor("the Import from Arc row", s => s.commandBar.rows.some(wanted));
  for (let i = 0; i < 8 && !wanted(s.commandBar.rows[s.commandBar.selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  await hush.key("return");
  await hush.waitFor("the import ask", s => s.ask?.focused);
  const trips: number[] = [];
  let landed = false;
  const pinger = (async () => {
    while (!landed) {
      const t = performance.now();
      await hush.call("spaces.list");
      trips.push(performance.now() - t);
      await Bun.sleep(20);
    }
  })();
  const start = performance.now();
  await hush.key("return");
  // The log line comes once the icons are in the profile, and the sidebar reads each one back after it.
  let pinned = 0, withIcons = 0;
  while (pinned !== written || withIcons !== written) {
    if (performance.now() - start > 60_000) throw new Error(`B7 expected ${written} pinned tabs with icons 60 s after the import, Hush has ${pinned} with ${withIcons}`);
    await Bun.sleep(100);
    if (!/arc icons: \d+ of/.test(hush.log())) continue;
    s = await hush.state();
    pinned = s.tabs.general.pinned.length;
    withIcons = s.tabs.general.pinned.filter((t: { icon: boolean }) => t.icon).length;
  }
  const iconsMs = Math.round(performance.now() - start);
  landed = true;
  await pinger;
  const steps: number[] = [];
  for (let i = 0; i < 9; i++) {
    const t = performance.now();
    await hush.key("up", "cmd", "opt");
    steps.push(performance.now() - t);
  }
  // A switch back into the 500 tabs holds the main thread while the list builds, so the next control call times it.
  const switches: number[] = [];
  for (let i = 0; i < 6; i++) {
    await hush.key("2", "ctrl");
    await hush.waitFor("Campus", s => s.space === "campus" && s.sidebar.pictures === 0);
    const t = performance.now();
    await hush.key("1", "ctrl");
    await hush.call("spaces.list");
    if (i > 0) switches.push(performance.now() - t);
    await hush.waitFor("General", s => s.space === "general" && s.sidebar.pictures === 0);
  }
  // The round trip after the key lands before or after the run loop's next pass by chance, 42 or 105 ms, so the number is the hold Hush logs.
  const holds = [...hush.log().matchAll(/ space general shows \d+ pages, held ([\d.]+) ms/g)].map(m => Number(m[1])).slice(-switches.length);
  if (holds.length < switches.length) throw new Error(`the log holds ${holds.length} switch times for ${switches.length} switches`);
  return {
    stallMs: round(Math.max(...trips)), iconsMs, stepMs: round([...steps].sort((a, b) => a - b)[4]),
    switchMs: round([...holds].sort((a, b) => a - b)[holds.length >> 1]), holdsMs: holds, switchesMs: switches.map(round),
    trips: trips.length, stepsMs: steps.map(round), log: hush.log().split("\n").filter(l => / arc (import|icons): /.test(l)).map(l => l.slice(24)),
  };
});

// B8: B1, B3 and B4's reads on a profile the size of one in daily use, since a blank profile hides what a full one
// costs. The sizes are counts from a real profile on 2026-11-19, and every tab and extension here is the bench's own.
const extensionFolder = join(import.meta.dir, "lib/extension");

const spaceKey = (id: string) => String(shapedSpaces.findIndex(s => s.id === id) + 1);
const openTabs = (state: any, space: string): { id: string; title: string; loaded: boolean; life: string | null }[] => state.tabs[space].open;

// The launch that fills the profile: the extension in each of the three profiles
// and a page for every open tab of the shown Space, so the next launch restores what a launch of the user's Hush does.
async function prepare(dir: string) {
  const hush = await launch("b8-prepare", { dir });
  try {
    await hush.waitFor("the shown Space's page", s => s.space === shownSpace && s.page?.title === "Shaped 3" && !s.page.loading, 30_000);
    let id = "";
    for (const space of [shownSpace, "campus", bigSpace]) {
      await hush.key(spaceKey(space), "ctrl");
      await hush.waitFor(`${space}'s page`, s => s.space === space && /^Shaped \d+$/.test(s.page?.title ?? "") && !s.page.loading, 30_000);
      const installed = await hush.call("debug.extension", { path: extensionFolder });
      if (!installed.ok) throw new Error(`B8 could not install the extension in ${space}`);
      id = installed.id;
      await hush.waitFor(`the extension in ${space}`, s => s.extensions.actions.some((a: { id: string; enabled: boolean }) => a.id === id && a.enabled), 30_000);
    }
    await hush.key(spaceKey(shownSpace), "ctrl");
    await hush.waitFor("the shown Space", s => s.space === shownSpace && s.sidebar.pictures === 0);
    const count = openTabs(await hush.state(), shownSpace).length;
    for (let i = 1; i < count; i++) {
      await hush.key("down", "cmd", "opt");
      await hush.waitFor(`open tab ${i + 1}`, s => openTabs(s, shownSpace)[i]?.id === s.tabs[shownSpace].active && !s.page?.loading && /^Shaped/.test(s.page?.title ?? ""));
    }
    for (let i = 1; i < count; i++) await hush.key("up", "cmd", "opt");
    await hush.waitFor("the first open tab", s => openTabs(s, shownSpace)[0]?.id === s.tabs[shownSpace].active);
    // A page tells the browser its state about a second after a change, so the quit waits for the last one shown.
    await Bun.sleep(1500);
    const quit = await hush.quit();
    if (quit.exit !== 0 || quit.crashes.length || quit.failLines.length) throw new Error(`b8-prepare quit badly: ${JSON.stringify(quit)}`);
    const folders: (string | undefined)[] = JSON.parse(readFileSync(join(dir, "spaces.json"), "utf8")).spaces.map((s: { profile?: string }) => s.profile);
    const shared = folders.filter(f => f === folders[0]).length;
    if (new Set(folders).size !== 3 || shared !== 4) throw new Error(`B8 expected 6 Spaces on 3 profiles with 4 sharing one, got ${JSON.stringify(folders)}`);
    writeFileSync(join(dir, "extensions.json"), JSON.stringify({ removals: {}, shared: [{ id, name: "Hush Verify", path: extensionFolder, except: [] }] }));
  } catch (error) {
    await hush.quit();
    throw error;
  }
}

const frameAfter = async (what: string, act: () => Promise<unknown>) => {
  const frame = new Promise<number>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`B8 ${what} drew no frame in 5 s`)), 5000);
    frameSeen = at => { clearTimeout(timer); resolve(at); };
  });
  const start = Date.now();
  await act();
  const ms = Math.round(((await frame) - start) * 10) / 10;
  frameSeen = null;
  return ms;
};

async function shapedIdle(dir: string) {
  const hush = await launch("b8-idle", { cdp: false, dir, args: ["--hush-sleep-after", "60"] });
  try {
    await hush.waitFor("the restored page", s => s.space === shownSpace && /^Shaped/.test(s.page?.title ?? "") && !s.page.loading, 30_000);
    await Bun.sleep(settleMs);
    let state = await hush.state();
    const tabs = openTabs(state, shownSpace);
    const asleep = tabs.filter(t => t.life === "discarded").length;
    if (tabs.length !== 10 || asleep !== 9) throw new Error(`B8 expected 10 open tabs with 9 asleep, Hush has ${tabs.length} with ${asleep} asleep`);
    const settled = processes(hush.pid);
    const before = new Map(settled.map(p => [p.pid, p]));
    await Bun.sleep(60_000);
    let cpuNs = 0, wakeups = 0;
    for (const p of processes(hush.pid)) {
      cpuNs += p.cpuNs - (before.get(p.pid)?.cpuNs ?? 0);
      wakeups += p.wakeups - (before.get(p.pid)?.wakeups ?? 0);
    }
    const renderers = settled.filter(p => p.kind === "renderer").map(p => ({ mb: mb(p.footprint), lists: [] }));
    await idleMinuteEnded;
    // B1 and B2 quit now, so the timed part waits for their teardown.
    await Bun.sleep(3000);

    // The first visit loads the Space's profile and restores its page, once per launch, so it stays out of the times.
    await hush.key(spaceKey(bigSpace), "ctrl");
    await hush.waitFor("the big Space's page", s => s.space === bigSpace && /^Shaped/.test(s.page?.title ?? "") && !s.page.loading && s.sidebar.pictures === 0, 30_000);
    await Bun.sleep(1500);
    const switches: number[] = [];
    for (let i = 0; i < 20; i++) {
      switches.push(await frameAfter(`switch ${i + 1}`, () => hush.key(spaceKey(i % 2 === 0 ? shownSpace : bigSpace), "ctrl")));
      await Bun.sleep(1200);
    }
    await hush.key(spaceKey(shownSpace), "ctrl");
    await hush.waitFor("the shown Space", s => s.space === shownSpace && s.sidebar.pictures === 0);

    // The second open tab slept at the restore, so one step wakes it before the timed ones.
    await hush.key("down", "cmd", "opt");
    await hush.waitFor("the second open tab", s => openTabs(s, shownSpace)[1]?.id === s.tabs[shownSpace].active && !s.page?.loading && /^Shaped/.test(s.page?.title ?? ""));
    await Bun.sleep(1200);
    const steps: number[] = [];
    for (let i = 0; i < 9; i++) {
      steps.push(await frameAfter(`tab step ${i + 1}`, () => hush.key(i % 2 === 0 ? "up" : "down", "cmd", "opt")));
      await Bun.sleep(600);
    }

    const bars: number[] = [];
    for (let i = 0; i < 9; i++) {
      // AppKit sleeps about 30 ms before a menu shortcut that comes within 0.1 s of the last one, so each open waits first.
      await Bun.sleep(600);
      const t = performance.now();
      await hush.key("t", "cmd");
      bars.push(performance.now() - t);
      state = await hush.state();
      if (!state.commandBar.shown || !state.commandBar.rows.length) throw new Error("B8 expected the command bar with its rows right after Cmd+T");
      await hush.key("escape");
      await hush.waitFor("the bar to close", s => !s.commandBar.shown);
    }

    for (const s of shapedSpaces) {
      await hush.key(spaceKey(s.id), "ctrl");
      await hush.waitFor(s.name, st => st.space === s.id && st.sidebar.pictures === 0 && !st.page?.loading, 30_000);
    }
    await hush.key(spaceKey(shownSpace), "ctrl");
    await hush.waitFor("the shown Space", s => s.space === shownSpace && s.sidebar.pictures === 0);
    await Bun.sleep(3000);
    const loaded = footprint(processes(hush.pid));
    state = await hush.state();
    const quit = await hush.quit();
    if (quit.exit !== 0 || quit.crashes.length || quit.failLines.length) throw new Error(`b8-idle quit badly: ${JSON.stringify(quit)}, log at ${dir}/hush.log`);
    const sorted = [...switches].sort((a, b) => a - b);
    return {
      idle: footprint(settled), renderers, cpuMs: Math.round(cpuNs / 1e6), wakeups, loaded,
      switch: { p50: sorted[9]!, p95: sorted[18]!, timesMs: switches },
      tabMs: [...steps].sort((a, b) => a - b)[4]!, tabStepsMs: steps,
      barMs: round([...bars].sort((a, b) => a - b)[4]!), barsMs: bars.map(round),
      rows: { laidOut: state.sidebar.laidOut, realized: state.sidebar.realized },
    };
  } catch (error) {
    await hush.quit();
    throw error;
  }
}

// From spawn to the restored shown page's first contentful paint, since every launch of the user's Hush restores one.
async function shapedStarts(dir: string) {
  const starts: number[] = [];
  for (let i = 0; i < 5; i++) {
    const painted = new Promise<number>(resolve => (paintSeen = resolve));
    const t0 = Date.now();
    const hush = await launch("b8-start", { cdp: false, dir });
    const at = await Promise.race([painted, Bun.sleep(20_000).then(() => NaN)]);
    paintSeen = null;
    const quit = await hush.quit();
    if (Number.isNaN(at)) throw new Error("B8 saw no first paint in 20 s");
    if (quit.exit !== 0 || quit.crashes.length || quit.failLines.length) throw new Error(`b8-start quit badly: ${JSON.stringify(quit)}, log at ${dir}/hush.log`);
    starts.push(at - t0);
  }
  return starts;
}

// B9: the GPU process after the two readbacks of a shown page the user can ask for, the Ctrl+Tab strip and View > Capture.
const readbacks = () => withHush("b9-readbacks", { cdp: false, args: ["--hush-url", server.url + "tab/1", "--hush-sleep-after", "8"] }, async hush => {
  // A readback's cost can land in another process than the GPU process, so each read keeps every kind.
  const reads: ReturnType<typeof footprint>[] = [];
  const gpuMB = () => {
    const procs = processes(hush.pid);
    const gpu = procs.filter(p => p.kind === "gpu");
    if (!gpu.length) throw new Error("B9 found no GPU process");
    reads.push(footprint(procs));
    return mb(gpu.reduce((sum, p) => sum + p.footprint, 0));
  };
  await hush.waitFor("tab 1", s => s.page?.title === "Tab 1" && !s.page.loading);
  await hush.newTab(server.url + "tab/2");
  await hush.waitFor("tab 2", s => s.page?.title === "Tab 2" && !s.page.loading);
  await hush.key("up", "cmd", "opt");
  // With both tabs awake the GPU process settles at one of two sizes, so the hidden tab sleeps before the first read.
  await hush.waitFor("tab 1 shown and tab 2 asleep", s =>
    s.page?.title === "Tab 1" && s.tabs.general.open.filter((t: { life: string }) => t.life === "discarded").length === 1, 30_000);
  await Bun.sleep(10_000);
  const beforeMB = gpuMB();

  await hush.key("tab", "ctrl");
  await hush.waitFor("the strip", s => s.switcher?.shown, 5000);
  // WebKit's picture of a page can land after the strip shows, so the strip stays until the shown page's tile has one.
  const pictured = await hush.waitFor("the shown page's picture", s => s.switcher?.pictures.some(Boolean), 5000);
  // Escape keeps the shown page shown, which is the case that keeps what the strip's picture cost.
  await hush.key("escape", "ctrl");
  await hush.waitFor("the strip gone", s => s.switcher === null);
  await hush.flags();
  await Bun.sleep(10_000);
  const stripMB = gpuMB();

  await hush.key("2", "cmd", "shift");
  const picking = await hush.waitFor("the capture bar", s => s.capture?.focused, 5000);
  const at = [picking.capture.frame.x + 60, picking.capture.frame.y + 60] as const;
  await hush.hover(...at);
  await hush.waitFor("a boxed element", s => s.capture?.highlight, 5000);
  await hush.click(...at);
  await hush.waitFor("the copied capture", s => s.capture === null && s.clipboardImage, 10_000);
  await Bun.sleep(10_000);
  const captureMB = gpuMB();
  const pictures = pictured.switcher.pictures.filter(Boolean).length;
  return { beforeMB, stripMB, captureMB, pictures, before: reads[0]!, strip: reads[1]!, capture: reads[2]! };
});

function eastern(date = new Date()) {
  return date.toLocaleString("sv-SE", { timeZone: "America/New_York" }).replace(" ", "T") + " ET";
}

const git = (...args: string[]) => Bun.spawnSync(["git", "-C", repo, ...args]).stdout.toString().trim();

// A busy Mac slows launches and idle work, so each record keeps the load average to explain an odd run.
const startLoad = Math.round(loadavg()[0] * 10) / 10;
const startPressure = pressure();

try {
  const shapedDir = join(runDir, "b8-shaped");
  let shape: ReturnType<typeof shapedProfile> | undefined;
  if (runs("b8")) {
    console.log("B8: fill a profile the size of one in daily use");
    rmSync(shapedDir, { recursive: true, force: true });
    shape = shapedProfile(shapedDir, server.url.href);
    await prepare(shapedDir);
  }
  // Each measures its own process tree, so they share the settle time. B4 times launches and runs alone.
  if (runs("b1") || runs("b2") || runs("b8")) console.log("B1, B6, B2 and B8: settle for 2 minutes, then measure");
  if (!runs("b1")) endIdleMinute();
  const [idleRun, tabsRun, shapedRun] = await Promise.allSettled([
    runs("b1") ? idle() : undefined, runs("b2") ? tenTabs() : undefined, runs("b8") ? shapedIdle(shapedDir) : undefined,
  ]);
  if (idleRun.status === "rejected") throw idleRun.reason;
  if (tabsRun.status === "rejected") throw tabsRun.reason;
  if (shapedRun.status === "rejected") throw shapedRun.reason;
  const b8 = shapedRun.value;
  const { b1, b6 } = idleRun.value ?? {};
  const b2 = tabsRun.value;
  const starts: number[] = [];
  if (runs("b4")) {
    console.log("B4: five cold starts");
    for (let i = 0; i < 5; i++) starts.push(await coldStart());
  }
  if (runs("b5")) console.log("B5: one agent step");
  const b5 = runs("b5") ? await agentStep() : undefined;
  if (runs("b3")) console.log("B3: 20 Space switches");
  const b3 = runs("b3") ? await spaceSwitch() : undefined;
  if (runs("b7")) console.log("B7: an Arc import of 500 pinned tabs");
  const b7 = runs("b7") ? await arcImport() : undefined;
  if (runs("b8")) console.log("B8: five starts that restore the full profile");
  const shapedStartsMs = runs("b8") ? await shapedStarts(shapedDir) : [];
  rmSync(join(shapedDir, "User Data"), { recursive: true, force: true });
  if (runs("b9")) console.log("B9: the GPU process after a tab strip and a capture");
  const b9 = runs("b9") ? await readbacks() : undefined;
  if (runs("b10")) console.log("B10: agent steps that click, type, load a page and take a screenshot");
  const b10 = runs("b10") ? await agentActs() : undefined;
  if (runs("b11")) console.log("B11: nine starts of hush-agent");
  const b11 = runs("b11") ? await agentStarts() : undefined;
  if (runs("b12")) console.log("B12: launches and command bar keys with a history of 67,376 pages");
  const b12 = runs("b12") ? await history() : undefined;

  // A part that didn't run leaves its keys out of the record.
  const metrics: Partial<Metrics> = JSON.parse(JSON.stringify({
    b1IdleMB: b1?.totalMB,
    b2TenTabsMB: b2?.totalMB,
    b3SwitchP50Ms: b3?.p50,
    b3SwitchP95Ms: b3?.p95,
    // Background load only ever adds time, so the fastest start is the steadiest number.
    b4ColdStartMs: starts.length ? Math.min(...starts) : undefined,
    // Same reason as B4, so the fastest of 20 round trips.
    b5ExecuteMs: b5?.executeMs,
    b5DiffChars: b5?.diffChars,
    b5LongDiffMs: b5?.longDiffMs,
    b6IdleCpuMs: b6?.cpuMs,
    b6IdleWakeups: b6?.wakeups,
    b7StallMs: b7?.stallMs,
    b7IconsMs: b7?.iconsMs,
    b7StepMs: b7?.stepMs,
    b7SwitchMs: b7?.switchMs,
    b8IdleMB: b8?.idle.totalMB,
    b8StartMs: shapedStartsMs.length ? Math.min(...shapedStartsMs) : undefined,
    b8SwitchP50Ms: b8?.switch.p50,
    b8SwitchP95Ms: b8?.switch.p95,
    b8TabMs: b8?.tabMs,
    b8BarMs: b8?.barMs,
    ...(b1 ? kinds("b1", b1) : {}),
    ...(b2 ? kinds("b2", b2) : {}),
    ...(b8 ? kinds("b8", b8.idle) : {}),
    b9StripGpuMB: b9?.stripMB,
    b9CaptureGpuMB: b9?.captureMB,
    b10ClickMs: b10?.clickMs,
    b10LinkMs: b10?.linkMs,
    b10FillMs: b10?.fillMs,
    b10GotoMs: b10?.gotoMs,
    b10GotoDomMs: b10?.gotoDomMs,
    b10ShotMs: b10?.shotMs,
    b11StartMs: b11?.startMs,
    b11ResidentMB: b11?.residentMB,
    // Launches again, so the fastest of each kind, as in B4.
    b12StartMs: b12 && Math.min(...b12.startsMs),
    b12BlankMs: b12 && Math.min(...b12.blanksMs),
    b12HoldMs: b12 && Math.min(...b12.holdsMs),
    b12ShortKeyMs: b12?.shortKeyMs,
    b12LongKeyMs: b12?.longKeyMs,
  }));
  const note = process.env.BENCH_NOTE ?? null;
  const record = {
    sha: git("rev-parse", "--short", "HEAD"),
    // HUSH_BUNDLE or a stale build folder makes the build differ from the head, so the record names the build it measured too.
    build: buildCommit(),
    dirty: git("status", "--porcelain", "--", "Hush", "Packages") !== "",
    at: eastern(),
    engine: "webkit", changed,
    skipped,
    load: { start: startLoad, end: Math.round(loadavg()[0] * 10) / 10 },
    pressure: { start: startPressure, end: pressure() },
    metrics,
    detail: { b1, b2, b3, b6, b4StartsMs: starts, b5, b7, b8: b8 && { ...b8, shape, startsMs: shapedStartsMs }, b9, b10, b11, b12 },
    note,
  };
  mkdirSync(join(resultsFile, ".."), { recursive: true });
  appendFileSync(resultsFile, JSON.stringify(record) + "\n");
  console.log(JSON.stringify(record, null, 2));
  console.log(`record appended to ${resultsFile}`);

  if (only) {
    // Part of a run can't be held to the budgets.
    for (const [k, value] of Object.entries(metrics)) console.log(`${k.padEnd(14)} ${String(value).padStart(8)}`);
    console.log(`load average ${record.load.start} at the start, ${record.load.end} at the end`);
  } else if (!existsSync(budgetsFile)) {
    writeFileSync(budgetsFile, JSON.stringify({ setBy: record.sha, at: record.at, metrics }, null, 2) + "\n");
    console.log(`no budgets yet, so this run set them in ${budgetsFile}`);
  } else {
    const budgets: Partial<Metrics> = JSON.parse(readFileSync(budgetsFile, "utf8")).metrics;
    // A new metric has no budget until its first run sets one by hand, so it can't fail yet.
    const limit = (k: keyof Metrics) => {
      const budget = budgets[k];
      if (budget === undefined) return Infinity;
      if (isKind(k)) return Math.max(budget * kindSlack, budget + (allowance[k] ?? kindAllowanceMB));
      return Math.max(budget * slack, budget + (allowance[k] ?? 0));
    };
    const over = (Object.keys(metrics) as (keyof Metrics)[]).filter(k => metrics[k]! > limit(k));
    for (const k of Object.keys(metrics) as (keyof Metrics)[]) {
      console.log(`${k.padEnd(14)} ${String(metrics[k]).padStart(8)}  budget ${budgets[k] ?? "none yet"}${over.includes(k) ? "  OVER" : ""}`);
    }
    console.log(`load average ${record.load.start} at the start, ${record.load.end} at the end`);
    if (over.length && !note) {
      console.log(`over budget: ${over.join(", ")}. Fix it, or rerun with BENCH_NOTE="why".`);
      process.exitCode = 1;
    }
  }
} finally {
  server.stop();
}
