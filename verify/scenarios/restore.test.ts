import { afterAll, expect, test } from "bun:test";
import { mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S15 restore: tabs.json keeps each Space's favorites, pinned and open tabs, their folders, the sidebar's width and the window's frame across a quit, and
// the window's one order of favorite tiles, which show with their kept icons before their own Space loads, and
// Cmd+Q quits only on a second press within 1.5 s, the way Chrome's Warn Before Quitting does. A relaunch opens the last Space with
// the pages its tabs had at the quit, each with its history, scroll and typed text, and every tab but the shown one sleeps until the user shows it.
// A Space keeps its pages when another Space on its profile opened before the quit.
// A killed Hush leaves the engine no record, so its tabs load fresh. A tabs.json that doesn't load moves aside instead of costing the launch. A tab saved on an address Chromium acts on before a
// commit, like chrome://crash, stays out of the relaunch, so it can't crash or quit Hush every time it starts.
const fixtures = serveFixtures();
const args = ["--hush-url", fixtures.url("/hello")];
// A run folder named by HUSH_RUN_DIR keeps the last run's kept profile, so the file starts it over.
rmSync(join(runDir, "kept"), { recursive: true, force: true });
let hush: Hush;
let dir: string;
let folders: any[];
let favorite: string;
let late: string;
const tiles = (s: any) => s.sidebar.favorites.map((t: any) => [t.id, t.home, t.title, t.icon, t.active]);

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) await hush.quit();
  hush?.dropProfile();
});

async function quitClean() {
  const quit = await hush.quit();
  expectQuit(quit);
}

const titles = (tabs: any[]) => tabs.map(t => t.title);
const loaded = (tabs: any[]) => tabs.map(t => t.loaded);

test("a second Cmd+Q quits and saves both Spaces' tabs, the sidebar's width and the window's size", async () => {
  hush = await Hush.launch("restore", { args });
  dir = hush.dir;
  await hush.waitFor("Hello", s => s.page?.title === "Hello");
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second");
  await hush.newTab(fixtures.url("/third"));
  let s = await hush.waitFor("Third", s => s.page?.title === "Third");
  const hello = s.tabs.general.open[0].id;
  await hush.click(...center(row(s, hello).frame));
  await hush.waitFor("Hello shown", s => s.tabs.general.active === hello);
  await hush.key("d", "cmd", "shift");
  await hush.waitFor("Hello pinned", s => s.tabs.general.pinned.length === 1);
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus" && s.page?.title === "Hello");
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("Second in Campus", s => s.space === "campus" && s.page?.title === "Second");
  let edge = center(s.sidebar.edge);
  await hush.drag(edge, [edge[0] + 400, edge[1]]);
  s = await hush.waitFor("the sidebar at its widest", s => s.sidebar.width === 400);
  edge = center(s.sidebar.edge);
  await hush.drag(edge, [edge[0] - 100, edge[1]]);
  s = await hush.waitFor("a 300 pt sidebar", s => s.sidebar.width === 300 && s.sidebar.card.x === 300);
  await hush.capture("wide-sidebar");
  const asks = () => hush.log().split("\n").filter(l => l.includes("quit asks for a second press")).length;
  await hush.key("q", "cmd");
  await hush.waitFor("the quit toast", s => s.toast?.shown && s.toast.text === "Press ⌘Q again to quit");
  expect(hush.alive()).toBe(true);
  // The ask lasts 4 s, so a press after it asks again instead of quitting.
  await Bun.sleep(4100);
  await hush.key("q", "cmd");
  expect(asks()).toBe(2);
  expect(hush.alive()).toBe(true);
  await hush.key("q", "cmd").catch(() => {});
  for (let i = 0; i < 300 && hush.alive(); i++) await Bun.sleep(50);
  expect(hush.alive()).toBe(false);
  await quitClean();

  const saved = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  expect(saved.active).toBe("campus");
  expect(titles(saved.spaces.general.pinned)).toEqual(["Hello"]);
  expect(titles(saved.spaces.general.open)).toEqual(["Second", "Third"]);
  expect(saved.spaces.general.active).toBe(hello);
  expect(titles(saved.spaces.campus.open)).toEqual(["Hello", "Second"]);
  expect(saved.sidebarWidth).toBe(300);
  expect(saved.window).toMatchObject({ width: s.window.frame.w, height: s.window.frame.h });
});

test("relaunch opens the last Space with the pages it had at the quit, at the saved sidebar width and window size", async () => {
  const file = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  const general = file.spaces.general;
  folders = [{ id: "reading", name: "Reading", collapsed: true, items: [general.pinned[0].id] }];
  const [second, third] = general.open;
  favorite = third.id;
  late = second.id;
  // The window's order differs from General's own, so the tiles show which one the launch follows.
  writeFileSync(join(dir, "tabs.json"), JSON.stringify({ ...file, favorites: [late, favorite], window: { ...file.window, width: 1000, height: 700 },
    spaces: { ...file.spaces, general: { ...general, pinned: [third, { ...second, url: fixtures.url("/late"), title: "Late" }, ...general.pinned], open: [],
                                         favorites: [favorite, late], folders } } }));
  hush = await Hush.launch("restore", { dir, args });
  // The tab list hears a title a moment after the live page has it, and holds the URL while loading, so wait on the list.
  const s = await hush.waitFor("Campus back", s => s.space === "campus" && s.page?.title === "Second" && s.tabs.campus?.open.at(-1)?.title === "Second");
  expect(titles(s.tabs.campus.open)).toEqual(["Hello", "Second"]);
  // Hello had a page at the quit, so it comes back with one. --hush-restored-awake keeps it from sleeping here.
  expect(loaded(s.tabs.campus.open)).toEqual([true, true]);
  expect(s.tabs.general).toBeUndefined();
  expect(s.spaces.filter((x: any) => x.loaded).map((x: any) => x.id)).toEqual(["campus"]);
  expect(s.counts.pages).toBe(2);
  expect(s.sidebar.rows).toHaveLength(2);
  expect(s.sidebar.width).toBe(300);
  expect(s.sidebar.card.x).toBe(300);
  expect(s.window.frame).toMatchObject({ w: 1000, h: 700 });
  // General hasn't loaded, so its favorites' tiles come from tabs.json.
  expect(tiles(s)).toEqual([[late, "general", "Late", false, false], [favorite, "general", "Third", false, false]]);
});

test("a tile of a Space that hasn't loaded shows its page in place on that Space's profile, a click loads a restored tab, and the other Space comes back on its active tab", async () => {
  let s = await hush.state();
  await hush.click(...center(s.sidebar.favorites[0].frame));
  // The tile hears a title a moment after the live page has it, so wait on the tile's name too.
  s = await hush.waitFor("General's favorite shown in Campus", s => s.guest?.tab === late && s.page?.title === "Late title"
    && s.sidebar.favorites[0].icon && s.sidebar.favorites[0].title === "Late title");
  expect(s.guest).toEqual({ space: "general", tab: late });
  expect(s.space).toBe("campus");
  expect(s.sidebar.spaceTitle.text).toBe("Campus");
  expect(tiles(s)).toEqual([[late, "general", "Late title", true, true], [favorite, "general", "Third", false, false]]);
  // General's profile loads for the tile, so the pages it had at the quit come back too: Hello and Third. Late's address changed, so its page is new.
  expect(s.spaces.filter((x: any) => x.loaded).map((x: any) => x.id)).toEqual(["general", "campus"]);
  expect(loaded(s.tabs.general.pinned)).toEqual([true]);
  expect(loaded(s.tabs.general.favorites)).toEqual([true, true]);
  expect(s.counts.pages).toBe(5);
  expect(hush.log()).toContain("general took back 2 of 3 restored pages");
  expect(s.sidebar.rows).toHaveLength(2);
  await hush.capture("restored-favorite");
  await hush.click(...center(row(s, s.tabs.campus.open[0].id).frame));
  await hush.waitFor("Hello loaded", s => s.page?.title === "Hello" && s.tabs.campus.open[0].loaded);
  await hush.key("1", "ctrl");
  s = await hush.waitFor("General back", s => s.space === "general" && s.page?.title === "Hello");
  expect(loaded(s.tabs.general.pinned)).toEqual([true]);
  expect(s.tabs.general.open).toEqual([]);
  expect(s.tabs.general.favorites.map((t: any) => [t.id, t.title, t.loaded])).toEqual([[favorite, "Third", true], [late, "Late title", true]]);
  expect(s.guest).toBeNull();
  expect(tiles(s)).toEqual([[late, "general", "Late title", true, false], [favorite, "general", "Third", false, false]]);
  expect(s.tabs.general.folders).toEqual([{ ...folders[0], parent: null }]);
  expect(s.sidebar.folders.map((f: any) => [f.title, f.open])).toEqual([["Reading", false]]);
  // The shown tab stays in view under its closed folder.
  expect(s.sidebar.rows).toHaveLength(1);
  await quitClean();
  const file = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  const saved = file.spaces.general;
  expect(saved.folders).toEqual(folders);
  expect(saved.favorites).toEqual([favorite, late]);
  expect(saved.pinned[0].id).toBe(favorite);
  expect(file.favorites).toEqual([late, favorite]);
  // Third's page has no icon, so only Late's is kept.
  expect(readdirSync(join(dir, "favorite-icons"))).toEqual([`${late}.png`]);
});

test("a tab saved on chrome://crash stays out of the relaunch, and the Space shows its next tab", async () => {
  const file = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  const campus = file.spaces.campus;
  const crash = { ...campus.open[0], id: "crash-tab", url: "chrome://crash/", title: "" };
  writeFileSync(join(dir, "tabs.json"), JSON.stringify({ ...file, active: "campus",
    spaces: { ...file.spaces, campus: { ...campus, open: [crash, ...campus.open], active: crash.id } } }));
  hush = await Hush.launch("restore", { dir, args });
  const s = await hush.waitFor("Campus on Second", s => s.space === "campus" && s.page?.title === "Second" && s.tabs.campus?.open.at(-1)?.title === "Second");
  expect(titles(s.tabs.campus.open)).toEqual(["Hello", "Second"]);
  expect(s.tabs.campus.active).toBe(s.tabs.campus.open[1].id);
  // General hasn't loaded in this launch, so Late's tile draws the icon kept beside tabs.json.
  expect(s.tabs.general).toBeUndefined();
  expect(tiles(s)).toEqual([[late, "general", "Late title", true, false], [favorite, "general", "Third", false, false]]);
  await hush.capture("kept-icon");
  expect(s.crash).toBeNull();
  expect(hush.log()).toMatch(/skipped a saved \S+ tab on a debug address: chrome:\/\/crash\//);
  expect(hush.log()).not.toContain("page crashed");
  await quitClean();
  const saved = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8")).spaces.campus;
  expect(saved.open.map((t: any) => t.url)).not.toContain("chrome://crash/");
  expect(titles(saved.open)).toEqual(["Hello", "Second"]);
});

test("a broken tabs.json moves aside and the launch goes on", async () => {
  writeFileSync(join(dir, "tabs.json"), "{ not json");
  hush = await Hush.launch("restore", { dir, args });
  const s = await hush.waitFor("a fresh General", s => s.space === "general" && s.page?.title === "Hello");
  expect(s.tabs.general.open).toHaveLength(1);
  expect(readFileSync(join(dir, "tabs.broken.json"), "utf8")).toBe("{ not json");
  expect(hush.log()).toContain("tabs.json isn't valid");
  await quitClean();
});

test("a quit the engine never finishes still ends the process", async () => {
  hush = await Hush.launch("restore", { dir, args: [...args, "--hush-quit-watch", "1"] });
  await hush.waitFor("Hello", s => s.page?.title === "Hello");
  await hush.call("debug.holdQuit");
  const quit = await hush.quit();
  expectQuit(quit, { failLines: [expect.stringContaining("quit watchdog: the engine's run loop still ran 1 s after the quit")] });
  expect(quit.quitMs).toBeLessThan(5000);
});

test("a profile book Hush can't read moves aside with a FAIL line and the launch goes on", async () => {
  const book = join(dir, "WebKit Profiles.json");
  const cut = readFileSync(book, "utf8").slice(0, 20);
  writeFileSync(book, cut);
  hush = await Hush.launch("restore", { dir, args });
  await hush.waitFor("Hello", s => s.space === "general" && s.page?.title === "Hello");
  expect(readFileSync(join(dir, "WebKit Profiles.broken.json"), "utf8")).toBe(cut);
  expect(JSON.parse(readFileSync(book, "utf8")).length).toBeGreaterThan(0);
  const quit = await hush.quit();
  // The log holds the launch before this one too, whose watchdog line comes first.
  expectQuit(quit, { failLines: [expect.any(String), "FAIL WebKit Profiles.json isn't readable, so it moved aside to WebKit Profiles.broken.json"] });
});

// The engine keeps a closed window's tabs under the window's id, which a quit saves in tabs.json for the next launch.
let keptDir: string;
const kept = (s: any, name: string) => s.tabs.general.open.find((t: any) => t.title.startsWith(`${name} `));
const sessions = () => JSON.parse(readFileSync(join(keptDir, "tabs.json"), "utf8")).sessions;
// A kept page ends its title with the time it loaded.
const loadedAt = (title: string) => Number(title.split("@")[1]);
const live = (title: string | undefined, shows: string, since: number) => !!title && title.startsWith(`${shows} @`) && loadedAt(title) >= since;
const asIs = { a: "a y1234 tkept h2 c1", b: "b y600 tbee h2 c1", c: "c y300 tsea h2 c1" };

async function showKept(name: string) {
  const s = await hush.state();
  await hush.click(...center(row(s, kept(s, name).id).frame));
  await hush.waitFor(`${name} shown`, s => s.tabs.general.active === kept(s, name)?.id);
}

async function showSpace(key: string, id: string) {
  await hush.key(key, "ctrl");
  return hush.waitFor(`the ${id} Space`, s => s.space === id && s.page?.title === "Hello" && !s.page.loading);
}

async function sessionUsed() {
  for (let i = 0; i < 100 && sessions()?.general; i++) await Bun.sleep(50);
  expect(sessions()?.general).toBeUndefined();
}

// A tab that sleeps since the launch still shows the title its page had before it, and never loaded a document.
function sleptThrough(s: any, name: keyof typeof asIs, since: number) {
  const tab = kept(s, name);
  expect(tab.life).toBe("discarded");
  expect(tab.title.startsWith(`${asIs[name]} @`)).toBe(true);
  expect(loadedAt(tab.title)).toBeLessThan(since);
}

test("a quit saves the window that held the Space's tabs, with each tab's page", async () => {
  hush?.dropProfile();
  keptDir = join(runDir, "kept");
  // A run folder can be reused and its last run's tabs.json would restore here, so the folder starts empty.
  rmSync(keptDir, { recursive: true, force: true });
  mkdirSync(keptDir, { recursive: true });
  writeFileSync(join(keptDir, "spaces.json"), JSON.stringify({ version: 2, profiles: {}, spaces: [
    { id: "general", name: "General", profile: "Default", sites: [] },
    { id: "twin", name: "Twin", profile: "Default", sites: [] },
  ] }));
  hush = await Hush.launch("kept", { dir: keptDir, args });
  await hush.waitFor("Hello", s => s.page?.title === "Hello");
  for (const [name, y, text] of [["a", 1234, "kept"], ["b", 600, "bee"], ["c", 300, "sea"]] as const) {
    if (name !== "a") {
      await hush.newTab(fixtures.url("/second"));
      await hush.waitFor("Second", s => s.page?.title === "Second");
    }
    await hush.open(fixtures.url(`/keep-${name}`));
    await hush.waitFor(`${name} loaded`, s => s.page?.title?.startsWith(`${name} y0 t h2`));
    const page = await hush.waitForPage(`keep-${name}`, p => p.url().endsWith(`/keep-${name}`));
    await page.evaluate(() => { document.cookie = "sid=1" });
    await page.fill("#box", text);
    await page.evaluate(y => scrollTo(0, y), y);
    await hush.waitFor(`${name} scrolled`, s => s.page?.title?.startsWith(`${asIs[name]} @`));
    // The renderer tells the browser its scroll and form state about a second after a change.
    await Bun.sleep(1500);
  }
  // The engine files a shown page under the browser of the window it sits in, so each tab shows again after the Space made last on the profile.
  await showSpace("2", "twin");
  await hush.key("1", "ctrl");
  await hush.waitFor("General again", s => s.space === "general");
  for (const name of ["a", "c", "b"]) await showKept(name);
  const s = await hush.state();
  const ids = ["a", "b", "c"].map(name => kept(s, name).id);
  await quitClean();
  const saved = sessions();
  expect(Object.keys(saved).sort()).toEqual(["general", "twin"]);
  expect(saved.general.window).toBeGreaterThan(0);
  expect(saved.twin.window).not.toBe(saved.general.window);
  expect(saved.general.pages).toEqual(["a", "b", "c"].map((name, i) => ({ tab: ids[i], url: fixtures.url(`/keep-${name}`) })));
  expect(saved.twin.pages.map((p: any) => p.url)).toEqual([fixtures.url("/hello")]);
  expect(hush.log()).toContain("kept 3 general pages for the next launch");
  expect(hush.log()).toContain("kept 1 twin pages for the next launch");
});

test("the relaunch shows the last tab with its history, scroll, typed text and session cookie, and the other tabs sleep until a click", async () => {
  // A load that committed keeps its tab awake, so the server answers late and the sleep always comes first.
  fixtures.holdKept(700);
  const since = Date.now();
  hush = await Hush.launch("kept", { dir: keptDir, args, cdp: false });
  let s = await hush.waitFor("b as it was", s => live(s.page?.title, asIs.b, since) && !s.page.loading);
  expect(s.page).toMatchObject({ url: fixtures.url("/keep-b"), canGoBack: true, canGoForward: false });
  s = await hush.waitFor("a and c asleep", s => kept(s, "a")?.life === "discarded" && kept(s, "c")?.life === "discarded");
  expect(kept(s, "b").life).toBe("alive");
  sleptThrough(s, "a", since);
  sleptThrough(s, "c", since);
  expect(s.tabs.general.open.map((t: any) => t.loaded)).toEqual([true, true, true]);
  expect(s.counts.pages).toBe(3);
  expect(hush.log()).toContain("general took back 3 of 3 restored pages, 2 to sleep");
  await sessionUsed();
  await hush.capture("restored-tabs");

  s = await showSpace("2", "twin");
  expect(s.page).toMatchObject({ url: fixtures.url("/hello"), canGoBack: false });
  expect(s.counts.pages).toBe(4);
  expect(hush.log()).toContain("twin took back 1 of 1 restored pages, 0 to sleep");
  await hush.key("1", "ctrl");
  await hush.waitFor("General again", s => s.space === "general");

  await showKept("a");
  s = await hush.waitFor("a awake as it was", s => kept(s, "a")?.life === "alive" && live(s.page?.title, asIs.a, since) && !s.page.loading);
  expect(s.page).toMatchObject({ url: fixtures.url("/keep-a"), canGoBack: true, canGoForward: false });
  sleptThrough(s, "c", since);
  await hush.capture("restored-tab-awake");
  await hush.key("[", "cmd");
  await hush.waitFor("a back on Hello", s => s.page?.title === "Hello" && s.page.canGoForward);
  await quitClean();
  expect(sessions().general.pages.map((p: any) => p.url).sort()).toEqual([fixtures.url("/hello"), fixtures.url("/keep-b"), fixtures.url("/keep-c")]);
});

test("a second restart keeps the forward history, and the history of a tab that slept through the launch between", async () => {
  const since = Date.now();
  hush = await Hush.launch("kept", { dir: keptDir, args, cdp: false });
  let s = await hush.waitFor("a on Hello", s => s.page?.title === "Hello" && !s.page.loading);
  expect(s.page).toMatchObject({ canGoBack: false, canGoForward: true });
  await hush.key("]", "cmd");
  s = await hush.waitFor("a forward as it was", s => live(s.page?.title, asIs.a, since) && !s.page.loading);
  expect(s.page).toMatchObject({ canGoBack: true, canGoForward: false });
  s = await hush.waitFor("b and c asleep", s => kept(s, "b")?.life === "discarded" && kept(s, "c")?.life === "discarded");
  sleptThrough(s, "c", since);
  await showKept("c");
  s = await hush.waitFor("c awake as it was", s => kept(s, "c")?.life === "alive" && live(s.page?.title, asIs.c, since) && !s.page.loading);
  expect(s.page).toMatchObject({ url: fixtures.url("/keep-c"), canGoBack: true });
  await sessionUsed();
  // The Space runs in the browser the engine restored, so a new tab and a close have to work there as in one Hush made.
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("a new tab in the restored Space", s => s.page?.title === "Second" && s.tabs.general.open.length === 4);
  expect(s.counts.pages).toBe(4);
  await hush.key("w", "cmd");
  s = await hush.waitFor("c shown again", s => s.tabs.general.open.length === 3 && s.tabs.general.active === kept(s, "c")?.id);
  expect(s.counts.pages).toBe(3);
});

test("a restart with more tabs than the engine loads at once puts every tab but the shown one to sleep", async () => {
  fixtures.holdKept(0);
  for (const name of "defghi") {
    await hush.newTab(fixtures.url(`/keep-${name}`));
    await hush.waitFor(`${name} loaded`, s => s.page?.title?.startsWith(`${name} y0 t h1`) && !s.page.loading);
  }
  await quitClean();
  // The engine starts restored loads about three at a time, so most of these tabs can only sleep once their own load starts.
  fixtures.holdKept(700);
  hush = await Hush.launch("kept", { dir: keptDir, args, cdp: false });
  const s = await hush.waitFor("every other tab asleep", s => s.tabs.general.open.filter((t: any) => t.life === "discarded").length === 8);
  expect(s.tabs.general.open).toHaveLength(9);
  expect(kept(s, "i")).toMatchObject({ id: s.tabs.general.active, life: "alive" });
  expect(s.counts.pages).toBe(9);
  expect(hush.log()).toContain("general took back 9 of 9 restored pages, 8 to sleep");
});

test("a killed Hush leaves no session behind, so its tabs come back loaded fresh", async () => {
  fixtures.holdKept(0);
  expect(await hush.kill()).toEqual([]);
  hush = await Hush.launch("kept", { dir: keptDir, args, cdp: false });
  const s = await hush.waitFor("i loaded fresh", s => /^i y0 t h1 c[01] @\d+$/.test(s.page?.title ?? "") && !s.page.loading);
  expect(s.page).toMatchObject({ canGoBack: false, canGoForward: false });
  expect(s.tabs.general.open).toHaveLength(9);
  expect(s.tabs.general.open.map((t: any) => t.loaded)).toEqual([...Array(8).fill(false), true]);
  expect(s.counts.pages).toBe(1);
  await quitClean();
});
