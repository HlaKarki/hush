import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";

// S57 load steps in the trace: each page load notes its start, commit, first paint and finish under one id, with the page's own split of the
// redirects, the wait before the request, the server and the page itself, so a hiccup report says which step took the time. Only a Space's tab
// names its host, and its commit names the host it landed on after a redirect to another one. A content process starts and ends once.
const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  async fetch(req) {
    const { pathname } = new URL(req.url);
    // The picture holds the load event back, so the text's first paint lands well before the finish.
    if (pathname === "/picture.svg") {
      await Bun.sleep(600);
      return new Response('<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"/>', { headers: { "content-type": "image/svg+xml", "cache-control": "no-store" } });
    }
    if (pathname === "/server-waits") await Bun.sleep(300);
    if (pathname === "/redirect-waits") {
      await Bun.sleep(1100);
      return new Response(null, { status: 302, headers: { location: "/redirected", "cache-control": "no-store" } });
    }
    // localhost and 127.0.0.1 on one port are two hosts to the page, so this redirect crosses hosts.
    if (pathname === "/across" || pathname === "/across-quick") {
      const to = pathname === "/across" ? "/across-waits" : "/hidden";
      return new Response(null, { status: 302, headers: { location: at(to), "cache-control": "no-store" } });
    }
    if (pathname === "/across-waits") await Bun.sleep(1100);
    if (pathname === "/away" || pathname === "/and-back") {
      if (pathname === "/and-back") await Bun.sleep(1100);
      const to = pathname === "/away" ? at("/and-back") : at("/returned", "localhost");
      return new Response(null, { status: 302, headers: { location: to, "cache-control": "no-store" } });
    }
    const picture = pathname === "/painted" ? '<img src="/picture.svg">' : "";
    return new Response(`<!doctype html><title>${pathname.slice(1)}</title><h1 style="font:48px -apple-system">${pathname.slice(1)}</h1>${picture}`,
      { headers: { "content-type": "text/html", "cache-control": "no-store" } });
  },
});
const at = (path: string, host = "127.0.0.1") => `http://${host}:${server.port}${path}`;
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("hiccup-loads", { args: ["--hush-url", at("/first")] });
  await hush.waitFor("the first page", s => s.page?.title === "first" && !s.page.loading);
});

afterAll(async () => {
  server.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const entries = async (): Promise<any[]> => (await hush.call("debug.trace")).report.entries;
const loads = (all: any[]) => all.filter(e => e.kind === "load");
const lastLoad = async () => Math.max(0, ...loads(await entries()).map(e => e.id));

// The finish waits on the page's own timing read, so a check waits until the trace shows what it looks for.
async function traceShows<T>(what: string, pick: (all: any[]) => T | undefined): Promise<T> {
  const end = performance.now() + 15000;
  for (;;) {
    const all = await entries();
    const found = pick(all);
    if (found !== undefined) return found;
    if (performance.now() > end) throw new Error(`the trace never showed ${what}, its last entries are ${JSON.stringify(all.slice(-8))}`);
    await Bun.sleep(50);
  }
}

// The steps of the first load after `after` that reached the step that ends it.
const nextLoad = (after: number, what: string, ends = "finish") => traceShows(`${ends} for ${what}`, all => {
  const fresh = loads(all).filter(e => e.id > after);
  const ended = fresh.find(e => e.step === ends);
  return ended && fresh.filter(e => e.id === ended.id);
});

const step = (steps: any[], name: string) => steps.find(e => e.step === name);

test("a tab's load notes start with its host, commit with its process, first paint and finish under one id, in order", async () => {
  const before = await lastLoad();
  await hush.page().goto(at("/painted"));
  const steps = await nextLoad(before, "the painted page");
  expect(steps.map(e => e.step)).toEqual(["start", "commit", "paint", "finish"]);
  expect(step(steps, "start")).toMatchObject({ place: "tab", host: "127.0.0.1" });
  expect(step(steps, "commit").pid).toBeGreaterThan(0);
  const [commit, paint, finish] = ["commit", "paint", "finish"].map(name => step(steps, name).ms);
  expect(commit).toBeLessThanOrEqual(paint);
  expect(paint).toBeLessThan(finish);
  expect(steps.map(e => e.at)).toEqual(steps.map(e => e.at).toSorted((a, b) => a - b));
  // The picture answers 600 ms on, and the load event waits for it.
  expect(finish).toBeGreaterThanOrEqual(600);
  expect(step(steps, "finish").timing.loaded).toBeGreaterThanOrEqual(600);
});

test("a server that waits 300 ms shows as the server's time in the finish", async () => {
  const before = await lastLoad();
  await hush.page().goto(at("/server-waits"));
  const steps = await nextLoad(before, "the page whose server waits");
  const finish = step(steps, "finish");
  expect(finish.ms).toBeGreaterThanOrEqual(300);
  expect(finish.timing.server).toBeGreaterThanOrEqual(300);
  expect(finish.timing.kind).toBe("navigate");
  // The wait before the request left and the page's own work stay apart from the server's time.
  expect(finish.timing.before).toBeLessThan(300);
  expect(finish.timing.dom).toBeGreaterThanOrEqual(finish.timing.before + finish.timing.server);
});

// The summary names only the slowest load in its window, so the window starts just before this load's start, after a pause past any earlier finish.
async function summaryOf(steps: any[]): Promise<string> {
  const { report } = await hush.call("debug.trace", { window: -step(steps, "start").at + 1 });
  const line = (report.summary as string[]).find(l => l.includes(" to load"));
  if (!line) throw new Error(`no load line in ${JSON.stringify(report.summary)}`);
  return line;
}

const secondsIn = (line: string, words: string) => Number(line.match(new RegExp(`(\\d+\\.\\d\\d) s ${words}`))?.[1]);

test("a server on the same host that waits before it redirects shows as redirect time, never as time before the request left", async () => {
  await Bun.sleep(1500);
  const before = await lastLoad();
  await hush.page().goto(at("/redirect-waits"));
  const steps = await nextLoad(before, "the page that redirects on its host");
  expect(step(steps, "start").host).toBe("127.0.0.1");
  expect("host" in step(steps, "commit")).toBe(false);
  const { timing } = step(steps, "finish");
  expect(timing.redirects).toBeGreaterThanOrEqual(1100);
  expect(timing.before).toBeLessThan(1100);
  expect(timing.redirects + timing.before + timing.server).toBeLessThanOrEqual(timing.dom);
  const line = await summaryOf(steps);
  expect(line).toMatch(/^127\.0\.0\.1 took \d+\.\d\d s to load: \d+\.\d\d s in redirects, \d+\.\d\d s before the request left, \d+\.\d\d s waiting for the server\.$/);
  expect(secondsIn(line, "in redirects")).toBeGreaterThanOrEqual(1.1);
});

test("a redirect to another host notes the landing host at commit, hides the page's split and sums up with the time to the commit", async () => {
  await Bun.sleep(1500);
  const before = await lastLoad();
  await hush.page().goto(at("/across", "localhost"));
  const steps = await nextLoad(before, "the page that redirects to another host");
  expect(step(steps, "start").host).toBe("localhost");
  expect(step(steps, "commit").host).toBe("127.0.0.1");
  expect(step(steps, "commit").ms).toBeGreaterThanOrEqual(1100);
  const { timing } = step(steps, "finish");
  expect(timing.hidden).toBe(true);
  expect(["before", "server", "redirects"].filter(key => key in timing)).toEqual([]);
  const line = await summaryOf(steps);
  expect(line).toMatch(/^127\.0\.0\.1 took \d+\.\d\d s to load after a redirect from localhost: \d+\.\d\d s until the page committed\. The page hides how that time splits after a redirect to another scheme, host or port\.$/);
  expect(secondsIn(line, "until the page committed")).toBeGreaterThanOrEqual(1.1);
});

test("a redirect that leaves its host and comes back hides the page's split too, with no host at commit", async () => {
  await Bun.sleep(1500);
  const before = await lastLoad();
  await hush.page().goto(at("/away", "localhost"));
  const steps = await nextLoad(before, "the page that left its host and came back");
  expect(step(steps, "start").host).toBe("localhost");
  expect("host" in step(steps, "commit")).toBe(false);
  const { timing } = step(steps, "finish");
  expect(timing.hidden).toBe(true);
  expect(["before", "server", "redirects"].filter(key => key in timing)).toEqual([]);
  const line = await summaryOf(steps);
  expect(line).toMatch(/^localhost took \d+\.\d\d s to load: \d+\.\d\d s until the page committed\. The page hides how that time splits after a redirect to another scheme, host or port\.$/);
  expect(secondsIn(line, "until the page committed")).toBeGreaterThanOrEqual(1.1);
});

test("a load to a port nothing listens on notes its failure with the error's domain and code", async () => {
  const probe = Bun.listen({ hostname: "127.0.0.1", port: 0, socket: { data() {} } });
  const closed = probe.port;
  probe.stop(true);
  const before = await lastLoad();
  await hush.call("debug.load", { page: hush.page().id, url: `http://127.0.0.1:${closed}/nobody` });
  const steps = await nextLoad(before, "the load to a closed port", "fail");
  expect(steps.map(e => e.step)).toEqual(["start", "fail"]);
  expect(step(steps, "fail").code).toBe("NSURLErrorDomain -1004");
  expect(step(steps, "fail").ms).toBeGreaterThan(0);
});

test("a private window's load that redirects to another host has its steps and names no host", async () => {
  await hush.key("N", "cmd", "shift");
  await hush.waitFor("a private window with its field focused", s => s.little.at(-1)?.private && s.little.at(-1).fieldFocused);
  const before = await lastLoad();
  await hush.little().type(at("/across-quick", "localhost"));
  await hush.little().key("return");
  const steps = await nextLoad(before, "the private page");
  // A page this small can paint just after its finish reads the page's paint entry, so its paint step may be missing.
  expect(steps.map(e => e.step).filter(name => name !== "paint")).toEqual(["start", "commit", "finish"]);
  expect(step(steps, "start").place).toBe("private");
  expect(steps.some(e => "host" in e)).toBe(false);
});

test("a tab whose content process is killed notes that process's end, after the start its commit noted, and its log line keeps the address's host only", async () => {
  const doomed = at("/doomed?search=hunter2#draft-42");
  await hush.page().goto(doomed);
  const tab = (await hush.state()).tabs.general.open.find((t: any) => t.url === doomed);
  const { pid } = await hush.call("debug.kill", { tab: tab.id });
  const changes = await traceShows(`the end of process ${pid}`, all => {
    const own = all.filter(e => e.kind === "process" && e.pid === pid);
    return own.some(e => e.change === "ended") ? own : undefined;
  });
  expect(changes.map(e => e.change)).toEqual(["started", "ended"]);
  expect(changes[1].reason).toBe("it crashed");

  const line = await traceShows("the crash's log line", all => all.find(e => e.kind === "log" && e.text.startsWith("page crashed")));
  expect(line.text).toStartWith(`page crashed (crashed) at http://127.0.0.1:${server.port}, `);
  expect(hush.log()).toContain(`page crashed (crashed) at ${doomed}, `);
  expect(JSON.stringify(await entries())).not.toContain("hunter2");
});

test("a content process that two pages share is noted started once", async () => {
  await hush.page().goto(at("/opener"));
  const before = await lastLoad();
  await hush.page().evaluate((u: string) => { window.open(u); }, at("/opened"));
  const opened = await nextLoad(before, "the opened page");
  const pid = step(opened, "commit").pid;
  expect(loads(await entries()).find(e => e.id === before && e.step === "commit")?.pid).toBe(pid);
  const changes = (await entries()).filter(e => e.kind === "process" && e.pid === pid).map(e => e.change);
  expect(changes).toEqual(["started"]);
});
