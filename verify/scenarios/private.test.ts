import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center } from "../lib/sidebar";

// S42 private window: Shift+Cmd+N opens a full BrowserWindow on the private profile of each Space, always dark, with the
// sidebar, command bar, pins and folders of a main window, and a quiet Private label at the top of its sidebar. Each Space starts
// empty. Its cookies stay out of the Space and are gone once the last private window closes, its pages leave no history,
// a link it opens in a new tab becomes a tab in the same window, and the page menu opens a link in a private window.
// It has no Ask Claude, no lending and no agent task, and Claude's tabs_list never lists its tabs. Nothing it holds reaches
// tabs.json, so a pin and a folder made in it are gone after it closes and the file is byte-identical. Its loads, pop-ups,
// dialogs, downloads and self-closes log with "a private page" where a tab's lines name the host and the file.
const fixtures = serveFixtures();
const port = new URL(fixtures.url("/")).port;
const host = `127.0.0.1:${port}`;
let hush: Hush;
let mcp: Mcp;

beforeAll(async () => {
  hush = await Hush.launch("private", { args: ["--hush-url", fixtures.url("/jar"), "--host-resolver-rules=MAP privmark.test 127.0.0.1,MAP tabmark.test 127.0.0.1"] });
  await hush.waitFor("the jar tab", s => s.page?.title === "Jar empty");
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
});

afterAll(async () => {
  await mcp.close();
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const privates = (s: any) => s.windows.map((w: any, i: number) => ({ ...w, i })).filter((w: any) => w.kind === "private");
const lastPrivate = (s: any) => privates(s).at(-1);
const savedTabs = () => readFileSync(join(hush.dir, "tabs.json"));

async function newPrivate() {
  const count = privates(await hush.state()).length;
  await hush.key("N", "cmd", "shift");
  // The window lists before its private profile is ready, so it counts as open once it shows a Space.
  const s = await hush.waitFor("a new private window", s => privates(s).length === count + 1 && lastPrivate(s).space != null);
  return lastPrivate(s).i as number;
}

// Cmd+T in the window opens its command bar, and the typed address opens a tab in its own sidebar.
async function load(win: number, url: string, title: string) {
  const w = hush.window(win);
  await w.key("t", "cmd");
  await hush.waitFor("the private command bar", s => s.windows[win].commandBar.shown && s.windows[win].commandBar.inField);
  await w.type(url);
  await w.key("return");
  return hush.waitFor(`${title} in private window ${win}`, s => s.windows[win].page?.title === title && !s.windows[win].page.loading);
}

async function closeWindow(win: number) {
  const count = (await hush.state()).windows.length;
  await hush.window(win).key("w", "cmd", "shift");
  await hush.waitFor("the window closed", s => s.windows.length === count - 1);
}

test("Shift+Cmd+N opens a dark window with a sidebar, an empty Space and a Private label, and its cookie stays out of the Space", async () => {
  const timed = () => hush.log().split("\n").filter(l => /^\d{4}-\d\d-\d\d \S+ page loaded (?!a private page)/.test(l)).length;
  const before = timed();
  expect(before).toBeGreaterThan(0);
  const win = await newPrivate();
  let s = await hush.state();
  expect(s.windows).toHaveLength(2);
  const w = s.windows[win];
  expect([w.kind, w.title, w.space, w.askShown]).toEqual(["private", "Private", "general", false]);
  expect(w.appearance).toContain("DarkAqua");
  expect(w.sidebar.privateLabel.w).toBeGreaterThan(0);
  expect(w.tabs.general.open).toEqual([]);
  expect(s.windows[0].kind).toBe("main");
  await hush.window(win).capture("private-empty");

  await load(win, fixtures.url("/bake"), "Baked");
  s = await load(win, fixtures.url("/jar"), "Jar crumb=1");
  expect(s.windows[win].tabs.general.open).toHaveLength(2);
  const row = s.windows[win].sidebar.rows.find((r: any) => r.title === "Jar crumb=1");
  expect(row).toBeTruthy();
  await hush.window(win).capture("private-with-tabs");
  // A tab's load times go to the log with its host, and a private tab's line names none.
  expect(timed()).toBe(before);

  await hush.key("r", "cmd");
  s = await hush.waitFor("the Space's jar reloaded", s => s.page?.title === "Jar empty" && !s.page.loading);
  expect(timed()).toBe(before + 1);
  expect(open(s)).toHaveLength(1);
});

test("the command bar opens in the private window, and a new tab link becomes a tab in the same window", async () => {
  const win = lastPrivate(await hush.state()).i;
  const w = hush.window(win);
  await w.key("t", "cmd");
  let s = await hush.waitFor("the private command bar", s => s.windows[win].commandBar.shown && s.windows[win].commandBar.inField);
  expect(s.windows[0].commandBar.shown).toBe(false);
  await w.type("quillask words");
  s = await hush.waitFor("the typed row", s => s.windows[win].commandBar.rows.some((r: any) => r.title === "quillask words"));
  expect(s.windows[win].commandBar.rows.filter((r: any) => r.kind === "ask" || r.kind === "script")).toEqual([]);
  await w.capture("private-command-bar");
  await w.key("escape");
  await hush.waitFor("the bar gone", s => !s.windows[win].commandBar.shown);

  const page = s.windows[win].page.frame;
  await w.click(page.x + page.w / 2, page.y + page.h / 4);
  s = await hush.waitFor("Third in the same private window", s => s.windows[win].page?.url === fixtures.url("/third") && !s.windows[win].page.loading);
  expect(s.windows).toHaveLength(2);
  expect(s.windows[win].tabs.general.open).toHaveLength(3);
  expect(open(s)).toHaveLength(1);
});

test("a pin and a folder made in a private window are gone after it closes, tabs.json is byte-identical, and Claude lists none of its tabs", async () => {
  const win = lastPrivate(await hush.state()).i;
  const w = hush.window(win);
  const before = savedTabs();
  let s = await hush.state();
  const jar = s.windows[win].sidebar.rows.find((r: any) => r.title === "Jar crumb=1");
  await w.menu(...center(jar.frame), "Pin Tab");
  s = await hush.waitFor("a pinned tab in the private window", s => s.windows[win].tabs.general.pinned.length === 1);
  await w.menu(...center(s.windows[win].sidebar.rows.find((r: any) => r.title === "Jar crumb=1").frame), "New Folder");
  s = await hush.waitFor("the folder's name field", s => s.windows[win].sidebar.folders[0]?.renaming);
  await w.type("Secret");
  await w.key("return");
  s = await hush.waitFor("the folder named", s => s.windows[win].tabs.general.folders[0]?.name === "Secret");
  expect(open(s)).toHaveLength(1);
  expect(s.tabs.general.pinned).toEqual([]);

  const listed = await mcp.tool("tabs_list", {});
  expect(listed.isError).toBe(false);
  for (const leak of ["Secret", fixtures.url("/third"), "Third", "Baked", "crumb=1"]) expect(listed.text).not.toContain(leak);

  await new Promise(r => setTimeout(r, 1500));
  expect(savedTabs().equals(before)).toBe(true);

  await closeWindow(win);
  expect(savedTabs().equals(before)).toBe(true);
  expect(hush.log()).toContain("private profile dropped for");
  await newPrivate();
  s = await hush.state();
  const again = lastPrivate(s);
  expect(again.tabs.general.open).toEqual([]);
  expect(again.tabs.general.pinned).toEqual([]);
  expect(again.tabs.general.folders).toEqual([]);
  await closeWindow(again.i);
});

test("closing every private window drops its cookies, and history keeps only the Space's pages", async () => {
  let win = await newPrivate();
  await load(win, fixtures.url("/jar"), "Jar empty");
  await closeWindow(win);

  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second in the Space", s => s.page?.title === "Second" && open(s).length === 2);
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type(`${host}/`);
  // One answer lists the Space's own visit, so the same answer is where a private visit would show.
  const s = await hush.waitFor("a history row for Second", s =>
    s.commandBar.rows.some((r: any) => r.kind === "history" && r.target.url === fixtures.url("/second")));
  expect(s.commandBar.rows.filter((r: any) => r.target.url?.endsWith("/bake") || r.title === "Baked")).toEqual([]);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
});

async function visit(url: string, file: string, sheet: (s: any) => any, key: (name: string) => Promise<unknown>, rows: (s: any) => any[]) {
  const page = await hush.waitForPage("the marked page", p => p.url() === url, 15000);
  await page.evaluate(() => { document.title = "Quillmark Title"; });
  await page.evaluate(() => { setTimeout(() => alert("quill"), 0); });
  await hush.waitFor("the alert", s => sheet(s)?.message === "quill");
  await key("escape");
  await hush.waitFor("the alert answered", s => !sheet(s));
  const closed = hush.log().split("page closed itself").length;
  await page.evaluate(() => { window.open("/popped", "_blank", "width=420,height=320"); });
  await hush.waitFor("the pop-up closed itself", () => hush.log().split("page closed itself").length > closed, 15000);
  await page.evaluate(path => { location.href = path; }, `/files/${file}`);
  await hush.waitFor("the download done", s => rows(s).some((r: any) => r.name === file && r.state === "done"), 15000);
}

test("a private window's load, alert, pop-up, download and self-close log no host, title or file, where a tab's keep theirs", async () => {
  const start = hush.log().split("\n").length - 1;
  const lines = () => hush.log().split("\n").slice(start);
  const privateURL = `http://privmark.test:${port}/hello`;
  const win = await newPrivate();
  await load(win, privateURL, "Hello");
  await visit(privateURL, "quillmark-private.txt", s => s.windows[win].sheet, name => hush.window(win).key(name), s => s.windows[win].downloads);
  const shown = (await hush.state()).windows[win].downloads;
  expect(shown.map((r: any) => r.name)).toContain("quillmark-private.txt");
  expect((await hush.state()).downloads.rows.map((r: any) => r.name)).not.toContain("quillmark-private.txt");
  await hush.window(win).key("2", "cmd", "shift");
  await hush.waitFor("capture on in the private window", () => hush.log().includes("capture on for a private page"));
  await hush.window(win).key("2", "cmd", "shift");
  await hush.waitFor("capture off in the private window", () => hush.log().includes("capture off for a private page"));
  await closeWindow(win);
  const privately = lines();
  const pageLines = privately.filter(l => !l.includes(" hostmap: "));
  for (const leak of ["privmark.test", "quillmark-private.txt", "Quillmark Title"]) expect(pageLines.filter(l => l.includes(leak))).toEqual([]);
  for (const line of ["page opened a pop-up window on a private page", "alert on a private page", "page closed itself at a private page",
    "download started from a private page", "download done: a private page"]) {
    expect(privately.some(l => l.endsWith(line))).toBe(true);
  }

  const tabURL = `http://tabmark.test:${port}/hello`;
  const tabs = open(await hush.state()).length;
  await hush.newTab(tabURL);
  await hush.waitFor("the marked tab", s => s.page?.url === tabURL && !s.page.loading);
  await visit(tabURL, "quillmark-tab.txt", s => s.sheet, name => hush.key(name), s => s.downloads.rows);
  const tabbed = lines().slice(privately.length - 1);
  for (const line of [/ page loaded tabmark\.test: /, / alert on tabmark\.test$/, / page opened a pop-up window on tabmark\.test$/,
    / page closed itself at tabmark\.test$/, / download started from tabmark\.test$/, / download done: quillmark-tab\.txt$/]) {
    expect(tabbed.some(l => line.test(l))).toBe(true);
  }
  await hush.key("w", "cmd");
  await hush.waitFor("the marked tab closed", s => open(s).length === tabs);
});

test("the page menu's Open Link in Private Window opens the link in a private window, and the next one adds a tab to it", async () => {
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Jar empty");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  s = await hush.waitFor("the jar tab shown", s => s.page?.title === "Jar empty");
  const card = s.sidebar.card;
  await hush.call("debug.pageMenu", { pick: "Open Link in Private Window" });
  await hush.click(card.x + card.w / 2, card.y + card.h / 4, "right");
  s = await hush.waitFor("Third in a private window", s => privates(s).length === 1 && lastPrivate(s).page?.url === fixtures.url("/third"));
  expect(s.pageMenu).toEqual({
    items: ["Open Link in New Tab", "Open Link in Split View", "Open Link in Private Window", "", "Save Link As…", "Copy Link Address", "", "Inspect"],
    picked: "Open Link in Private Window",
  });
  expect(lastPrivate(s).tabs.general.open).toHaveLength(1);
  expect(open(s)).toHaveLength(2);
  expect(s.page.title).toBe("Jar empty");

  await hush.call("debug.pageMenu", { pick: "Open Link in Private Window" });
  await hush.click(card.x + card.w / 2, card.y + card.h / 4, "right");
  s = await hush.waitFor("a second tab in the same private window", s => lastPrivate(s)?.tabs.general.open.length === 2);
  expect(privates(s)).toHaveLength(1);
  await closeWindow(lastPrivate(s).i);
});

// Scripts can't read :visited, so the fixture paints each link blue and a visited one red, read from a capture.
async function links(name: string, win?: number) {
  const s = await hush.state();
  const shot = win ? await hush.window(win).capture(name) : await hush.capture(name);
  const [frame, width] = win ? [s.windows[win].page.frame, s.windows[win].frame.w] : [s.panes[0].frame, s.window.frame.w];
  const k = readFileSync(shot).readUInt32BE(16) / width;
  const x = String(Math.round((frame.x + frame.w / 2) * k));
  const at = (y: number) => macprobe("row", shot, String(Math.round(y * k)), x, x).rgbs[0];
  const kind = ([r, g, b]: number[]) => r > 180 && g < 90 && b < 90 ? "visited" : b > 180 && r < 90 && g < 90 ? "unvisited" : `${r},${g},${b}`;
  return [kind(at(frame.y + frame.h / 4)), kind(at(frame.y + frame.h * 3 / 4))];
}

test("a link draws visited after the user's visit and through a relaunch, while private, task, removed and deleted visits leave it unvisited", async () => {
  const visits = fixtures.url("/visits"), second = fixtures.url("/second");
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Second");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  await hush.waitFor("the Second tab shown", s => s.page?.title === "Second");
  await hush.open(visits);
  await hush.waitFor("the visits page", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-space")).toEqual(["visited", "unvisited"]);

  let win = await newPrivate();
  await load(win, visits, "Visits");
  expect(await links("visits-private", win)).toEqual(["unvisited", "unvisited"]);
  await load(win, fixtures.url("/third"), "Third");
  await load(win, visits, "Visits");
  expect(await links("visits-private-third", win)).toEqual(["unvisited", "visited"]);
  await closeWindow(win);
  win = await newPrivate();
  await load(win, visits, "Visits");
  expect(await links("visits-private-again", win)).toEqual(["unvisited", "unvisited"]);
  await closeWindow(win);

  const started = await hush.call("task.start", { name: "links", space: "general", allow: ["*"] });
  const task = await hush.pageFor(started.targetIDs[0]);
  await task.goto(fixtures.url("/third"));
  expect(await task.title()).toBe("Third");
  await hush.waitForPage("the user's visits page", () => hush.pages().some(p => p.url() === visits));
  await hush.pages().find(p => p.url() === visits)!.reload();
  await hush.waitFor("the visits page reloaded", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-task")).toEqual(["visited", "unvisited"]);
  expect(await hush.call("task.end", { name: "links" })).toEqual({ ended: "links" });

  const dir = hush.dir;
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("private", { dir });
  await hush.waitFor("the visits page after the relaunch", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-relaunch")).toEqual(["visited", "unvisited"]);

  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type(`${host}/sec`);
  const history = (r: any) => r?.kind === "history" && r.target.url === second;
  s = await hush.waitFor("the Second history row", s => s.commandBar.rows.some(history));
  for (let i = 0; i < 8 && !history(s.commandBar.rows[s.commandBar.selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(history(s.commandBar.rows[s.commandBar.selected])).toBe(true);
  await hush.key("x", "ctrl");
  await hush.flags();
  await hush.waitFor("the Second row removed", s => !s.commandBar.rows.some(history));
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  expect(await links("visits-removed")).toEqual(["unvisited", "unvisited"]);

  // Delete Browsing Data takes the last hour's links and keeps the link of a visit older than the range.
  expect(await hush.call("debug.visit", { space: "general", url: second, title: "Second", ago: 2 * 3600 })).toEqual({ added: true });
  await hush.open(fixtures.url("/third"));
  await hush.waitFor("the third page", s => s.page?.title === "Third" && !s.page.loading);
  await hush.open(visits);
  await hush.waitFor("the visits page again", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-before-delete")).toEqual(["visited", "visited"]);
  await hush.key("delete", "cmd", "shift");
  await hush.waitFor("the delete dialog", s => s.ask?.title === "Delete Browsing Data" && s.ask.data.range === "Last Hour" && s.ask.data.history && s.ask.data.ready);
  await hush.key("delete", "cmd");
  await hush.waitFor("the last hour deleted", s => s.ask === null && s.toast.shown && s.toast.text.startsWith("Deleted the last hour"));
  const loads = fixtures.cacheControl("/visits").length;
  await hush.key("r", "cmd");
  await hush.waitFor("the visits page reloaded", s => fixtures.cacheControl("/visits").length > loads && s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-deleted")).toEqual(["visited", "unvisited"]);
});

test("Cmd+W in a private window with no tab showing closes the window, and a private window opens at the frame the last one was left in", async () => {
  let win = await newPrivate();
  let s = await hush.state();
  expect(s.windows[win].tabs.general.open).toEqual([]);
  const count = s.windows.length;
  await hush.window(win).key("w", "cmd");
  await hush.waitFor("the empty private window closed by Cmd+W", s => s.windows.length === count - 1);

  const keys = () => Object.keys(JSON.parse(savedTabs().toString())).sort();
  const before = keys();
  expect(before).not.toContain("privateFrame");
  win = await newPrivate();
  expect(await hush.call("debug.frameEnd", { kind: "private", x: 120, y: 140, width: 700, height: 500 })).toMatchObject({ frame: { w: 700, h: 500 } });
  for (let i = 0; i < 40 && !keys().includes("privateFrame"); i++) await Bun.sleep(50);
  expect(keys()).toEqual([...before, "privateFrame"].sort());
  expect(JSON.parse(savedTabs().toString()).privateFrame).toEqual({ x: 120, y: 140, width: 700, height: 500 });
  await closeWindow(win);

  win = await newPrivate();
  s = await hush.state();
  expect(s.windows[win].frame).toMatchObject({ x: -20000, w: 700, h: 500 });
  await closeWindow(win);
  expect(JSON.parse(savedTabs().toString()).privateFrame.x).toBe(120);
});
