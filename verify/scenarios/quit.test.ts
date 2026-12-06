import { afterAll, expect, test } from "bun:test";
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S2 quit: every way out ends in exit 0 within 5 s, with no crash report and no stall. Cmd+Q asks first, so the key quits on a second press within 4 s.
// A quit right after a visit keeps the visit for the next launch, and so does a title a page sets while it closes.
// Hush keeps history as a base and a log of changes: a quit leaves a log under the floor for the next launch and folds a larger one,
// a kill inside a compaction keeps each page once, a torn last line costs only itself, and a bad line before it or a base that
// doesn't read moves both files aside and starts empty.
const fixtures = serveFixtures();

async function expectCleanExit(hush: Hush, quit: () => unknown) {
  const t0 = performance.now();
  quit();
  await Promise.race([hush.proc.exited, Bun.sleep(5000)]);
  const elapsed = performance.now() - t0;
  const result = await hush.quit();
  expectQuit(result);
  expect(elapsed).toBeLessThan(5000);
  hush.dropProfile();
}

// A test that fails after its quit quits again in its afterAll, so the second quit finds the instance already gone.
test("a second quit answers the first one, and result.json keeps the first quit's time and processes", async () => {
  const hush = await Hush.launch("quit-twice", { cdp: false });
  const result = await hush.quit();
  expectQuit(result);
  const first = await Bun.file(`${hush.dir}/result.json`).json();
  const again = await hush.quit();
  const kept = await Bun.file(`${hush.dir}/result.json`).json();
  expect(first.kin).toBeGreaterThan(0);
  expect({ same: again === result, quitMs: kept.quitMs, kin: kept.kin }).toEqual({ same: true, quitMs: result.quitMs, kin: first.kin });
  hush.dropProfile();
});

test("Cmd+Q asks first with a note that stays for the 4 s a second press counts, and a second press inside them quits through the menu", async () => {
  const hush = await Hush.launch("quit-cmdq", { cdp: false });
  const asks = (s: any) => s.toast?.shown && s.toast.text === "Press ⌘Q again to quit";
  // A real second press can come 3.8 s after the first, so a press 2.5 s later still counts.
  await hush.key("q", "cmd");
  await hush.waitFor("the ask", asks);
  await Bun.sleep(2500);
  expect(asks(await hush.state())).toBe(true);
  await expectCleanExit(hush, () => hush.key("q", "cmd").catch(() => {}));
});

test("a page with a beforeunload handler doesn't hold up quit", async () => {
  const hush = await Hush.launch("quit-unload");
  await hush.page().goto(fixtures.url("/beforeunload"));
  await hush.page().click("p");
  await expectCleanExit(hush, () => macprobe("quit", String(hush.pid), "0"));
});

test("a quit right after a visit keeps the visit in history for the next launch", async () => {
  // Hush writes its history off the main thread, and the gap holds each write back 3 s, so a quit that didn't wait for the writes would lose the visit.
  const args = ["--hush-save-gap=3"];
  const first = await Hush.launch("quit-visit", { cdp: false, args });
  const url = fixtures.url("/second");
  await first.open(url);
  // The title comes right after the commit that records the visit, so the quit lands before the 0.3 s save is due.
  await first.waitFor("the visit", s => s.page?.url === url && s.page.title === "Second");
  const quit = await first.quit();
  expectQuit(quit);
  const again = await Hush.launch("quit-visit", { cdp: false, dir: first.dir, args });
  try {
    const rows = ((await again.call("debug.history", { space: "general", search: "second" })) as any).rows;
    expect(rows.map((r: any) => r.url)).toEqual([url]);
  } finally {
    const result = await again.quit();
    expectQuit(result);
    again.dropProfile();
  }
});

test("a title a page sets as its dialog closes at a quit reaches history for the next launch", async () => {
  // The close gap keeps the page live 1 s past the quit's first flush, and the save gap holds each write back 3 s, so the title lasts only through a flush right before the exit.
  const args = ["--hush-close-gap", "1", "--hush-save-gap=3"];
  const first = await Hush.launch("quit-title", { cdp: false, args });
  const url = fixtures.url("/confirm");
  await first.open(url);
  // The dialog holds the page's parser, so WebKit reports no title until it is answered.
  await first.waitFor("the page's dialog", s => s.sheet?.message === "ok?" && s.page?.url === url);
  // The visit's own write is held 3 s too, so the quit starts once it is on disk and the first flush has nothing left to wait for.
  // A visit lands as a line of the history log, and only a compaction moves it into profile.json.
  const onDisk = () => [...new Bun.Glob("User Data/*/history.jsonl").scanSync(first.dir)]
    .some(file => readFileSync(join(first.dir, file), "utf8").split("\n").some(line => line && JSON.parse(line).page?.url === url));
  await first.waitFor("the visit on disk", onDisk, 10000);
  const quit = await first.quit();
  expectQuit(quit);
  expect(first.log().split(" shutdown: closing ").at(-1)).toContain("browser closed for window");
  const again = await Hush.launch("quit-title", { cdp: false, dir: first.dir });
  try {
    const rows = ((await again.call("debug.history", { space: "general", search: "confirm" })) as any).rows;
    expect(rows.map((r: any) => [r.url, r.title])).toEqual([[url, "confirm false"]]);
  } finally {
    const result = await again.quit();
    expectQuit(result);
    again.dropProfile();
  }
});

// The profile folder holding the history files, read while no instance runs.
function historyDir(dir: string) {
  const [file] = [...new Bun.Glob("User Data/*/{profile.json,history.jsonl}").scanSync(dir)];
  if (!file) throw new Error(`no profile.json or history.jsonl under ${dir}`);
  return join(dir, file, "..");
}

const rowsOf = async (hush: Hush) => (((await hush.call("debug.history", { space: "general" })) as any).rows as any[])
  .map(r => [r.url, r.title, r.visits, r.typed, r.last]).sort((a, b) => String(a[0]).localeCompare(String(b[0])));

// The floor in bytes, from the line a quit logs as it keeps its log.
function floorOf(hush: Hush) {
  const kept = hush.log().match(/ history of General keeps its \d+ KB log at the quit, under the (\d+) KB floor/);
  if (!kept) throw new Error(`no quit kept its log, log at ${hush.dir}/hush.log`);
  return Number(kept[1]) * 1024;
}

// A kill skips the quit's fold however long the log grew, so records that take the log past the floor stand in for one.
function pastFloor(log: string, floor: number) {
  const had = readFileSync(log).length;
  let extra = "", count = 0;
  while (had + extra.length <= floor) {
    extra += JSON.stringify({ page: { url: `https://floor.example/${count}`, title: `Floor ${count}`, visits: 1, typed: 0, last: 785000000 + count } }) + "\n";
    count++;
  }
  appendFileSync(log, extra);
  return `https://floor.example/${count - 1}`;
}

test("a kill between a compaction's rename and its empty keeps every page once at the next launch", async () => {
  const first = await Hush.launch("quit-compact", { cdp: false });
  for (const path of ["/second", "/third", "/second"]) {
    await first.open(fixtures.url(path));
    await first.waitFor(`the visit to ${path}`, s => s.page?.url === fixtures.url(path) && !s.page.loading && s.page.title !== "");
  }
  expectQuit(await first.quit());
  const dir = historyDir(first.dir);
  pastFloor(join(dir, "history.jsonl"), floorOf(first));
  // The log is past the floor, so the quit folds it, and the hold keeps that fold between its rename and its empty for 30 s, so the kill lands there.
  const held = await Hush.launch("quit-compact", { cdp: false, dir: first.dir, args: ["--hush-compact-gap=30"] });
  const before = await rowsOf(held);
  expect(before.find(r => r[0] === fixtures.url("/second"))?.[2]).toBe(2);
  macprobe("quit", String(held.pid), "0");
  // The quit closes the control socket before its compaction, so the wait reads the log alone.
  const holds = () => held.log().includes(" holds its compaction 30.0 s between the rename and the empty");
  for (let i = 0; i < 200 && !holds(); i++) await Bun.sleep(50);
  expect(holds()).toBe(true);
  process.kill(-held.pid, "SIGKILL");
  for (let i = 0; i < 100 && held.alive(); i++) await Bun.sleep(50);
  expect(held.alive()).toBe(false);
  const base = existsSync(join(dir, "profile.json")) ? JSON.parse(readFileSync(join(dir, "profile.json"), "utf8")).history.map((p: any) => p.url) : [];
  const log = existsSync(join(dir, "history.jsonl")) ? readFileSync(join(dir, "history.jsonl"), "utf8") : "";
  const again = await Hush.launch("quit-compact", { cdp: false, dir: first.dir });
  try {
    expect(await rowsOf(again)).toEqual(before);
  } finally {
    expectQuit(await again.quit());
  }
  // Both files held /third, so the kill landed after the new base and before the empty.
  expect(base).toContain(fixtures.url("/third"));
  expect(log).toContain(fixtures.url("/third"));
  again.dropProfile();
});

test("a quit leaves a log under the floor for the next launch to read, and folds one a kill left past it", async () => {
  const first = await Hush.launch("quit-floor", { cdp: false });
  await first.open(fixtures.url("/second"));
  await first.waitFor("the visit to /second", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
  expectQuit(await first.quit());
  const hush = await Hush.launch("quit-floor", { cdp: false, dir: first.dir });
  for (const path of ["/third", "/second"]) {
    await hush.open(fixtures.url(path));
    await hush.waitFor(`the visit to ${path}`, s => s.page?.url === fixtures.url(path) && !s.page.loading && s.page.title !== "");
  }
  const before = await rowsOf(hush);
  expectQuit(await hush.quit());
  const dir = historyDir(first.dir);
  const log = join(dir, "history.jsonl");
  expect(existsSync(log)).toBe(true);
  expect(readFileSync(log, "utf8")).toContain(fixtures.url("/third"));
  let next = await Hush.launch("quit-floor", { cdp: false, dir: first.dir });
  try {
    expect(await rowsOf(next)).toEqual(before);
  } finally {
    expectQuit(await next.quit());
  }
  const last = pastFloor(log, floorOf(next));
  next = await Hush.launch("quit-floor", { cdp: false, dir: first.dir });
  try {
    const urls = (await rowsOf(next)).map(r => r[0]);
    expect(urls).toContain(fixtures.url("/third"));
    expect(urls).toContain(last);
  } finally {
    expectQuit(await next.quit());
  }
  expect(existsSync(log)).toBe(false);
  const base = JSON.parse(readFileSync(join(dir, "profile.json"), "utf8")).history.map((p: any) => p.url);
  expect(base).toContain(fixtures.url("/third"));
  expect(base).toContain(last);
  next.dropProfile();
});

test("a torn last line costs only that line, and a bad line before it or a base that doesn't read moves the files aside and starts empty", async () => {
  const hush = await Hush.launch("quit-torn", { cdp: false });
  await hush.open(fixtures.url("/second"));
  await hush.waitFor("the visit", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
  // A site search lives only in the base, so the launch after a bad line still has it.
  const sites = (((await hush.call("debug.siteSearch", { add: ["Torn", "torn", "https://torn.example/?q=%s"] })) as any).sites as any[]);
  expectQuit(await hush.quit());
  const dir = historyDir(hush.dir);
  const log = join(dir, "history.jsonl");
  const kept = JSON.stringify({ page: { url: "https://torn.example/kept", title: "Kept", visits: 1, typed: 0, last: 785000000 } });
  writeFileSync(log, `${kept}\n{"page":{"url":"https://torn.example/lost","ti`);
  let next = await Hush.launch("quit-torn", { cdp: false, dir: hush.dir });
  let urls = (await rowsOf(next)).map(r => r[0]);
  expect(urls).toContain("https://torn.example/kept");
  expect(urls).toContain(fixtures.url("/second"));
  expect(urls).not.toContain("https://torn.example/lost");
  expect(next.log()).toContain("history of General: dropped a torn last line of history.jsonl");
  expect(existsSync(join(dir, "history.broken.jsonl"))).toBe(false);
  expectQuit(await next.quit());
  writeFileSync(log, `${kept}\nnot a record\n${kept}\n`);
  next = await Hush.launch("quit-torn", { cdp: false, dir: hush.dir });
  urls = (await rowsOf(next)).map(r => r[0]);
  expect(urls).not.toContain("https://torn.example/kept");
  expect(urls).not.toContain(fixtures.url("/second"));
  expect(next.log()).toContain("history of General: line 2 of history.jsonl doesn't read, so it and profile.json moved aside as .broken files and the history starts empty");
  expect(readFileSync(join(dir, "history.broken.jsonl"), "utf8")).toContain("not a record");
  expect(JSON.parse(readFileSync(join(dir, "profile.broken.json"), "utf8")).history.map((p: any) => p.url)).toContain(fixtures.url("/second"));
  expect((((await next.call("debug.siteSearch", {})) as any).sites as any[])).toEqual(sites);
  expectQuit(await next.quit());
  // A base that doesn't read moves aside, so the next save can't write over it.
  writeFileSync(join(dir, "profile.json"), "{\"history\": [");
  next = await Hush.launch("quit-torn", { cdp: false, dir: hush.dir });
  try {
    expect(next.log()).toContain("history of General: profile.json doesn't read, so it and history.jsonl moved aside as .broken files and the history starts empty");
    expect(readFileSync(join(dir, "profile.broken.json"), "utf8")).toBe("{\"history\": [");
  } finally {
    expectQuit(await next.quit());
    next.dropProfile();
  }
});

afterAll(() => fixtures.stop());
