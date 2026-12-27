import { afterAll, beforeAll, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";

// S47 archistory: Import from Arc… also copies each Arc profile's history, read from the test folder's Arc folder, into
// the Space that takes that profile first. Only the visits Chromium's History page shows come over, each with its time
// and typed count, and a later import copies only the visits Arc made since. A task hears which Spaces used a site from
// that history, and a launch with no sites.json reads each Space's history again when its profile loads. A quit during
// a copy waits for the batch in flight, so the mark never passes the stored visits or falls behind them, and a quit
// while the icons copy keeps the history copy from starting and loads no profile for an icon. The icons stage says how many
// icons it wrote, and where a quit stopped it. A kill during a copy leaves the mark on visits already on disk,
// and a batch the disk refuses stops the copy with the mark where it was.
const fixtures = serveFixtures();
const hello = fixtures.url("/hello");
const args = ["--hush-url", hello];
const day = 86400;
let hush: Hush;
let mcp: Mcp | undefined;
const arcDir = () => join(hush.dir, "Arc");
const usedNote = (where: string, spaces: string) => `note: the user used example.com in ${where}, so a sign-in it needs may be in ${spaces}. ` +
  "If a page lands signed out, start the job there rather than asking the user to sign in";

const tab = (id: string, parent: string, url: string) =>
  ({ id, parentID: parent, childrenIds: [], title: null, data: { tab: { savedURL: url, savedTitle: "" } } });
const box = (id: string, children: string[]) =>
  ({ id, parentID: null, childrenIds: children, title: null, data: { itemContainer: { containerType: { spaceItems: {} } } } });
const personal = { custom: { _0: { machineID: "m", directoryBasename: "Profile 1" } } };
const space = (id: string, title: string, pinned: string, unpinned: string, profile: unknown = { default: true }) =>
  ({ id, title, containerIDs: ["pinned", pinned, "unpinned", unpinned], profile });

function writeSidebar(more: string[] = [], mine: string[] = []) {
  const spaces = [space("s1", "General", "p1", "u1"), space("s2", "Campus", "p2", "u2"), space("s3", "Personal", "p3", "u3", personal)];
  const extra = more.map((url, i) => tab(`a${i}`, "p1", url)), own = mine.map((url, i) => tab(`c${i}`, "p3", url));
  const items = [
    box("p1", ["a", ...extra.map(t => t.id)]), box("u1", []), tab("a", "p1", fixtures.url("/second")), ...extra,
    box("p2", ["b"]), box("u2", []), tab("b", "p2", fixtures.url("/third")),
    box("p3", ["c", ...own.map(t => t.id)]), box("u3", []), tab("c", "p3", fixtures.url("/second?personal")), ...own,
  ];
  const root = { version: 1, sidebar: { containers: [{ global: {} }, {
    spaces: spaces.flatMap(s => [s.id, s]), items: items.flatMap(i => [i.id, i]), topAppsContainerIDs: [],
  }] } };
  mkdirSync(arcDir(), { recursive: true });
  writeFileSync(join(arcDir(), "StorableSidebar.json"), JSON.stringify(root));
}

// Chromium's flags: 0x10000000 starts a redirect chain and 0x20000000 ends one. Core types: 0 link, 1 typed,
// 3 subframe, 10 keyword generated.
const start = 0x10000000, end = 0x20000000;
const chromium = (daysAgo: number) => Math.round((Date.now() / 1000 - daysAgo * day + 11644473600) * 1e6);

function historyFile(profile: string) {
  const folder = join(arcDir(), "User Data", profile);
  mkdirSync(folder, { recursive: true });
  const db = new Database(join(folder, "History"), { create: true });
  db.run("CREATE TABLE IF NOT EXISTS urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT NULL, typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL)");
  db.run("CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL, from_visit INTEGER, transition INTEGER DEFAULT 0 NOT NULL, segment_id INTEGER, visit_duration INTEGER DEFAULT 0 NOT NULL)");
  return db;
}

function visit(db: Database, id: number, url: [number, string, string, boolean?], daysAgo: number, transition: number) {
  db.run("INSERT OR IGNORE INTO urls(id, url, title, last_visit_time, hidden) VALUES (?, ?, ?, ?, ?)", [url[0], url[1], url[2], chromium(daysAgo), url[3] ? 1 : 0]);
  db.run("INSERT INTO visits(id, url, visit_time, transition) VALUES (?, ?, ?, ?)", [id, url[0], chromium(daysAgo), transition]);
}

// Chromium records a link to a never-typed host with no known registry, like .test, as typed, so the fixture uses example.com.
const typed: [number, string, string] = [1, "https://typed.example.com/", "Typed Long Ago"];
const read: [number, string, string] = [2, "https://read.example.com/article", "Read Lately"];

function writeHistory() {
  const db = historyFile("Default");
  visit(db, 1, typed, 400, start | end | 1);
  visit(db, 2, [3, "https://frame.example.com/ad", "Frame"], 300, start | end | 3);
  visit(db, 3, [4, "https://t.example.com/abc", "Redirect"], 200, start);
  visit(db, 4, [5, "https://hidden.example.com/", "Hidden", true], 100, start | end);
  visit(db, 5, [6, "chrome://settings/", "Settings"], 50, start | end | 1);
  visit(db, 6, [7, "file:///tmp/notes.txt", "Notes"], 40, start | end | 1);
  visit(db, 7, [8, "https://kw.example.com/?q=x", "Keyword"], 30, start | end | 10);
  visit(db, 8, read, 3, start | end);
  db.close();
  const other = historyFile("Profile 1");
  visit(other, 1, [1, "https://personal.example.com/", "Personal Only"], 1, start | end | 1);
  other.close();
}

beforeAll(async () => {
  hush = await Hush.launch("archistory", { args });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  mcp?.kill();
  if (hush?.alive()) {
    const quit = await hush.quit();
    expectQuit(quit);
  }
  hush?.dropProfile();
});

const bar = (s: any) => s.commandBar;
const historyLines = () => hush.log().split("\n").filter(l => / arc history: /.test(l)).map(l => l.slice(24));
const iconLines = (log = hush.log()) => log.split("\n").filter(l => / arc icons: /.test(l)).map(l => l.slice(l.indexOf("arc icons:")));
// A mark belongs to a profile, since every Space on it shares the history.
const marks = () => {
  const path = join(hush.dir, "spaces.json");
  if (!existsSync(path)) return {};
  const file = JSON.parse(readFileSync(path, "utf8"));
  return Object.fromEntries(file.spaces.map((s: any) => [s.id, file.profiles?.[s.profile]?.arcHistory ?? null]));
};
// Each Space's profile also holds the pages the test itself loaded, so only the fixture's example.com sites count.
async function arcRows(space: string) {
  const { rows } = await hush.call("debug.history", { space }) as any;
  return rows.filter((r: any) => r.url.includes(".example.com/"))
    .map((r: any) => ({ url: r.url, title: r.title, visits: r.visits, typed: r.typed, daysAgo: Math.round((Date.now() / 1000 - r.last) / day) }))
    .sort((a: any, b: any) => a.url.localeCompare(b.url));
}

async function runImport() {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => bar(s).shown && bar(s).inField && bar(s).text === "");
  await hush.type("import from arc");
  const wanted = (r: any) => r?.kind === "command" && r.title === "Import from Arc…";
  let s = await hush.waitFor("the Import from Arc row", s => bar(s).rows.some(wanted));
  for (let i = 0; i < 8 && !wanted(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(wanted(bar(s).rows[bar(s).selected])).toBe(true);
  await hush.key("return");
  return hush.waitFor("the ask", s => s.ask?.focused);
}

async function importAndWait(copies: number) {
  await hush.key("return");
  await hush.waitFor("the history copy", () => historyLines().length === copies, 20000);
}

// A copy test's leftover marks and Arc visits would fail the next one, so each starts in a folder of its own.
async function fresh(more: string[] = []) {
  mcp?.kill();
  mcp = undefined;
  if (hush.alive()) expectQuit(await hush.quit());
  hush.dropProfile();
  hush = await Hush.launch("archistory", { args: [...args, ...more] });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
}

test("the ask says which Spaces take Arc's history", async () => {
  writeSidebar();
  writeHistory();
  const s = await runImport();
  expect(s.ask.message).toBe(
    "Arc's pinned tabs, folders and favorites go after each Space's own, and tabs a Space already pins stay out.\n\n" +
      "General: 1 tab and its history into General\nCampus: 1 tab into Campus\nPersonal: 1 tab and its history into Personal");
});

test("Import copies each profile's shown visits with their times into its first Space", async () => {
  await importAndWait(1);
  expect(historyLines()).toEqual(["arc history: 3 visits into 2 Spaces"]);
  const s = await hush.waitFor("the history toast", s => s.toast?.shown && s.toast.text.includes("history"));
  expect(s.toast.text).toBe("Copied 3 visits from Arc's history");
  expect(await arcRows("general")).toEqual([
    { url: read[1], title: read[2], visits: 1, typed: 0, daysAgo: 3 },
    { url: typed[1], title: typed[2], visits: 1, typed: 1, daysAgo: 400 },
  ]);
  expect(await arcRows("campus")).toEqual([]);
  expect(await arcRows("personal")).toEqual([{ url: "https://personal.example.com/", title: "Personal Only", visits: 1, typed: 1, daysAgo: 1 }]);
  const saved = marks();
  expect([saved.general, saved.campus, saved.personal]).toEqual([{ Default: 8 }, null, { "Profile 1": 1 }]);
});

test("a task in another Space hears which Spaces used a site in the copied history, newest first", async () => {
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const started = await mcp.tool("task_start", { name: "where", space: "campus", allow: ["example.com"] });
  expect(started.text).toStartWith("task where in campus, started\n" +
    `${usedNote("the Personal Space (yesterday) and the General Space (3 days ago)", "Personal or General")}\npages:\n`);
  const own = await mcp.tool("task_start", { name: "own", space: "personal", allow: ["personal.example.com", "read.example.com"] });
  expect(own.text).toStartWith("task own in personal, started\n" +
    "note: the user used read.example.com in the General Space (3 days ago), so a sign-in it needs may be in General. " +
    "If a page lands signed out, start the job there rather than asking the user to sign in\npages:\n");
  expect((await mcp.tool("task_end", { task: "own" })).text).toBe("ended own");
  expect((await mcp.tool("task_end", { task: "where" })).text).toBe("ended where");
});

test("the command bar suggests a page from Arc's history", async () => {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => bar(s).shown && bar(s).inField && bar(s).text === "");
  await hush.type("typed long");
  const s = await hush.waitFor("the history row", s => bar(s).rows.some((r: any) => r.kind === "history" && r.target?.url === typed[1]));
  await hush.capture("archistory-bar");
  expect(s.space).toBe("general");
  await hush.key("escape");
  await hush.waitFor("the command bar gone", s => !bar(s).shown);
});

test("a second import copies nothing, and a third copies only Arc's newer visit", async () => {
  await runImport();
  await importAndWait(2);
  expect(historyLines()[1]).toBe("arc history: 0 visits into 0 Spaces");
  expect((await arcRows("general")).map((r: any) => r.visits)).toEqual([1, 1]);

  const db = historyFile("Default");
  visit(db, 9, read, 0, start | end);
  db.close();
  await runImport();
  await importAndWait(3);
  expect(historyLines()[2]).toBe("arc history: 1 visits into 1 Spaces");
  expect((await arcRows("general")).map((r: any) => [r.url, r.visits, r.daysAgo])).toEqual([[read[1], 2, 0], [typed[1], 1, 400]]);
  expect(marks().general).toEqual({ Default: 9 });
});

test("a launch with no sites.json reads a Space's history again once its profile loads", async () => {
  mcp?.kill();
  const quit = await hush.quit();
  expectQuit(quit);
  rmSync(join(hush.dir, "sites.json"));
  hush = await Hush.launch("archistory", { args, dir: hush.dir });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  // Personal's profile has not loaded in this launch, so only General's history is known.
  const first = await mcp.tool("task_start", { name: "again", space: "campus", allow: ["example.com"] });
  expect(first.text).toStartWith(`task again in campus, started\n${usedNote("the General Space (today)", "General")}\npages:\n`);
  const spaces = (await hush.state()).spaces.map((s: any) => s.id);
  await hush.key(String(spaces.indexOf("personal") + 1), "ctrl");
  await hush.waitFor("Personal", s => s.space === "personal");
  const second = await mcp.tool("task_start", { name: "again", space: "campus", allow: ["example.com"] });
  expect(second.text).toStartWith("task again in campus, resumed\n" +
    `${usedNote("the General Space (today) and the Personal Space (yesterday)", "General or Personal")}\npages:\n`);
  expect((await mcp.tool("task_end", { task: "again" })).text).toBe("ended again");
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

test("a quit during a copy leaves the mark on the stored visits, and the next import copies the rest once", async () => {
  // Three batches of 2000, and the hold keeps each after the first waiting with its visits added, so the quit lands inside the second with one more to come.
  await fresh(["--hush-arc-history-hold", "30"]);
  writeSidebar();
  const bulk = 6000, first = 1, last = first + bulk - 1;
  const db = historyFile("Default");
  db.run("BEGIN");
  for (let v = first; v <= last; v++) visit(db, v, [100 + (v % 1000), `https://bulk.example.com/${v % 1000}`, `Bulk ${v % 1000}`], 2 + v / day, start | end);
  db.run("COMMIT");
  db.close();
  const stored = async () => ((await hush.call("debug.history", { space: "general" }) as any).rows as any[])
    .filter(r => r.url.startsWith("https://bulk.example.com/")).reduce((n, r) => n + r.visits, 0);
  await runImport();
  await hush.key("return");
  await hush.waitFor("the first batch marked", () => marks().general?.Default >= first, 20000);
  await hush.waitFor("the second batch held", () => hush.log().includes(" arc history: holds a batch 30.0 s with its visits added"));
  const quit = await hush.quit();
  expectQuit(quit);
  const mark = marks().general.Default;
  expect(mark).toBeLessThan(last);
  hush = await Hush.launch("archistory", { args, dir: hush.dir });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
  expect(await stored()).toBe(mark - first + 1);
  expect(hush.log()).toContain("quit: the Arc history copy ends its batch first");
  const copies = historyLines().length;
  await runImport();
  await importAndWait(copies + 1);
  expect(historyLines().at(-1)).toBe(`arc history: ${last - mark} visits into 1 Spaces`);
  expect(await stored()).toBe(bulk);
  expect(marks().general).toEqual({ Default: last });
});

const red = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAKklEQVR4nGO4o6FBU8QwasGoBaMWjFowasGoBaMWjFowasGoBaMWDBULAIahsD2ItTF0AAAAAElFTkSuQmCC", "base64");

// Arc's Personal profile saw an icon on another page of the fixture host.
function writeFavicons() {
  const db = new Database(join(arcDir(), "User Data", "Profile 1", "Favicons"), { create: true });
  db.run("CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER, page_url_type INTEGER DEFAULT 0)");
  db.run("CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER DEFAULT 1)");
  db.run("CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0, image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0)");
  db.run("INSERT INTO favicons VALUES (1, ?, 1)", [fixtures.url("/favicon.ico")]);
  db.run("INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES (1, ?, 32, 32)", [red]);
  db.run("INSERT INTO icon_mapping(page_url, icon_id) VALUES (?, 1)", [fixtures.url("/elsewhere")]);
  db.close();
}

test("a quit while the icons copy keeps the history copy from starting and loads no profile for an icon, and the next import copies those visits", async () => {
  await fresh();
  writeSidebar();
  writeHistory();
  await runImport();
  await importAndWait(1);
  const mark = marks().general.Default, late = 5;
  const db = historyFile("Default");
  for (let v = mark + 1; v <= mark + late; v++) visit(db, v, [5000, "https://late.example.com/", "Late"], 1, start | end);
  db.close();
  // General's icons read first and wait on a FIFO until the quit, so Personal's, which read at once, come back after the quit began.
  writeSidebar([fixtures.url("/second?late")], [fixtures.url("/third?late")]);
  writeFavicons();
  const stored = async () => ((await hush.call("debug.history", { space: "general" }) as any).rows as any[])
    .filter(r => r.url === "https://late.example.com/").reduce((n, r) => n + r.visits, 0);
  let quit = await hush.quit();
  expectQuit(quit);
  // The close gap keeps the engine's run loop turning for 2 s after the quit, so a history copy that started then shows in the log.
  hush = await Hush.launch("archistory", { args: [...args, "--hush-close-gap", "2"], dir: hush.dir });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
  // A FIFO holds SQLite's open until a writer comes, so the import waits in its icon stage.
  const favicons = join(arcDir(), "User Data", "Default", "Favicons");
  const count = (text: string) => hush.log().split("\n").filter(l => l.includes(text)).length;
  const imported = "arc import: 2 tabs into 2 Spaces", imports = count(imported);
  let writer: ReturnType<typeof Bun.spawn> | undefined;
  // A failed check must still take the FIFO away, or every later import waits on it.
  try {
    expect(Bun.spawnSync(["mkfifo", favicons]).exitCode).toBe(0);
    await runImport();
    await hush.key("return");
    await hush.waitFor("the new tabs imported", () => count(imported) === imports + 1);
    await hush.state();
    expect(hush.log().split(imported).at(-1)).not.toContain(" arc icons: ");
    // SQLite's open gives up once a writer comes and goes, so the writer comes only once the engine starts its quit.
    const waitForQuit = 'until [ "$(/usr/bin/grep -c " shutdown: closing " "$0")" -gt "$2" ]; do sleep 0.05; done; : > "$1"';
    writer = Bun.spawn(["/bin/sh", "-c", waitForQuit, join(hush.dir, "hush.log"), favicons, String(count(" shutdown: closing "))]);
    quit = await hush.quit();
  } finally {
    writer?.kill();
    rmSync(favicons, { force: true });
  }
  expectQuit(quit);
  const afterQuit = hush.log().split(" shutdown: closing ").at(-1)!;
  expect(afterQuit).not.toContain(" arc history: ");
  expect(afterQuit).not.toContain(" profile ready: Personal");
  // The close gap keeps the run loop turning, so Personal's read comes back inside the quit and the stage says where it stopped.
  expect(iconLines(afterQuit)).toEqual(['arc icons: unreadable Favicons for Default: Unreadable(reason: "unable to open database file")',
    "arc icons: the quit stopped the copy at 0 of 2 tabs"]);
  expect(marks().general).toEqual({ Default: mark });
  hush = await Hush.launch("archistory", { args, dir: hush.dir });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
  expect(await stored()).toBe(0);
  // The next import needs a bare tab to fill, so one more Personal tab takes its icon from Arc's Favicons by its host.
  writeSidebar([fixtures.url("/second?late")], [fixtures.url("/third?late"), fixtures.url("/third?again")]);
  const copies = historyLines().length, icons = iconLines().length;
  await runImport();
  await importAndWait(copies + 1);
  expect(iconLines().slice(icons)).toEqual(["arc icons: 1 of 1 tabs"]);
  expect(historyLines().at(-1)).toBe(`arc history: ${late} visits into 1 Spaces`);
  expect(await stored()).toBe(late);
  expect(marks().general).toEqual({ Default: mark + late });
});

test("a batch the disk refuses stops the copy and moves no mark", async () => {
  await fresh();
  writeSidebar();
  writeHistory();
  const general = JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === "general").profile;
  const folder = join(hush.dir, "User Data", general), log = join(folder, "history.jsonl");
  // The starter site searches write a new base and drop the log, so the log is locked only after that.
  await hush.waitFor("the first base", () => existsSync(join(folder, "profile.json")));
  await hush.waitFor("the first compaction", () => hush.log().includes(" history of General compacted: "));
  if (!existsSync(log)) writeFileSync(log, "");
  chmodSync(log, 0o444);
  await runImport();
  await hush.key("return");
  await hush.waitFor("the copy stopped", () => hush.log().includes(" arc history: General's profile didn't store a batch, so the copy stopped after 0 visits"));
  expect(marks().general).toBeNull();
  chmodSync(log, 0o644);
  const failed = hush.log().split("\n").filter(line => line.includes(" FAIL history log write failed for General: ")).length;
  expect(failed).toBeGreaterThan(0);
  expectQuit(await hush.quit(), { failLines: Array(failed).fill(expect.stringMatching(/^FAIL history log write failed for General: /)) });
  expect(readFileSync(log, "utf8")).toContain(typed[1]);
});

test("a kill during a copy leaves the mark on visits already on disk, and the next import copies the rest", async () => {
  // Each history write waits 1 s, so a mark that ran ahead of its batch's write passes the visits on disk.
  await fresh(["--hush-save-gap=1"]);
  writeSidebar();
  const bulk = 10000, first = 1, last = first + bulk - 1;
  const db = historyFile("Default");
  db.run("BEGIN");
  for (let v = first; v <= last; v++) visit(db, v, [20000 + (v % 1000), `https://kill.example.com/${v % 1000}`, `Kill ${v % 1000}`], 1 + (v - first) / day, start | end);
  db.run("COMMIT");
  db.close();
  const stored = async () => ((await hush.call("debug.history", { space: "general" }) as any).rows as any[])
    .filter(r => r.url.startsWith("https://kill.example.com/")).reduce((n, r) => n + r.visits, 0);
  await runImport();
  await hush.key("return");
  await hush.waitFor("the mark past the first batch", () => marks().general?.Default > first + 1999, 20000);
  process.kill(-hush.pid, "SIGKILL");
  for (let i = 0; i < 100 && hush.alive(); i++) await Bun.sleep(50);
  expect(hush.alive()).toBe(false);
  const mark = marks().general.Default;
  hush = await Hush.launch("archistory", { args, dir: hush.dir });
  await hush.waitFor("the start tab", s => s.space === "general" && s.page?.title === "Hello" && !s.page.loading);
  const kept = await stored();
  expect(kept).toBeGreaterThanOrEqual(mark - first + 1);
  expect(mark).toBeLessThan(last);
  // A kill after a batch's write and before its mark leaves that batch on disk, so the next import adds it a second time.
  const copies = historyLines().length;
  await runImport();
  await importAndWait(copies + 1);
  expect(historyLines().at(-1)).toBe(`arc history: ${last - mark} visits into 1 Spaces`);
  expect(await stored()).toBe(bulk + kept - (mark - first + 1));
  expect(marks().general).toEqual({ Default: last });
});
