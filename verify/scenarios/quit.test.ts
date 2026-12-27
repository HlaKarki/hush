import { afterAll, expect, test } from "bun:test";
import { appendFileSync, chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S2 quit: every way out ends in exit 0 within 5 s, with no crash report and no stall. Cmd+Q asks first, so the key quits on a second press within 4 s.
// A quit right after a visit keeps the visit for the next launch, and so does a title a page sets while it closes.
// Hush keeps history as a base and a log of changes: a quit leaves a log under the floor for the next launch and folds a larger one,
// a kill inside a compaction keeps each page once, and a line that doesn't read costs only itself. A base that doesn't read moves
// both files aside, a file Hush can't open stays as it is until an all time delete, a failed write lands with the next one, and a
// history delete takes the .broken files too and leaves no line in the log. A Space's history loads while the window keeps answering,
// and a quit or a delete of the Space during that load makes no profile.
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

const record = (url: string, title: string) => JSON.stringify({ page: { url, title, visits: 1, typed: 0, last: 785000000 } }) + "\n";

// General and Campus on profile folders the test writes itself, so a check starts from exact files and needs no launch to make them.
function seeded(name: string, files: { Default?: Record<string, string>; Campus?: Record<string, string> }) {
  const dir = join(runDir, `${name}-${Math.random().toString(36).slice(2, 6)}`);
  mkdirSync(dir, { recursive: true });
  const spaces = [{ id: "general", name: "General", sites: [], profile: "Default" }, { id: "campus", name: "Campus", sites: [], profile: "Campus" }];
  writeFileSync(join(dir, "spaces.json"), JSON.stringify({ version: 2, spaces }));
  for (const [folder, held] of Object.entries(files)) {
    mkdirSync(join(dir, "User Data", folder), { recursive: true });
    for (const [file, text] of Object.entries(held)) writeFileSync(join(dir, "User Data", folder, file), text);
  }
  return dir;
}

const base = (...urls: string[]) => JSON.stringify({ history: urls.map(url => ({ url, title: "Base", visits: 1, typed: 0, last: 785000000 })), searches: [], zooms: {} });

test("a torn last line and a bad line before it each cost only that line", async () => {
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
  const bad = `${kept}\nnot a record\n${record("https://torn.example/after", "After")}`;
  writeFileSync(log, bad);
  next = await Hush.launch("quit-torn", { cdp: false, dir: hush.dir });
  const sides = ["https://torn.example/kept", "https://torn.example/after", fixtures.url("/second")];
  expect((await rowsOf(next)).map(r => r[0])).toEqual(expect.arrayContaining(sides));
  expect(next.log()).toContain("history of General: lines of history.jsonl that don't read: 1 skipped, 2 kept, and a copy of the file is at history.broken.jsonl");
  expect((((await next.call("debug.siteSearch", {})) as any).sites as any[])).toEqual(sites);
  expectQuit(await next.quit());
  expect(readFileSync(join(dir, "history.broken.jsonl"), "utf8")).toBe(bad);
  // The rows went into a new base, so the bad line can't be read a second time.
  expect(existsSync(log)).toBe(false);
  expect(JSON.parse(readFileSync(join(dir, "profile.json"), "utf8")).history.map((p: any) => p.url)).toEqual(expect.arrayContaining(sides));
  hush.dropProfile();
});

// Deletes history and cached files from the dialog and answers the toast that follows.
async function deleted(hush: Hush, range: string): Promise<string> {
  const asks = (s: any, range: string) => s.ask?.title === "Delete Browsing Data" && s.ask.data.range === range && s.ask.data.history && s.ask.data.ready;
  await hush.key("delete", "cmd", "shift");
  const s = await hush.waitFor("the delete dialog", s => asks(s, "Last Hour"));
  if (range !== "Last Hour") {
    await hush.menu(...center(s.ask.data.rangeFrame), range);
    await hush.waitFor(range, s => asks(s, range));
  }
  await hush.key("delete", "cmd");
  return (await hush.waitFor("the delete's toast", s => s.ask === null && s.toast.shown && s.toast.text.includes("elete"))).toast.text;
}

test("a base that doesn't read moves aside with its log and leaves an earlier .broken file alone, and a history delete removes them all", async () => {
  const dir = seeded("quit-aside", { Default: { "profile.json": "{\"history\": [", "history.jsonl": record("https://log.example/", "Log"), "history.broken.jsonl": "an earlier one" } });
  const folder = join(dir, "User Data", "Default");
  const asides = () => Object.fromEntries(readdirSync(folder).filter(f => f.includes(".broken")).sort().map(f => [f, readFileSync(join(folder, f), "utf8")]));
  const hush = await Hush.launch("quit-aside", { cdp: false, dir });
  try {
    expect(hush.log()).toContain("history of General: profile.json doesn't read, so it and history.jsonl moved aside as .broken files and the history starts empty");
    expect(asides()).toEqual({ "history.broken.jsonl": "an earlier one", "history.broken.2.jsonl": record("https://log.example/", "Log"), "profile.broken.2.json": "{\"history\": [" });
    await hush.open(fixtures.url("/second"));
    await hush.waitFor("the visit", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
    expect(await deleted(hush, "Last Hour")).toBe("Deleted the last hour of history and cached files");
    expect(asides()).toEqual({});
  } finally {
    expectQuit(await hush.quit());
  }
  // The delete went into a new base and left no line of its own, so a damaged line can't bring the page back.
  expect(existsSync(join(folder, "history.jsonl"))).toBe(false);
  expect(JSON.parse(readFileSync(join(folder, "profile.json"), "utf8")).history).toEqual([]);
  hush.dropProfile();
});

test("a history file Hush can't open stays as it is, and that launch writes no history", async () => {
  const dir = seeded("quit-unreadable", { Default: { "profile.json": base("https://base.example/"), "history.jsonl": record("https://log.example/", "Log") } });
  const files = ["profile.json", "history.jsonl"].map(f => join(dir, "User Data", "Default", f));
  const read = () => files.map(f => readFileSync(f, "utf8"));
  const before = read();
  chmodSync(files[0]!, 0);
  // A relaunch on the same folder adds to the same log, so the second quit reads these lines too.
  const failLines = [expect.stringMatching(/^FAIL history of General: profile\.json can't be opened or moved \(.+\), so it stays and this launch saves no history$/),
    "FAIL history of General: this launch couldn't read the history on disk, so the delete left it there"];
  const hush = await Hush.launch("quit-unreadable", { cdp: false, dir });
  try {
    await hush.open(fixtures.url("/second"));
    await hush.waitFor("the visit", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
    const urls = (await rowsOf(hush)).map(r => r[0]);
    expect(urls).toEqual(expect.arrayContaining(["https://log.example/", fixtures.url("/second")]));
    expect(await deleted(hush, "Last Hour")).toBe("Couldn't delete the saved history");
  } finally {
    // The quit could write from here on, so files that still match show it kept its hands off.
    chmodSync(files[0]!, 0o644);
    expectQuit(await hush.quit(), { failLines });
  }
  expect(read()).toEqual(before);
  const again = await Hush.launch("quit-unreadable", { cdp: false, dir });
  try {
    const urls = (await rowsOf(again)).map(r => r[0]);
    expect(urls).toEqual(expect.arrayContaining(["https://base.example/", "https://log.example/"]));
    expect(urls).not.toContain(fixtures.url("/second"));
  } finally {
    expectQuit(await again.quit(), { failLines });
    again.dropProfile();
  }
});

test("an all time delete takes a history file Hush can't open, and that launch keeps the site searches and saves history again", async () => {
  const torn = { name: "Torn", keyword: "torn" };
  const saved = JSON.stringify({ ...JSON.parse(base("https://base.example/")), searches: [["Torn", "torn", "https://torn.example/?q=%s"]] });
  const dir = seeded("quit-delete", { Default: { "profile.json": saved, "history.jsonl": record("https://log.example/", "Log") } });
  chmodSync(join(dir, "User Data", "Default", "history.jsonl"), 0);
  const failLines = [expect.stringMatching(/^FAIL history of General: history\.jsonl can't be opened \(.+\), so it stays and this launch saves no history$/)];
  const hush = await Hush.launch("quit-delete", { cdp: false, dir });
  try {
    expect((await rowsOf(hush)).map(r => r[0])).toContain("https://base.example/");
    expect(await deleted(hush, "All Time")).toBe("Deleted all history and cached files");
    await hush.open(fixtures.url("/second"));
    await hush.waitFor("the visit", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
  } finally {
    expectQuit(await hush.quit(), { failLines });
  }
  const again = await Hush.launch("quit-delete", { cdp: false, dir });
  try {
    expect((await rowsOf(again)).map(r => r[0])).toEqual([fixtures.url("/second")]);
    expect(((await again.call("debug.siteSearch", {})) as any).sites).toContainEqual(torn);
  } finally {
    expectQuit(await again.quit(), { failLines });
    again.dropProfile();
  }
});

test("an all time delete says so when its write fails", async () => {
  const dir = seeded("quit-refused", { Default: { "profile.json": base("https://base.example/") } });
  const folder = join(dir, "User Data", "Default");
  // The first launch adds the starter site searches, which writes the base, so the only write left for the next one is the delete's.
  const first = await Hush.launch("quit-refused", { cdp: false, dir });
  expectQuit(await first.quit());
  writeFileSync(join(folder, "history.jsonl"), record("https://log.example/", "Log"));
  const hush = await Hush.launch("quit-refused", { cdp: false, dir });
  let toast, kept, quit;
  try {
    expect((await rowsOf(hush)).map(r => r[0])).toEqual(["https://base.example/", "https://log.example/"]);
    // The log still takes a line in a folder that refuses writes, and only the new base fails, so the old base keeps its pages.
    chmodSync(folder, 0o555);
    toast = await deleted(hush, "All Time");
    kept = JSON.parse(readFileSync(join(folder, "profile.json"), "utf8")).history.map((p: any) => p.url);
  } finally {
    chmodSync(folder, 0o755);
    quit = await hush.quit();
  }
  expect(toast).toBe("Couldn't delete the saved history");
  expect(kept).toEqual(["https://base.example/"]);
  expectQuit(quit, { failLines: [expect.stringMatching(/^FAIL history base write failed for General: /)] });
  hush.dropProfile();
});

test("a visit whose write failed lands with the next write that works", async () => {
  const dir = seeded("quit-owed", { Default: { "profile.json": base("https://base.example/"), "history.jsonl": record("https://log.example/", "Log") } });
  const log = join(dir, "User Data", "Default", "history.jsonl");
  const failed = () => hush.log().split("\n").filter(line => line.includes(" FAIL history log write failed for General: ")).length;
  // The first launch adds the starter site searches, which folds the log, so the failed write waits for the one after it.
  const first = await Hush.launch("quit-owed", { cdp: false, dir });
  expectQuit(await first.quit());
  writeFileSync(log, record("https://log.example/again", "Log"));
  chmodSync(log, 0o444);
  const hush = await Hush.launch("quit-owed", { cdp: false, dir });
  try {
    await hush.open(fixtures.url("/second"));
    await hush.waitFor("the failed write", () => failed() > 0);
    expect(readFileSync(log, "utf8")).toBe(record("https://log.example/again", "Log"));
    chmodSync(log, 0o644);
  } finally {
    const quit = await hush.quit();
    expectQuit(quit, { failLines: Array(failed()).fill(expect.stringMatching(/^FAIL history log write failed for General: /)) });
  }
  const lines = readFileSync(log, "utf8").trimEnd().split("\n").map(line => JSON.parse(line).page.url);
  expect(lines[0]).toBe("https://log.example/again");
  expect(lines).toContain(fixtures.url("/second"));
  hush.dropProfile();
});

const campusHistory = { "profile.json": base("https://base.example/"), "history.jsonl": record("https://log.example/", "Log") };
// Longer than any test runs, so only debug.endLoadGap or the quit ends a held load.
const loadGap = "--hush-load-gap=600";
const campusHeld = (hush: Hush) => hush.log().includes(" history of Campus holds its load ");
const campusReady = (hush: Hush) => hush.log().includes(" profile ready: Campus ");

test("the window that shows answers while another Space's history loads, and that Space opens with it", async () => {
  const dir = seeded("quit-load", { Campus: campusHistory });
  const hush = await Hush.launch("quit-load", { cdp: false, dir, args: [loadGap] });
  try {
    await hush.key("2", "ctrl");
    await hush.waitFor("the held load", () => campusHeld(hush));
    await hush.open(fixtures.url("/second"));
    const s = await hush.waitFor("a page opened during the load", s => s.page?.url === fixtures.url("/second") && s.page.title === "Second");
    expect({ space: s.space, ready: campusReady(hush) }).toEqual({ space: "general", ready: false });
    await hush.call("debug.endLoadGap");
    await hush.waitFor("Campus", s => s.space === "campus");
    const rows = ((await hush.call("debug.history", { space: "campus" })) as any).rows.map((r: any) => r.url);
    expect(rows).toEqual(expect.arrayContaining(["https://base.example/", "https://log.example/"]));
  } finally {
    expectQuit(await hush.quit());
    hush.dropProfile();
  }
});

test("a quit while a Space's history loads leaves its folder as it was", async () => {
  const dir = seeded("quit-midload", { Campus: campusHistory });
  const folder = join(dir, "User Data", "Campus");
  // The quit ends the held load, and the close gap keeps the run loop turning 2 s after that, so the load comes back inside the quit.
  const hush = await Hush.launch("quit-midload", { cdp: false, dir, args: [loadGap, "--hush-close-gap", "2"] });
  await hush.key("2", "ctrl");
  await hush.waitFor("the held load", () => campusHeld(hush));
  expectQuit(await hush.quit());
  expect(campusReady(hush)).toBe(false);
  expect(Object.fromEntries(readdirSync(folder).map(f => [f, readFileSync(join(folder, f), "utf8")]))).toEqual(campusHistory);
  hush.dropProfile();
});

test("a Space deleted while its history loads leaves no folder", async () => {
  const dir = seeded("quit-gone", { Campus: campusHistory });
  const hush = await Hush.launch("quit-gone", { cdp: false, dir, args: [loadGap] });
  try {
    const s = await hush.state();
    await hush.key("2", "ctrl");
    await hush.waitFor("the held load", () => campusHeld(hush));
    await hush.menu(...center(s.sidebar.spaces.find((b: any) => b.id === "campus").frame), "Delete Space…");
    await hush.waitFor("the delete ask", s => s.ask?.title === "Delete Campus?" && s.ask.focused);
    await hush.key("delete", "cmd");
    await hush.waitFor("Campus gone", s => !s.spaces.some((one: any) => one.id === "campus"));
    await hush.call("debug.endLoadGap");
    await hush.waitFor("the load's end", () => hush.log().includes(" history of Campus: its Space's delete came during the load, so no profile was made"));
    expect({ space: (await hush.state()).space, ready: campusReady(hush), folder: existsSync(join(dir, "User Data", "Campus")) })
      .toEqual({ space: "general", ready: false, folder: false });
  } finally {
    expectQuit(await hush.quit());
    hush.dropProfile();
  }
});

afterAll(() => fixtures.stop());
