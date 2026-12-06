import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright-core";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S11 switch Space: each Space shows its own browser on its own profile in the one window. Ctrl+N switches, the page
// leaving goes hidden, and a Space's profile loads only once the user opens it. The profiles live in one folder that
// moves into the guarded folder, which macOS keeps other apps out of, on the first launch that finds one.
const fixtures = serveFixtures();
// Guard in the test folder stands in for the guarded folder, so the profile starts in Engine as an install from before the guarded folder did.
const args = ["--hush-url", fixtures.url("/hello"), "--hush-guard"];
// Hush before the box kept each store under WebKit's own folder by its id, so the first launch makes Campus's that way and
// the move into the guarded folder brings it into Campus's folder.
const firstArgs = [...args, "--hush-real-store=Campus"];
// WebKit keeps an identified store and its extension data under the home's Library, so the instance gets a home of its own and the
// move and its count of old folders see only this run's.
const home = join(runDir, "spaces-home");
const env: Record<string, string> = { CFFIXED_USER_HOME: home };
const library = join(home, "Library/WebKit/dev.hla.hush.webkit.debug");
// A folder can't be renamed out of a parent that can't be written, so a read-only parent makes a move fail the way a real error would.
const oldStores = join(library, "WebsiteDataStore");
const oldExtensions = join(library, "WebExtensions");
const writable = () => { for (const parent of [oldStores, oldExtensions]) if (existsSync(parent)) chmodSync(parent, 0o755); };
// The move runs only at boot, so each parent stays read-only just through the launch it fails, and a launch that throws still gives it back.
async function readOnly(parents: string[], launch: () => Promise<Hush>) {
  try {
    for (const parent of parents) chmodSync(parent, 0o555);
    return await launch();
  } finally { for (const parent of parents) chmodSync(parent, 0o755); }
}
let hush: Hush;
let profiles: string;
let general: Page;
let campus: Page;
let campusOld = "";

beforeAll(async () => {
  writable();
  rmSync(home, { recursive: true, force: true });
  mkdirSync(home, { recursive: true });
  hush = await Hush.launch("spaces", { args: firstArgs, env });
  profiles = join(hush.dir, "Engine");
  expect((await hush.state()).profile).toEqual({ dir: profiles, guarded: false, moved: false, entitled: false });
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  for (const folder of deletedFolders) expect(existsSync(join(profiles, "User Data", folder))).toBe(false);
  rmSync(profiles, { recursive: true, force: true });
  writable();
  rmSync(home, { recursive: true, force: true });
});

const loaded = (state: any) => state.spaces.filter((s: any) => s.loaded).map((s: any) => s.id);
const savedSpaces = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
const folder = (id: string) => savedSpaces().find((s: any) => s.id === id).profile;
const book = () => JSON.parse(readFileSync(join(profiles, "WebKit Profiles.json"), "utf8"));
const storeID = (id: string) => {
  const entry = book().find((e: any) => e.folder === folder(id));
  return entry.store ?? entry.folder;
};
const oldStore = (id: string) => join(library, "WebsiteDataStore", storeID(id).toLowerCase());
const oldData = (id: string) => join(library, "WebExtensions", storeID(id).toUpperCase());
// Each relaunch appends to one log, so a launch whose FAIL lines a test expects hands the next launch a log of its own.
let logs = 0;
const nextLog = () => renameSync(join(hush.dir, "hush.log"), join(hush.dir, `hush.${++logs}.log`));
const bar = async (text: string) => {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type(text);
  return hush.waitFor(`rows for ${text}`, s => s.commandBar.text === text && s.commandBar.rows.length > 0);
};
// Hush draws its own dialog for these, so a system sheet showing here means one came back.
const asking = async (title: string) => {
  const s = await hush.waitFor(`the ${title} ask`, s => s.ask?.title === title && s.ask.focused);
  expect(s.nativeSheet).toBe(false);
  return s;
};
const askGone = () => hush.waitFor("the ask gone", s => !s.ask);
const askButtons = (s: any) => s.ask.buttons.map((b: any) => [b.title, b.keys, b.role]);
const closeBar = async () => {
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
};
// Each deleted Space's folder only leaves the disk at quit, so afterAll checks them.
const deletedFolders: string[] = [];

test("boot shows General, and only General's profile loads", async () => {
  const state = await hush.waitFor("General's page", s => s.page?.url === fixtures.url("/hello"));
  expect(state.space).toBe("general");
  expect(loaded(state)).toEqual(["general"]);
  general = hush.page();
});

test("Ctrl+2 opens Campus on its own profile, and General's page goes hidden", async () => {
  await general.evaluate(() => { document.cookie = "space=general; max-age=600"; localStorage.space = "general"; });
  await hush.key("2", "ctrl");
  // The page's script context goes away when its first load commits, so the cookie read waits for the load.
  const state = await hush.waitFor("Campus in the window", s => s.space === "campus" && s.page?.url === fixtures.url("/hello") && !s.page.loading);
  expect(loaded(state)).toEqual(["general", "campus"]);
  expect(state.counts.browsers).toBe(2);
  expect(state.responder.inPage).toBe(true);
  campus = await hush.waitForPage("Campus's page", p => p !== general);
  expect(await campus.evaluate(() => document.cookie)).toBe("");
  expect(await campus.evaluate(() => localStorage.space ?? "")).toBe("");
  // The move into the guarded folder reads these back.
  await campus.evaluate(() => { document.cookie = "space=campus; max-age=3600"; localStorage.space = "campus"; });
  campusOld = oldStore("campus");
  await hush.waitFor("Campus's store under WebKit's own folder", () => existsSync(campusOld));
  expect(existsSync(join(profiles, "User Data", folder("general"), "WebKit"))).toBe(true);
  await hush.waitFor("General's page hidden", s => s.pages[0].visibility === "hidden");
});

test("Ctrl+1 comes back to the same General page with focus in it", async () => {
  await hush.key("1", "ctrl");
  const state = await hush.waitFor("General back", s => s.space === "general" && s.pages[0].visibility !== "hidden"
    && s.pages[1].visibility === "hidden");
  expect(state.responder.inPage).toBe(true);
  expect(hush.pages()).toHaveLength(2);
  expect(await general.evaluate(() => document.cookie)).toBe("space=general");
});

// The empty strip between the Downloads button and the first Space stays clear even with nine Spaces.
const barGap = (s: any): [number, number] => {
  const dl = s.sidebar.downloadsButton.frame;
  return [dl.x + dl.w + 4, dl.y + dl.h / 2];
};

test("the shown Space's button sits in a pill, and a right-click on the Space bar's empty part offers New Space and Downloads", async () => {
  let s = await hush.state();
  const plate = (s: any, id: string) => s.sidebar.spaces.find((b: any) => b.id === id).plate;
  expect(plate(s, s.space)).toBe(0.14);
  expect(s.sidebar.spaces.filter((b: any) => b.id !== s.space).every((b: any) => b.plate === null)).toBe(true);
  await hush.capture("space-pill");
  const shownName = s.sidebar.spaces.find((b: any) => b.id === s.space).name;
  await hush.hover(...center(s.sidebar.spaces.find((b: any) => b.id === s.space).frame));
  s = await hush.waitFor("the pointer on the shown Space", s => s.lit.includes(shownName));
  expect(plate(s, s.space)).toBe(0.14);
  const other = s.sidebar.spaces.find((b: any) => b.id !== s.space);
  await hush.hover(...center(other.frame));
  s = await hush.waitFor("the pointer on another Space", s => plate(s, other.id) === 0.08);
  await hush.hover(...center(s.sidebar.card));

  const reply = await hush.menu(...barGap(s), "Downloads");
  expect(reply.items).toEqual(["New Space…", "Downloads"]);
  await hush.waitFor("the downloads panel", s => s.sidebar.downloadsPanel.shown);
  await hush.menu(...barGap(s), "Downloads");
  await hush.waitFor("the downloads panel gone", s => !s.sidebar.downloadsPanel.shown);
  await hush.menu(...barGap(s), "New Space…");
  await asking("New Space");
  await hush.key("escape");
  await askGone();
});

const swipeShifts = (width: number) => (s: any) => s.motion.filter((m: any) => m.view === "spaceList" || m.view === "tint")
  .map((m: any) => [m.view, m.kind, m.offset == null ? null : m.offset / width, m.duration, m.count ?? null]);
// The fingers move the list from the lock on, and the lift springs it to rest with the color on the same spring.
const followed = (kind: string, offset: number) =>
  [["spaceList", "track", null, null, null], ["spaceList", kind, offset, 0.3, null], ["tint", "spring", null, 0.3, null]];

test("a sideways swipe on the tab list or Cmd+Option+Right moves one Space over, and a swipe or Cmd+Option+Left returns, with every key or click switch paging the list over its full width and blending the color", async () => {
  const row = (await hush.state()).sidebar.rows[0].frame;
  const [x, y] = [row.x + row.w / 2, row.y + row.h / 2];
  const width = (await hush.state()).sidebar.viewport.w;
  const shifts = swipeShifts(width);
  const right = [["tint", "recolor", null, 0.3, null], ["spaceList", "page", 1, 0.3, 1]];
  const left = [["tint", "recolor", null, 0.3, null], ["spaceList", "page", -1, 0.3, 1]];
  await hush.call("debug.picture", { path: join(hush.dir, "list-picture.png") });
  const generalTint = (await hush.state()).tint;
  await hush.call("debug.motion", { clear: true });
  await hush.swipe(x, y, -120);
  let s = await hush.waitFor("Campus after a swipe left", s => s.space === "campus");
  // The spring runs on the layer only, so the state already reads Campus's color.
  expect(s.tint).not.toBe(generalTint);
  // Campus sits right of General on the Space bar, so the fingers pull its list in from the right and the switch adds no page turn.
  expect(shifts(s)).toEqual(followed("settle", -120 / width));
  s = await hush.waitFor("the swipe's spring done", s => s.sidebar.swipe === null && s.sidebar.pictures === 0);
  await hush.swipe(x, y, 120);
  s = await hush.waitFor("General after a swipe right", s => s.space === "general" && s.responder.inPage);
  expect(s.tint).toBe(generalTint);
  expect(shifts(s)).toEqual([...followed("settle", -120 / width), ...followed("settle", 120 / width)]);
  await hush.waitFor("the swipe's spring done", s => s.sidebar.swipe === null);
  await hush.call("debug.motion", { clear: true });
  await hush.key("right", "cmd", "alt");
  await hush.waitFor("Campus after Cmd+Option+Right", s => s.space === "campus");
  await hush.key("left", "cmd", "alt");
  await hush.waitFor("General after Cmd+Option+Left", s => s.space === "general" && s.responder.inPage);
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus after Ctrl+2", s => s.space === "campus");
  await hush.key("1", "ctrl");
  s = await hush.waitFor("General after Ctrl+1", s => s.space === "general" && s.responder.inPage);
  expect(shifts(s)).toEqual([...right, ...left, ...right, ...left]);
  await hush.call("debug.motion", { clear: true });
  const campusButton = s.sidebar.spaces.find((b: any) => b.id === "campus");
  await hush.click(...center(campusButton.frame));
  s = await hush.waitFor("Campus after its button's click", s => s.space === "campus");
  expect(shifts(s)).toEqual(right);
  await hush.waitFor("the old list's picture gone", s => s.sidebar.pictures === 0, 2000);
  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.swipe(x, y, 120);
  s = await hush.waitFor("General after a swipe right under Reduce Motion", s => s.space === "general" && s.responder.inPage);
  expect(shifts(s)).toEqual([["tint", "recolor", null, 0.1, null], ["spaceList", "page", null, 0.1, null]]);
  await hush.call("debug.motion", { reduced: false });
});

test("the list follows the fingers onto the next Space's rows, springs back short of half its width, stretches past the last Space, and a flick commits", async () => {
  let s = await hush.state();
  expect(s.space).toBe("general");
  const row = s.sidebar.rows[0].frame;
  const [x, y] = [row.x + row.w / 2, row.y + row.h / 2];
  const width = s.sidebar.viewport.w;
  const shifts = swipeShifts(width);
  const ids = (s: any) => s.sidebar.rows.map((r: any) => r.id).sort();
  const generalTint = s.tint;
  const generalRows = ids(s);
  const campusRows = [...s.tabs.campus.pinned, ...s.tabs.campus.open].map((t: any) => t.id).sort();
  expect(campusRows).not.toEqual(generalRows);

  await hush.call("debug.motion", { clear: true });
  await hush.swipe(x, y, -60, { release: false });
  s = await hush.state();
  // The Space switches only at the lift, so General still shows while the list shows Campus's rows coming in from the right.
  expect(s.space).toBe("general");
  // Core Animation keeps the image upright under AppKit's flipped layers, so the picture's layers must not turn it over.
  expect(s.sidebar.swipe).toMatchObject({ tracking: true, target: "campus", shown: -60, offset: width - 60, picture: true, upright: true, committing: null });
  expect(s.sidebar.swipe.progress).toBeCloseTo(60 / width, 5);
  expect(ids(s)).toEqual(campusRows);
  expect(s.sidebar.hovering).toEqual([]);
  expect(s.tint).not.toBe(generalTint);
  await hush.capture("swipe-held");
  // The fingers rest before they lift, so the list has no speed and 40 pt is short of half its width.
  await hush.swipe(x, y, 20, { press: false, hold: 200 });
  s = await hush.waitFor("the list back on General", s => s.sidebar.swipe === null);
  expect(s.space).toBe("general");
  expect(s.tint).toBe(generalTint);
  expect(ids(s)).toEqual(generalRows);
  expect(shifts(s)).toEqual(followed("cancel", -40 / width));

  // General is the first Space, so a swipe right has nowhere to go and the list stretches less than the fingers move.
  await hush.call("debug.motion", { clear: true });
  await hush.swipe(x, y, 80, { release: false });
  s = await hush.state();
  expect(s.sidebar.swipe).toMatchObject({ tracking: true, target: null, picture: false });
  expect(s.sidebar.swipe.shown).toBeGreaterThan(0);
  expect(s.sidebar.swipe.shown).toBeLessThan(80);
  expect(s.sidebar.swipe.offset).toBe(s.sidebar.swipe.shown);
  expect(ids(s)).toEqual(generalRows);
  const stretched = s.sidebar.swipe.shown;
  await hush.capture("swipe-stretch");
  await hush.swipe(x, y, 0, { press: false, ms: 16, hold: 100 });
  s = await hush.waitFor("the stretch back", s => s.sidebar.swipe === null);
  expect(s.space).toBe("general");
  expect(shifts(s)).toEqual(followed("cancel", stretched / width));

  // A slow drag past half the width commits with no speed at all.
  await hush.call("debug.motion", { clear: true });
  const far = -Math.round(width * 0.6);
  await hush.swipe(x, y, far, { ms: 640, hold: 200 });
  s = await hush.waitFor("Campus after a slow drag past half", s => s.space === "campus" && s.sidebar.swipe === null);
  expect(ids(s)).toEqual(campusRows);
  expect(shifts(s)).toEqual(followed("settle", far / width));

  // Office hasn't opened, so a look at it shows its rows from tabs.json and loads no profile.
  const before = loaded(s);
  await hush.call("debug.motion", { clear: true });
  await hush.swipe(x, y, -60, { release: false });
  s = await hush.state();
  expect(s.sidebar.swipe).toMatchObject({ target: "office", shown: -60 });
  expect(s.sidebar.rows).toEqual([]);
  expect(loaded(s)).toEqual(before);
  await hush.swipe(x, y, 0, { press: false, ms: 16, hold: 100 });
  s = await hush.waitFor("the list back on Campus", s => s.sidebar.swipe === null);
  expect(s.space).toBe("campus");
  expect(ids(s)).toEqual(campusRows);
  expect(loaded(s)).toEqual(before);

  // A flick short of half the width carries on past it, so it commits.
  await hush.call("debug.motion", { clear: true });
  const flick = Math.round(width * 0.3);
  await hush.swipe(x, y, flick, { ms: 128 });
  s = await hush.waitFor("General after a flick", s => s.space === "general" && s.responder.inPage && s.sidebar.swipe === null);
  expect(s.tint).toBe(generalTint);
  expect(ids(s)).toEqual(generalRows);
  expect(shifts(s)).toEqual(followed("settle", flick / width));

  // A key can't wait for the fingers, so Ctrl+2 during a held swipe ends it and switches with a page turn.
  await hush.call("debug.motion", { clear: true });
  await hush.swipe(x, y, -60, { release: false });
  await hush.key("2", "ctrl");
  s = await hush.waitFor("Campus after Ctrl+2 during a swipe", s => s.space === "campus" && s.sidebar.swipe === null);
  expect(ids(s)).toEqual(campusRows);
  // The rest of the gesture finds no swipe left to move.
  await hush.swipe(x, y, -200, { press: false, ms: 64 });
  s = await hush.state();
  expect(s.space).toBe("campus");
  expect(s.sidebar.swipe).toBeNull();
  expect(ids(s)).toEqual(campusRows);
  expect(shifts(s)).toEqual([["spaceList", "track", null, null, null], ["tint", "recolor", null, 0.3, null], ["spaceList", "page", 1, 0.3, 1]]);
  await hush.key("1", "ctrl");
  await hush.waitFor("General after Ctrl+1", s => s.space === "general" && s.responder.inPage && s.sidebar.pictures === 0);
});

test("a mouse's sideways wheel spin on the tab list moves one Space however far it turns, and a vertical spin stays", async () => {
  const row = (await hush.state()).sidebar.rows[0].frame;
  const [x, y] = [row.x + row.w / 2, row.y + row.h / 2];
  await hush.wheel(x, y, -1, { count: 8 });
  await hush.waitFor("Campus after a wheel spin", s => s.space === "campus");
  // A pause of 0.35 s ends a spin, so each spin waits that long after the one before.
  await Bun.sleep(400);
  await hush.wheel(x, y, 0, { dy: -3, count: 4 });
  expect((await hush.state()).space).toBe("campus");
  await hush.wheel(x, y, 1, { count: 8 });
  await hush.waitFor("General after a wheel spin back", s => s.space === "general" && s.responder.inPage);
});

test("an address goes to the active Space's page", async () => {
  await hush.open(fixtures.url("/second"));
  await hush.waitFor("General on /second", s => s.page?.title === "Second" && !s.page.loading);
  // The engine's own picture of a page a Space switch hides goes missing in some launches, so the strip pictures General's page here while it shows, and the engine keeps that one.
  await hush.key("tab", "ctrl");
  let s = await hush.waitFor("the strip with General's picture", s => s.switcher?.shown && s.switcher.pictures[0]);
  expect(s.switcher.ids[0]).toBe(s.tabs.general.active);
  await hush.key("escape", "ctrl");
  await hush.waitFor("the strip gone", s => s.switcher === null);
  await hush.flags();
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus in the window", s => s.space === "campus");
  await hush.open(fixtures.url("/third"));
  await hush.waitFor("Campus on /third", s => s.page?.title === "Third");
  expect(general.url()).toBe(fixtures.url("/second"));
  expect(campus.url()).toBe(fixtures.url("/third"));
});

// The window showed General's tab and then Campus's, so in Campus the switcher lists Campus's tab first and General's after it.
test("Ctrl+Tab lists the tabs shown in every Space, and Ctrl coming up on another Space's tab switches to that Space", async () => {
  let s = await hush.state();
  const here = s.tabs.campus.active;
  const there = s.tabs.general.active;
  await hush.key("tab", "ctrl");
  // General's page took a new address before it left the window, and its tile has the picture the strip took of it there.
  s = await hush.waitFor("the strip with both pictures", s => s.switcher?.shown && s.switcher.pictures.every(Boolean));
  expect(s.switcher).toMatchObject({ ids: [here, there], selected: 1, spaces: [null, "General"], folders: [null, null], hosts: [null, null] });
  expect(s.space).toBe("campus");
  await hush.capture("switcher-spaces");
  await hush.flags();
  s = await hush.waitFor("General's tab", s => s.space === "general" && s.tabs.general.active === there
    && s.page?.title === "Second" && s.switcher === null);
  expect(s.responder.inPage).toBe(true);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("back in Campus", s => s.space === "campus" && s.tabs.campus.active === here && s.page?.title === "Third"
    && s.switcher === null);
});

test("a tab opened from a popup lands in the popup's own Space", async () => {
  await campus.goto(fixtures.url("/popup"));
  const [popup] = await Promise.all([campus.context().waitForEvent("page", { timeout: 5000 }), campus.click("#window")]);
  await hush.waitFor("a popup window", s => s.popups[0]?.title === "Second");
  await Promise.all([campus.context().waitForEvent("page", { timeout: 5000 }), popup.evaluate(() => window.open("/third"))]);
  const state = await hush.waitFor("the tab in Campus", s => s.page?.title === "Third" && s.space === "campus");
  expect(state.spaces.find((s: any) => s.id === "general").pages).toBe(1);
  expect(state.spaces.find((s: any) => s.id === "campus").pages).toBe(2);
  await Promise.all([popup.waitForEvent("close", { timeout: 5000 }), popup.evaluate(() => window.close())]);
});

test("closing a Space's last page leaves it empty with a card that offers the bar, the favorites and the Space's recent pages, and an address there opens a page in it", async () => {
  const pages = (s: any) => s.spaces.find((x: any) => x.id === "campus").pages;
  // Clearing the last open tabs opens the bar over the empty card too, so the toast's Undo has to take its click through the bar.
  await hush.key("k", "cmd", "shift");
  const cleared = await hush.waitFor("Campus cleared with the bar open", s => s.tabs.campus.open.length === 0 && pages(s) === 0 && s.commandBar.shown && s.toast.shown && s.toast.action === "Undo");
  await hush.click(...center(cleared.toast.button));
  await hush.waitFor("both back by Undo with the bar closed", s => s.tabs.campus.open.length === 2 && !s.commandBar.shown && s.page && s.space === "campus");
  await hush.key("w", "cmd");
  await hush.waitFor("one Campus page left", s => s.tabs.campus.open.length === 1 && pages(s) === 1 && s.page);
  await hush.key("w", "cmd");
  // The last close opens the command bar over the empty window, so what the user types next opens a tab, and the note waits for the bar to close.
  const barOpen = (s: any) => pages(s) === 0 && !s.emptyCard.shown && s.commandBar.shown && s.commandBar.inField;
  let empty = await hush.waitFor("Campus empty with the command bar open", barOpen);
  expect(empty).toMatchObject({ space: "campus", page: null, address: "" });
  expect(empty.window.visible).toBe(true);
  expect(empty.commandBar.text).toBe("");
  await hush.capture("empty-space-bar");
  await hush.type(fixtures.url("/third"));
  await hush.key("return");
  await hush.waitFor("a tab from the bar", s => pages(s) === 1 && s.page?.title === "Third" && s.space === "campus" && !s.commandBar.shown);
  await hush.key("w", "cmd");
  await hush.waitFor("Campus empty with the bar again", barOpen);
  await hush.call("debug.motion", { clear: true });
  await hush.key("escape");
  empty = await hush.waitFor("the bar closed over the empty card", s => !s.commandBar.shown && s.responder.inAddress && s.emptyCard.shown);
  // The card fades in and grows a touch as the bar leaves, so the window settles instead of cutting to it.
  expect(empty.motion.filter((m: any) => m.view === "emptyCard")).toEqual([{ view: "emptyCard", kind: "enter", duration: 0.2, scale: 0.98, reduced: false }]);
  // A blank card offers the bar, the favorites and the Space's recent pages, newest closed first, so a tab comes back in one click.
  const third = fixtures.url("/third");
  expect(empty.emptyCard.search).toMatchObject({ title: "Search or enter address", tip: "New Tab ⌘T" });
  expect(empty.emptyCard.search.frame.w).toBe(460);
  const fieldY = empty.emptyCard.search.frame.y;
  expect(empty.emptyCard.tiles).toEqual([]);
  expect(empty.emptyCard.header).toBe("Pick up where you left off");
  expect(empty.emptyCard.recent[0]).toMatchObject({ title: "Third", site: new URL(third).hostname, url: third, kind: "closed",
    tip: "Reopen Closed Tab ⇧⌘T\n" + third });
  expect(empty.emptyCard.recent.length).toBeLessThanOrEqual(5);
  expect(new Set(empty.emptyCard.recent.map((r: any) => r.url)).size).toBe(empty.emptyCard.recent.length);
  expect(empty.emptyCard.recent[0].frame.w).toBe(460);
  const reopen = center(empty.emptyCard.recent[0].frame);
  await hush.hover(...reopen);
  expect((await hush.state()).lit).toEqual(["Third"]);
  for (const name of ["light", "dark"]) {
    await hush.call("debug.appearance", { name });
    await hush.capture(`empty-space ${name}`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  await hush.click(...reopen);
  await hush.waitFor("the closed tab back", s => pages(s) === 1 && s.page?.title === "Third" && !s.emptyCard.shown);
  await hush.key("w", "cmd");
  await hush.waitFor("Campus empty a third time", barOpen);
  await hush.key("escape");
  empty = await hush.waitFor("the bar closed again", s => !s.commandBar.shown && s.emptyCard.shown);
  // An empty Space has no tab to go back from, so the first press picks the most recent tab, here General's.
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("General's tab from the empty Space", s => s.space === "general" && s.page?.title === "Second" && s.switcher === null);
  // Favorites show in every Space, so the empty card offers General's as a tile, and a tile does what the sidebar's does.
  await hush.call("sidebar.add", { space: "general", url: fixtures.url("/second?fav"), title: "Fav", where: "favorites" });
  await hush.key("2", "ctrl");
  empty = await hush.waitFor("Campus empty once more", s => s.space === "campus" && pages(s) === 0 && s.emptyCard.shown && s.emptyCard.tiles.length === 1);
  // Only a close opens the bar, so coming back to an empty Space shows the card alone.
  expect(empty.commandBar.shown).toBe(false);
  expect(empty.emptyCard.tiles[0]).toMatchObject({ title: "Fav", tip: "Fav" });
  expect(empty.emptyCard.tiles[0].frame.w).toBe(64);
  // The field keeps its place on the card when a tile row comes in above the recent pages.
  expect(empty.emptyCard.search.frame.y).toBe(fieldY);
  await hush.capture("empty-space-tile");
  await hush.click(...center(empty.emptyCard.tiles[0].frame));
  await hush.waitFor("the favorite shown in Campus", s => s.space === "campus" && s.page?.url === fixtures.url("/second?fav") && !s.emptyCard.shown);
  await hush.key("w", "cmd");
  // Cmd+W on a favorite drops only its page, so the empty Space shows its card again with no bar.
  empty = await hush.waitFor("Campus empty again", s => s.tabs.general.favorites[0]?.loaded === false && s.page === null && s.space === "campus"
    && pages(s) === 0 && s.emptyCard.shown && !s.commandBar.shown);
  // A Space can keep more favorites than a row holds, so a full row of 6 and the next row stay inside the field's column.
  await hush.call("debug.motion", { clear: true });
  for (const n of [2, 3, 4, 5, 6, 7]) {
    await hush.call("sidebar.add", { space: "general", url: fixtures.url(`/second?fav${n}`), title: `Fav ${n}`, where: "favorites" });
  }
  empty = await hush.waitFor("seven tiles", s => s.emptyCard.tiles.length === 7);
  // A card that stays while its lists change doesn't enter again.
  expect(empty.motion.filter((m: any) => m.view === "emptyCard")).toEqual([]);
  const column = empty.emptyCard.search.frame;
  expect(new Set(empty.emptyCard.tiles.map((t: any) => t.frame.y)).size).toBe(2);
  expect(empty.emptyCard.tiles.filter((t: any) => t.frame.y === empty.emptyCard.tiles[0].frame.y)).toHaveLength(6);
  for (const tile of empty.emptyCard.tiles) {
    expect(tile.frame.w).toBe(64);
    expect(tile.frame.x).toBeGreaterThanOrEqual(column.x);
    expect(tile.frame.x + tile.frame.w).toBeLessThanOrEqual(column.x + column.w);
  }
  await hush.capture("empty-space-tiles");
  // A window too short for the column moves the column up instead of holding the window tall.
  const size = empty.window.frame;
  await hush.call("debug.windowSize", { width: size.w, height: 420 });
  const short = await hush.waitFor("a short window", s => s.window.frame.h === 420);
  expect(short.emptyCard.search.frame.y).toBeLessThan(column.y);
  await hush.call("debug.windowSize", { width: size.w, height: size.h });
  empty = await hush.waitFor("the window back", s => s.window.frame.h === size.h && s.emptyCard.search.frame.y === column.y);
  await hush.click(...center(empty.emptyCard.search.frame));
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.key("escape");
  await hush.waitFor("back in the address field", s => !s.commandBar.shown && s.responder.inAddress && s.emptyCard.shown);
  await hush.type(fixtures.url("/second"));
  await hush.key("return");
  const state = await hush.waitFor("a new Campus page", s => s.page?.title === "Second" && s.space === "campus");
  expect(state.spaces.find((s: any) => s.id === "campus").pages).toBe(1);
  expect(state.spaces.find((s: any) => s.id === "general").pages).toBe(1);
});

test("a Space's menu picks one of Hush's icons with a click, the arrows or its name, takes an emoji from the field, and Use Color Dot brings the dot back", async () => {
  const button = (s: any) => s.sidebar.spaces.find((b: any) => b.id === "campus");
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === "campus");
  const tile = (s: any, id: string) => s.ask.icons.tiles.find((t: any) => t.id === id);
  const marked = (s: any, key: "lit" | "picked") => s.ask.icons.tiles.filter((t: any) => t[key]).map((t: any) => t.id);
  const open = async () => {
    await hush.menu(...center(button(await hush.state()).frame), "Change Icon…");
    return asking("Icon for Campus");
  };
  const arrow = async (key: string, at: number | null) => {
    await hush.key(key);
    return hush.waitFor(`the highlight at ${at}`, s => s.ask.icons.highlighted === at);
  };
  let asked = await open();
  expect(asked.ask).toMatchObject({ text: "", placeholder: null, destructive: false });
  expect(asked.ask.message).toStartWith("Pick an icon, or type an emoji or a letter.");
  expect(askButtons(asked)).toEqual([["OK", "↩", "primary"], ["Cancel", "esc", "plain"]]);
  expect(asked.motion.filter((m: any) => m.view === "ask").at(-1)).toEqual({ view: "ask", kind: "enter", duration: 0.2, scale: 0.97, reduced: false });
  // The dialog sits inside the window, clear of its edges, with OK at the right end of its footer.
  const { frame, buttons, icons } = asked.ask;
  expect(frame.w).toBe(420);
  expect(Math.abs(frame.x + frame.w / 2 - asked.window.frame.w / 2)).toBeLessThan(1);
  expect(buttons[0].frame.x).toBeGreaterThan(buttons[1].frame.x + buttons[1].frame.w);
  expect(buttons[0].frame.x + buttons[0].frame.w).toBeLessThanOrEqual(frame.x + frame.w - 8);
  // Hush's 40 icons fill the dialog's width in four rows of ten, above the field and the footer.
  expect(icons).toMatchObject({ picked: null, highlighted: null });
  expect(icons.tiles).toHaveLength(40);
  expect(icons.tiles.every((t: any) => t.image)).toBe(true);
  expect(icons.tiles.slice(0, 3).map((t: any) => [t.id, t.label])).toEqual([["home", "Home"], ["work", "Work"], ["school", "School"]]);
  expect(marked(asked, "lit")).toEqual([]);
  expect(marked(asked, "picked")).toEqual([]);
  expect(icons.frame).toMatchObject({ x: frame.x + 20, w: frame.w - 40, h: 144 });
  expect(new Set(icons.tiles.map((t: any) => t.frame.y)).size).toBe(4);
  expect(icons.tiles.filter((t: any) => t.frame.y === icons.tiles[0].frame.y)).toHaveLength(10);
  expect(icons.tiles[0].frame.x).toBe(icons.frame.x);
  expect(icons.tiles[39].frame.x + icons.tiles[39].frame.w).toBeCloseTo(icons.frame.x + icons.frame.w, 3);
  expect(icons.tiles[39].frame.y + icons.tiles[39].frame.h).toBe(icons.frame.y + icons.frame.h);
  expect(icons.frame.y + icons.frame.h).toBeLessThan(buttons[0].frame.y - 34);

  // The tile under the pointer lights, and one click picks it and closes the dialog.
  await hush.hover(...center(tile(asked, "school").frame));
  asked = await hush.waitFor("the school tile lit", s => tile(s, "school").lit);
  expect(marked(asked, "lit")).toEqual(["school"]);
  await hush.capture("ask-icon");
  await hush.click(...center(tile(asked, "school").frame));
  await askGone();
  let s = await hush.waitFor("the school icon", s => button(s).icon === "school");
  // The icon draws in its filled form, bright for the shown Space, while another Space's dot rests dim.
  expect(button(s).glyph).toBe("graduationcap.fill");
  expect(button(s).alpha).toBe(0.9);
  const dot = (s: any) => s.sidebar.spaces.find((b: any) => b.icon === null);
  expect(dot(s).alpha).toBe(0.55);
  // The pointer over a Space lights its plate and raises its mark, and the shown Space's mark stays as it is.
  await hush.hover(...center(dot(s).frame));
  s = await hush.waitFor("the dot under the pointer", s => dot(s).alpha === 0.8);
  expect(s.lit).toEqual([dot(s).name]);
  await hush.hover(...center(button(s).frame));
  s = await hush.waitFor("the icon under the pointer", s => s.lit.includes("Campus"));
  expect([button(s).alpha, dot(s).alpha]).toEqual([0.9, 0.55]);
  await hush.hover(s.window.frame.w - 60, s.window.frame.h / 2);
  await hush.waitFor("no Space under the pointer", s => s.lit.length === 0);
  expect(saved().icon).toBe("school");
  await hush.capture("space-icon");

  // The field holds the icon's name, so Return keeps it, and the ring is on the Space's icon.
  asked = await open();
  expect(asked.ask.text).toBe("school");
  expect(asked.ask.icons.picked).toBe("school");
  expect(marked(asked, "picked")).toEqual(["school"]);
  // A menu command would change the window under the dim, so the keys wait for the answer.
  await hush.key("t", "cmd");
  const still = await hush.state();
  expect(still.ask.focused).toBe(true);
  expect(still.commandBar.shown).toBe(false);
  await hush.key("return");
  await askGone();
  expect(button(await hush.state())).toMatchObject({ icon: "school", glyph: "graduationcap.fill" });

  // Down goes from the field to the Space's icon, the arrows move, Up from the top row gives the keys back to the field, and Return picks.
  asked = await open();
  await hush.key("right");
  expect((await hush.state()).ask.icons.highlighted).toBeNull();
  await arrow("down", 2);
  await arrow("right", 3);
  await arrow("down", 13);
  await arrow("up", 3);
  await arrow("up", null);
  await arrow("down", 2);
  s = await arrow("left", 1);
  expect(marked(s, "lit")).toEqual(["work"]);
  expect(s.ask.focused).toBe(true);
  await hush.capture("ask-icon-keys");
  await hush.key("return");
  await askGone();
  s = await hush.waitFor("the work icon", s => button(s).icon === "work");
  expect(button(s).glyph).toBe("briefcase.fill");

  // Typing gives the keys back to the field, and an icon's name typed there picks that icon.
  asked = await open();
  await arrow("down", 1);
  await hush.type("Music");
  s = await hush.waitFor("the typed name", s => s.ask.text === "Music");
  expect(s.ask.icons.highlighted).toBeNull();
  await hush.key("return");
  await askGone();
  s = await hush.waitFor("the music icon", s => button(s).icon === "music");
  // The note has no filled form, so it keeps the one it has.
  expect(button(s).glyph).toBe("music.note");
  expect(saved().icon).toBe("music");

  asked = await open();
  await hush.type("🎓");
  expect((await hush.state()).ask.text).toBe("🎓");
  await hush.key("return");
  await askGone();
  s = await hush.waitFor("the Campus emoji", s => button(s).icon === "🎓");
  expect(button(s).glyph).toBeNull();
  // An emoji keeps its own colors, so the shown Space's draws at full strength.
  expect(button(s).alpha).toBe(1);
  expect(saved().icon).toBe("🎓");
  // A letter and one of Hush's icons take the text color whatever the Space's color, dim at rest in a dark and a light window.
  const alphas = (s: any) => Object.fromEntries(s.sidebar.spaces.map((b: any) => [b.id, b.alpha]));
  const set = (s: any) => Object.fromEntries(s.sidebar.spaces.map((b: any) => [b.id, b.icon]));
  await hush.call("space.update", { space: "personal", icon: "leaf" });
  await hush.call("space.update", { space: "office", icon: "V" });
  s = await hush.waitFor("the new icons", s => set(s).personal === "leaf" && set(s).office === "V");
  const rest = { general: 0.55, campus: 1, office: 0.35, personal: 0.35 };
  expect((await hush.call("debug.appearance", { name: "dark" })).appearance).toBe("dark");
  s = await hush.state();
  expect(alphas(s)).toEqual(rest);
  await hush.capture("space-inks");
  expect((await hush.call("debug.appearance", { name: "light" })).appearance).toBe("light");
  s = await hush.waitFor("the light window", s => s.appearance === "light");
  expect(alphas(s)).toEqual(rest);
  await hush.capture("space-inks-light");
  const leaf = s.sidebar.spaces.find((b: any) => b.id === "personal");
  expect(leaf.glyph).toBe("leaf.fill");
  await hush.hover(...center(leaf.frame));
  s = await hush.waitFor("the leaf under the pointer", s => alphas(s).personal === 0.6);
  expect(alphas(s)).toEqual({ ...rest, personal: 0.6 });
  await hush.capture("space-hover");
  await hush.hover(s.window.frame.w - 60, s.window.frame.h / 2);
  await hush.waitFor("the leaf at rest", s => alphas(s).personal === 0.35);
  // Black has no contrast with a dark sidebar, so there its dot and its drop fill draw pale.
  const marks = (s: any) => Object.fromEntries(["general", "office"].map(id => {
    const b = s.sidebar.spaces.find((b: any) => b.id === id);
    return [id, [b.color, b.mark]];
  }));
  expect(marks(s)).toEqual({ general: ["Blue", "#6B7DD9"], office: ["Purple", "#8F6BF0"] });
  await hush.call("space.update", { space: "general", color: "black" });
  await hush.call("space.update", { space: "office", color: "Black" });
  s = await hush.waitFor("two black Spaces", s => marks(s).general[0] === "Black" && marks(s).office[0] === "Black");
  expect(marks(s)).toEqual({ general: ["Black", "#000000"], office: ["Black", "#000000"] });
  await hush.capture("space-black-light");
  await hush.call("debug.appearance", { name: "dark" });
  s = await hush.waitFor("the pale marks", s => marks(s).general[1] === "#EBEBED" && marks(s).office[1] === "#EBEBED");
  expect(marks(s)).toEqual({ general: ["Black", "#EBEBED"], office: ["Black", "#EBEBED"] });
  await hush.capture("space-black-dark");
  await hush.call("space.update", { space: "general", color: "blue" });
  await hush.call("space.update", { space: "office", color: "purple" });
  await hush.waitFor("the colors back", s => marks(s).general[0] === "Blue" && marks(s).office[0] === "Purple");
  expect(await hush.call("debug.appearance", { name: "sepia" }).catch((e: any) => String(e.message ?? e))).toContain("args.name must be light or dark");
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  await hush.call("space.update", { space: "personal", icon: "" });
  await hush.call("space.update", { space: "office", icon: "" });
  await hush.waitFor("the dots back", s => set(s).personal === null && set(s).office === null);
  await hush.menu(...center(button(await hush.state()).frame), "Use Color Dot");
  await hush.waitFor("the Campus dot", s => button(s).icon === null);
  expect(saved().icon).toBeUndefined();
});

test("the Space's name and button rename the Space and pick its color, and every place that shows the name follows", async () => {
  const button = (s: any, id = "campus") => s.sidebar.spaces.find((b: any) => b.id === id);
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === "campus");
  const start = await hush.state();
  expect(start.sidebar.spaceTitle.text).toBe("Campus");
  expect(button(start)).toMatchObject({ name: "Campus", color: "Red" });
  expect(start.tint).toBe("#D9383D");

  await hush.menu(...center(start.sidebar.spaceTitle.frame), "Rename Space…");
  const asked = await asking("Rename Campus");
  expect(asked.ask).toMatchObject({ text: "Campus", message: "The Space keeps its tabs, sign-ins and agents." });
  expect(askButtons(asked)).toEqual([["Rename", "↩", "primary"], ["Cancel", "esc", "plain"]]);
  // A click outside the dialog cancels, like the command bar, and the name stays.
  await hush.type("Nope");
  await hush.click(asked.ask.frame.x - 40, asked.ask.frame.y + 20);
  const canceled = await hush.waitFor("the ask gone and the page focused", s => !s.ask && s.responder.inPage);
  expect(canceled.sidebar.spaceTitle.text).toBe("Campus");
  await hush.menu(...center(start.sidebar.spaceTitle.frame), "Rename Space…");
  // A click in the dialog keeps it up, and the name is still selected, so typing replaces it.
  const again = await asking("Rename Campus");
  await hush.click(again.ask.frame.x + 30, again.ask.frame.y + 12);
  expect((await hush.state()).ask.title).toBe("Rename Campus");
  await hush.type("School");
  await hush.capture("ask-rename");
  await hush.key("return");
  const renamed = await hush.waitFor("the School name", s => s.sidebar.spaceTitle?.text === "School");
  expect(button(renamed).name).toBe("School");
  expect(saved()).toMatchObject({ id: "campus", name: "School" });
  await hush.key("t", "cmd");
  await hush.type("schoo");
  const bar = await hush.waitFor("the School command", s => s.commandBar.rows.some((r: any) => r.kind === "command"));
  expect(bar.commandBar.rows.find((r: any) => r.kind === "command")).toMatchObject({ title: "School", detail: "Spaces, ⌃2" });
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);

  // Agents pick a Space by name or id, so a second Space answering to one name is refused.
  await hush.menu(...center(button(await hush.state()).frame), "Rename Space…");
  const taken = await asking("Rename School");
  await hush.type("general");
  // The button does what Return does.
  await hush.click(...center(taken.ask.buttons[0].frame));
  await hush.waitFor("the taken toast", s => s.toast.shown && s.toast.text === "Another Space is already named General");
  await hush.menu(...center(button(await hush.state()).frame), "Rename Space…");
  await asking("Rename School");
  await hush.type("   ");
  await hush.key("return");
  await hush.waitFor("the empty toast", s => s.toast.shown && s.toast.text === "A Space needs a name");
  expect(button(await hush.state()).name).toBe("School");
  expect(saved().name).toBe("School");

  await hush.menu(...center(button(await hush.state()).frame), "Color > Teal");
  const teal = await hush.waitFor("School in teal", s => button(s).color === "Teal");
  expect(teal.tint).toBe("#34A8B5");
  expect(button(teal, "general").color).toBe("Blue");
  expect(saved().color).toBe("#34A8B5");
  await hush.capture("space-renamed");
  // The menu shows the colors as swatches with the Space's own color checked, and Black ends them.
  const names = ["Blue", "Purple", "Pink", "Red", "Orange", "Yellow", "Green", "Teal", "Gray", "Black"];
  expect(await hush.menu(...center(button(teal).frame), "Color > Black")).toEqual({ items: names, checked: ["Teal"] });
  const black = await hush.waitFor("School in black", s => button(s).color === "Black");
  expect(black.tint).toBe("#000000");
  expect(saved().color).toBe("#000000");
  for (const look of ["dark", "light"]) {
    await hush.call("debug.appearance", { name: look });
    const shot = await hush.menuShot(...center(button(black).frame), "Color", `space-colors-${look}`);
    expect(shot.swatches.map((w: any) => [w.name, w.picked])).toEqual(names.map(name => [name, name === "Black"]));
    // Two rows of five, each swatch a 26 pt target.
    expect(shot.swatches.map((w: any) => [w.frame.w, w.frame.h])).toEqual(names.map(() => [26, 26]));
    expect(new Set(shot.swatches.map((w: any) => w.frame.y)).size).toBe(2);
    await hush.capture(`space-black-${look}-window`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  expect((await hush.menu(...center(button(black).frame), "Color > Teal")).checked).toEqual(["Black"]);
  await hush.waitFor("School in teal again", s => button(s).color === "Teal" && s.tint === "#34A8B5");
});

test("Edit Sites on a Space's menu or the Spaces menu sets the sites whose links open in that Space", async () => {
  const button = (s: any) => s.sidebar.spaces.find((b: any) => b.id === "campus");
  const sites = () => savedSpaces().find((s: any) => s.id === "campus").sites;
  const sheet = (name = "School") => asking(`Sites for ${name}`);
  const done = async (text: string, key = "return") => {
    await hush.type(text);
    await hush.key(key);
    await askGone();
  };

  // The field holds the list with a comma and the cursor at the end, so typing adds to the site Campus has.
  await hush.call("space.update", { space: "campus", sites: ["example.edu"] });
  await hush.menu(...center(button(await hush.state()).frame), "Edit Sites…");
  const asked = await sheet();
  expect(asked.ask).toMatchObject({ text: "example.edu, ", placeholder: "example.com, docs.example.com" });
  expect(askButtons(asked)).toEqual([["Save", "↩", "primary"], ["Cancel", "esc", "plain"]]);
  await done("https://localhost:3000/x www.Gradescope.com");
  const added = ["example.edu", "localhost", "gradescope.com"];
  expect(sites()).toEqual(added);
  expect((await hush.state()).spaces.find((s: any) => s.id === "campus").sites).toEqual(added);

  await hush.key("1", "ctrl");
  await hush.waitFor("General shown", s => s.space === "general");
  const url = fixtures.url("/second").replace("127.0.0.1", "localhost");
  await hush.newTab(url);
  await hush.waitFor("the localhost tab in Campus", s => s.space === "campus" && s.page?.url === url);

  const s = await bar("edit sites");
  const at = s.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === "Edit Sites…");
  expect(s.commandBar.rows[at]).toMatchObject({ detail: "Spaces" });
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
  await sheet();
  await done("canvas.instructure.com");
  expect(sites()).toEqual([...added, "canvas.instructure.com"]);

  await hush.menu(...center((await hush.state()).sidebar.spaceTitle.frame), "Edit Sites…");
  await sheet();
  await done("example.com", "escape");
  expect(sites()).toEqual([...added, "canvas.instructure.com"]);
});

test("New Space adds a Space on a new profile or on another Space's, with that Space's pinned tabs when asked, and the bar fits nine", async () => {
  const button = (s: any, id: string) => s.sidebar.spaces.find((b: any) => b.id === id);
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
  const open = async () => {
    const s = await bar("new space");
    const at = s.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === "New Space…");
    expect(s.commandBar.rows[at]).toMatchObject({ detail: "Spaces" });
    for (let i = 0; i < at; i++) await hush.key("down");
    await hush.key("return");
    const asked = await asking("New Space");
    expect(asked.ask).toMatchObject({ text: "", placeholder: "Name", message: "The Space gets its own tabs and agents." });
    expect(asked.commandBar.shown).toBe(false);
    return asked;
  };
  const pick = async (asked: any, from: string) => {
    await hush.menu(...center(asked.ask.form.sourceFrame), from);
    return hush.waitFor(`Start From ${from}`, s => s.ask?.form?.source === from);
  };
  const create = async (name: string, from?: string, pinned = false) => {
    const asked = await open();
    await hush.type(name);
    if (from) await pick(asked, from);
    if (pinned) {
      await hush.click(...center(asked.ask.form.pinnedFrame));
      await hush.waitFor("the pinned switch on", s => s.ask?.form?.pinned === true);
    }
    await hush.key("return");
    await askGone();
  };
  const shown = (id: string) => hush.waitFor(`${id}'s start tab`, s => s.space === id && s.page?.url === fixtures.url("/hello"));

  // The form starts on the shown Space, so a new Space shares its profile unless the user picks another.
  const asked = await open();
  expect(asked.ask.form).toMatchObject({
    from: "campus", source: "School", items: ["New Profile", "", "General", "School", "Office", "Personal"], pinned: false,
    pinnedEnabled: true, pinnedLabel: "Copy School's Pinned Tabs", line: "Shares sign-ins, history and extensions with School.",
  });
  await hush.type("Reading");
  await hush.capture("ask-new-space");
  const fresh = await pick(asked, "New Profile");
  // The switch has nothing to copy from a new profile, so it stays in place, off and dim.
  expect(fresh.ask.form).toMatchObject({
    from: null, pinned: false, pinnedEnabled: false, pinnedLabel: "Copy Pinned Tabs", line: "Starts with no sign-ins, history or extensions.",
  });
  expect(fresh.ask.form.pinnedFrame).toEqual(asked.ask.form.pinnedFrame);
  expect(fresh.ask).toMatchObject({ text: "Reading", focused: true });
  await hush.capture("ask-new-space-profile");
  await hush.key("return");
  await askGone();
  const made = await shown("reading");
  // School took Teal and the rest keep their own, so Pink is the first color no Space shows.
  expect(button(made, "reading")).toMatchObject({ name: "Reading", color: "Pink" });
  expect(made.tint).toBe("#E0609E");
  expect(loaded(made)).toEqual(["general", "campus", "reading"]);
  expect(made.counts.browsers).toBe(3);
  const reading = saved().at(-1);
  expect(reading).toMatchObject({ id: "reading", name: "Reading", color: "#E0609E" });
  expect(saved().filter((s: any) => s.profile === reading.profile)).toHaveLength(1);
  expect(hush.log()).toContain("space added: reading on a new profile");
  const row = await bar("readin");
  expect(row.commandBar.rows.find((r: any) => r.kind === "command")).toMatchObject({ title: "Reading", detail: "Spaces, ⌃5" });
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);

  await create("general");
  await hush.waitFor("the taken toast", s => s.toast.shown && s.toast.text === "Another Space is already named General");
  await create("  ");
  await hush.waitFor("the empty toast", s => s.toast.shown && s.toast.text === "A Space needs a name");
  expect(saved()).toHaveLength(5);

  await create("Six", "New Profile");
  await shown("six");
  expect(saved().filter((s: any) => s.profile === folder("six"))).toHaveLength(1);

  // General gets a pinned tab, so Seven has one to copy.
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  await hush.key("d", "cmd", "shift");
  const pinned = (await hush.waitFor("General's tab pinned", s => s.tabs.general.pinned.length === 1)).tabs.general.pinned[0];
  const browsers = (await hush.state()).counts.browsers;
  await create("Seven", "General", true);
  const seven = await shown("seven");
  expect(folder("seven")).toBe(folder("general"));
  expect(hush.log()).toContain("space added: seven on the profile of general with its pinned tabs");
  // Each Space keeps its own tabs, so the copy is a new tab on the pinned page that loads only when shown.
  expect(seven.tabs.seven.pinned.map((t: any) => [t.url, t.loaded])).toEqual([[pinned.url, false]]);
  expect(seven.tabs.seven.pinned[0].id).not.toBe(pinned.id);
  expect(seven.tabs.seven.open.map((t: any) => t.url)).toEqual([fixtures.url("/hello")]);
  expect(seven.tabs.general.pinned.map((t: any) => t.id)).toEqual([pinned.id]);
  // A Space on a shared profile still gets a browser of its own, and it reads the history General made.
  expect(seven.counts.browsers).toBe(browsers + 1);
  const history = (await hush.call("debug.history", { space: "seven", search: "second" }) as any).rows;
  expect(history.map((r: any) => r.title)).toContain("Second");
  await hush.capture("space-from-general");

  // Eight starts on Seven, which shares General's profile, and the switch stays off.
  const eighth = await open();
  expect(eighth.ask.form).toMatchObject({
    from: "seven", source: "Seven", pinnedEnabled: true, line: "Shares sign-ins, history and extensions with Seven and General.",
  });
  await hush.type("Eight");
  await hush.key("return");
  await askGone();
  const eight = await shown("eight");
  expect(folder("eight")).toBe(folder("general"));
  expect(eight.tabs.eight.pinned).toEqual([]);
  await create("Nine");
  await shown("nine");
  expect(folder("nine")).toBe(folder("general"));
  const full = await hush.state();
  const frames = full.sidebar.spaces.map((b: any) => b.frame);
  expect(frames).toHaveLength(9);
  expect(frames[0].x).toBeGreaterThanOrEqual(8);
  expect(frames[8].x + frames[8].w).toBeLessThanOrEqual(full.sidebar.width - 8);
  for (let i = 1; i < 9; i++) expect(frames[i].x).toBeGreaterThan(frames[i - 1].x + frames[i - 1].w + 3.99);
  await hush.capture("nine-spaces");

  const none = await bar("new space");
  expect(none.commandBar.rows.some((r: any) => r.title === "New Space…")).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  // At the limit the Space bar's menu drops New Space and keeps Downloads.
  expect((await hush.menu(...barGap(full), "Downloads")).items).toEqual(["Downloads"]);
  await hush.waitFor("the downloads panel", s => s.sidebar.downloadsPanel.shown);
  await hush.menu(...barGap(full), "Downloads");
  await hush.waitFor("the downloads panel gone", s => !s.sidebar.downloadsPanel.shown);
});

test("Spaces on one profile share cookies, and Move to Space between them keeps the page with its history, typed text and lend", async () => {
  // Nine shares General's profile, so it reads the cookie General set, while Six on a profile of its own reads none.
  await hush.open(fixtures.url("/jar"));
  await hush.waitFor("Nine's jar", s => s.space === "nine" && s.page?.title === "Jar space=general");
  await hush.key("6", "ctrl");
  await hush.waitFor("Six", s => s.space === "six" && !s.page?.loading);
  await hush.open(fixtures.url("/jar"));
  await hush.waitFor("Six's jar", s => s.space === "six" && s.page?.title === "Jar empty");

  await hush.key("1", "ctrl");
  let s = await hush.waitFor("General", s => s.space === "general" && !s.page?.loading);
  const before = s.tabs.general.active;
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("a new tab on Hello", s => s.tabs.general.active !== before && s.page?.title === "Hello" && !s.page.loading);
  await hush.open(fixtures.url("/keep-a"));
  const kept = await hush.waitForPage("keep-a", p => p.url().endsWith("/keep-a"));
  await kept.fill("#box", "draft");
  s = await hush.waitFor("the draft in the title", s => / tdraft h2 /.test(s.page?.title ?? ""));
  const tab = s.tabs.general.active;
  await hush.key("l", "cmd", "shift");
  s = await hush.waitFor("the tab lent", s => s.lends[0]?.tab === tab);
  expect(s.lends[0]).toMatchObject({ space: "general", mode: "read" });
  const title = s.page.title;
  const pages = s.counts.pages;
  await hush.menu(...center(row(s, tab).frame), "Move to Space > Nine");
  s = await hush.waitFor("the tab shown in Nine", s => s.space === "nine" && s.tabs.nine.active === tab && s.toast.text === "Moved to Nine");
  // The page itself moved, so it kept its load time, history and draft, no page closed or opened, and the lend went along.
  expect(s.page).toMatchObject({ title, canGoBack: true, loading: false });
  expect(s.counts.pages).toBe(pages);
  expect(s.lends).toMatchObject([{ space: "nine", tab, mode: "read" }]);
  expect(s.tabs.general.open.some((t: any) => t.id === tab)).toBe(false);
  expect(s.tabs.general.active).toBe(before);
  expect(hush.log()).toContain("1 of 1 moved tabs kept their pages in nine");
  await hush.capture("moved-to-sibling");
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend over", s => s.lends.length === 0);
});

test("Delete Space takes a Space and its tabs, keeps a profile other Spaces use, and never takes General or a Space with agents at work", async () => {
  const button = (s: any, id: string) => s.sidebar.spaces.find((b: any) => b.id === id);
  const ask = async () => {
    const s = await bar("delete space");
    const at = s.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === "Delete Space…");
    expect(at).toBeGreaterThanOrEqual(0);
    for (let i = 0; i < at; i++) await hush.key("down");
    await hush.key("return");
  };
  const sheet = (name = "Nine") => asking(`Delete ${name}?`);
  const sheetGone = askGone;

  await hush.key("l", "cmd", "shift");
  const lent = await hush.waitFor("Nine's tab lent", s => s.lends[0]?.space === "nine");
  const browsers = lent.counts.browsers;
  // Nothing brings a Space back, so Escape and Return both cancel.
  for (const key of ["escape", "return"]) {
    await ask();
    const asked = await sheet();
    expect(asked.ask).toMatchObject({ text: null, destructive: true });
    // Nine shares General's profile, so the sign-ins stay with the Spaces still on it.
    expect(asked.ask.message).toBe("Its tabs go for good. Its sign-ins, history and site data stay, since General, Seven and Eight use its " +
      "profile. This can't be undone.");
    expect(askButtons(asked)).toEqual([["Delete Space", "⌘⌫", "destructive"], ["Cancel", "↩", "primary"]]);
    if (key === "escape") await hush.capture("ask-delete");
    await hush.key(key);
    await sheetGone();
    expect(savedSpaces()).toHaveLength(9);
  }
  // The Cancel button backs out too.
  await ask();
  await hush.click(...center((await sheet()).ask.buttons[1].frame));
  await sheetGone();
  expect(savedSpaces()).toHaveLength(9);
  const shared = folder("nine");
  await ask();
  await sheet();
  await hush.key("delete", "cmd");
  const gone = await hush.waitFor("Nine deleted", s => !button(s, "nine") && s.space === "eight");
  expect(gone.toast).toMatchObject({ shown: true, text: "Deleted Nine", action: null, button: null });
  expect(gone.lends).toEqual([]);
  // Only Nine's own browser closes, so General, Seven and Eight keep their pages on the profile.
  expect(gone.counts.browsers).toBe(browsers - 1);
  expect(gone.spaces.find((s: any) => s.id === "general")).toMatchObject({ loaded: true });
  // The engine takes a deleted profile off the disk only at quit, so the log says which profile Hush let go.
  expect(hush.log()).toContain("space deleted: nine, its profile stays with general seven eight");
  expect(existsSync(join(profiles, "User Data", shared))).toBe(true);
  expect(savedSpaces().map((s: any) => s.id)).not.toContain("nine");
  await hush.waitFor("nine gone from tabs.json", () => !Object.keys(JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8")).spaces).includes("nine"));

  await hush.menu(...center(button(gone, "seven").frame), "Delete Space…");
  // A click on Delete Space deletes, the same as Cmd+Delete.
  await hush.click(...center((await sheet("Seven")).ask.buttons[0].frame));
  await hush.waitFor("Seven deleted", s => !button(s, "seven") && s.space === "eight");
  const row = await bar("eigh");
  expect(row.commandBar.rows.find((r: any) => r.kind === "command")).toMatchObject({ title: "Eight", detail: "Spaces, ⌃7" });
  await closeBar();

  await hush.call("task.start", { name: "reader", space: "eight", allow: ["*"] });
  await ask();
  await hush.waitFor("the tasks toast", s => s.toast.shown && s.toast.text === "End Eight's agent tasks first");
  expect((await hush.state()).ask).toBeNull();
  await hush.call("task.end", { name: "reader" });
  await hush.waitFor("the toast gone", s => !s.toast.shown, 5000);
  // A task can start while the ask is up, so Delete Space checks again on the click.
  await ask();
  await sheet("Eight");
  await hush.call("task.start", { name: "lookup", space: "eight", allow: ["*"] });
  await hush.key("delete", "cmd");
  await hush.waitFor("the tasks toast again", s => !s.ask && s.toast.shown && s.toast.text === "End Eight's agent tasks first");
  expect(savedSpaces()).toHaveLength(7);
  await hush.call("task.end", { name: "lookup" });
  await ask();
  expect((await sheet("Eight")).ask.message).toBe("Its tabs go for good. Its sign-ins, history and site data stay, since General uses its " +
    "profile. This can't be undone.");
  await hush.key("delete", "cmd");
  await hush.waitFor("Eight deleted", s => !button(s, "eight") && s.space === "six");
  await hush.capture("space-deleted");

  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  const none = await bar("delete space");
  expect(none.commandBar.rows.some((r: any) => r.title === "Delete Space…")).toBe(false);
  await closeBar();
});

// Each kind of site data sits in a subfolder of its own, so a check that reads only cookies would miss one the move lost.
const writeKinds = (page: Page) => page.evaluate(async () => {
  await new Promise((done, fail) => {
    const open = indexedDB.open("moved", 1);
    open.onupgradeneeded = () => open.result.createObjectStore("kv");
    open.onerror = () => fail(open.error);
    open.onsuccess = () => {
      const tx = open.result.transaction("kv", "readwrite");
      tx.objectStore("kv").put("campus", "space");
      tx.oncomplete = () => { open.result.close(); done(null); };
      tx.onerror = () => fail(tx.error);
    };
  });
  await (await caches.open("moved")).put("/cached", new Response("campus"));
  const worker = "serviceWorker" in navigator;
  if (worker) {
    await navigator.serviceWorker.register("/notes-worker.js");
    await navigator.serviceWorker.ready;
  }
  return worker;
});
const readKinds = (page: Page) => page.evaluate(async () => {
  const idb = await new Promise(done => {
    const open = indexedDB.open("moved");
    open.onerror = () => done(null);
    open.onsuccess = () => {
      if (!open.result.objectStoreNames.contains("kv")) { open.result.close(); return done(null); }
      const get = open.result.transaction("kv").objectStore("kv").get("space");
      get.onsuccess = () => { open.result.close(); done(get.result ?? null); };
      get.onerror = () => { open.result.close(); done(null); };
    };
  });
  const cached = await (await caches.open("moved")).match("/cached");
  const workers = "serviceWorker" in navigator
    ? (await navigator.serviceWorker.getRegistrations()).map(r => new URL(r.active?.scriptURL ?? r.installing?.scriptURL ?? "", location.href).pathname)
    : null;
  return { cookie: document.cookie, local: localStorage.space ?? null, idb, cache: cached ? await cached.text() : null, workers };
});
const every = { cookie: "space=campus", local: "campus", idb: "campus", cache: "campus", workers: ["/notes-worker.js"] };
let relaunched = "";

// The extension's popup reads its own storage and grant, so the check sees what the extension itself sees.
const moving = join(runDir, "moving-extension");
let movingID = "";
const popup = async () => {
  const icon = (await hush.waitFor("the extension's icon", s => s.extensions.actions.some((a: any) => a.id === movingID && a.shown)))
    .extensions.actions.find((a: any) => a.id === movingID);
  await hush.click(...center(icon.frame));
  return (await hush.waitFor("the extension's popup", s => s.extensions.popup?.id === movingID && s.extensions.popup.focused
    && s.extensions.popup.title.startsWith("ready "))).extensions.popup.title;
};
const closePopup = async () => {
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => !s.extensions.popup);
};

test("Campus's page keeps IndexedDB, a Cache API entry and a service worker, and an extension keeps its storage and grant, in the store Campus has", async () => {
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus");
  const kinds = fixtures.url("/hello?kinds");
  await hush.open(kinds);
  await hush.waitFor("Campus's page", s => s.page?.url === kinds && !s.page.loading);
  const page = await hush.waitForPage("Campus's page", p => p.url() === kinds);
  expect(await writeKinds(page)).toBe(true);
  expect(await readKinds(page)).toEqual(every);
  mkdirSync(moving, { recursive: true });
  writeFileSync(join(moving, "manifest.json"), JSON.stringify({
    manifest_version: 3, name: "Moving Data", version: "1.0", permissions: ["storage"], optional_permissions: ["clipboardWrite"],
    action: { default_title: "Moving Data", default_popup: "popup.html" },
  }));
  writeFileSync(join(moving, "popup.html"),
    `<!doctype html><title>Popup</title><body style="width:220px;height:120px;margin:0"><input id="q" autofocus><script src="popup.js"></script></body>`);
  writeFileSync(join(moving, "popup.js"), `const q = document.getElementById("q");
const show = async () => {
  const { mark } = await chrome.storage.local.get("mark");
  const clip = await chrome.permissions.contains({ permissions: ["clipboardWrite"] });
  document.title = "ready " + (mark ?? "none") + " " + (clip ? "clipboard" : "no clipboard");
};
q.addEventListener("focus", show);
if (document.activeElement === q) show();
q.addEventListener("keydown", async event => {
  if (event.key === "m") { await chrome.storage.local.set({ mark: "campus" }); await show(); }
  if (event.key === "c") await chrome.permissions.request({ permissions: ["clipboardWrite"] });
});
`);
  const made = await hush.call("debug.extension", { path: moving });
  expect(made.ok).toBe(true);
  movingID = made.id;
  expect(await popup()).toBe("ready none no clipboard");
  await hush.type("m");
  await hush.waitFor("the mark", s => s.extensions.popup?.title === "ready campus no clipboard");
  // Chrome's rules give cookies no warning line, so Chrome grants it with no ask, and the popup asks for clipboardWrite to bring the prompt.
  await hush.type("c");
  const asked = await hush.waitFor("the permission prompt", s => s.permission !== null);
  expect(asked.permission.lines).toEqual(["Modify data you copy and paste"]);
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the prompt and popup gone", s => s.permission === null && s.extensions.popup === null);
  expect(await popup()).toBe("ready campus clipboard");
  await closePopup();
  // Campus's controller kept its data where WebKit puts it for a controller with an id, the way Hush did before the box.
  expect(existsSync(join(oldData("campus"), movingID))).toBe(true);
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

// The stores move once, straight into the box, so a launch whose engine folder stays outside opens Campus's old store where it is.
test("a launch whose engine folder stays outside the box moves no store and opens Campus's old one in place", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env });
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(hush.log()).toContain("webkit: the engine folder sits outside the box, so every old store stays where it is");
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus's page", s => s.space === "campus" && s.page?.url === fixtures.url("/hello?kinds") && !s.page.loading);
  const page = await hush.waitForPage("Campus's page", p => p.url() === fixtures.url("/hello?kinds"));
  expect(await page.evaluate(() => document.cookie)).toBe("space=campus");
  expect(existsSync(join(profiles, "User Data", folder("campus"), "WebKit"))).toBe(false);
  expect(existsSync(campusOld)).toBe(true);
  expect(existsSync(join(profiles, "WebKit Stores.moved"))).toBe(false);
  // Hush keeps an extension's grants in the profile's folder, so the relaunch and every move after it keep the clipboardWrite grant.
  relaunched = await popup();
  expect(relaunched).toBe("ready campus clipboard");
  await closePopup();
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

// A move a launch can't finish leaves the old folders where they are, so a later launch with the book back still has them to move.
let bookText = "";
const campusFolder = () => join(profiles, "User Data", folder("campus"));
const marker = () => join(profiles, "WebKit Stores.moved");
const census = (named: number, unnamed: number) => "FAIL webkit: old stores or extension folders are still in WebKit's own folders, " +
  `${named} the book names and ${unnamed} it never named, so the move isn't done`;
const unlocked = "FAIL the folder's lock file can't be opened, so this launch moves no store and removes no deleted folder: 21";
const unmoved = (what: string) => `FAIL webkit: a profile's ${what} didn't move into its folder: NSCocoaErrorDomain 513`;
const lock = () => join(hush.dir, "Hush.lock");
let held = "";
const readsCampus = async (tag: string) => {
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus");
  const url = fixtures.url(`/hello?${tag}`);
  await hush.open(url);
  await hush.waitFor("Campus's page", s => s.page?.url === url && !s.page.loading);
  const page = await hush.waitForPage("Campus's page", p => p.url() === url);
  expect(await readKinds(page)).toEqual(every);
  expect(await popup()).toBe(relaunched);
  await closePopup();
  // The next launch shows the last Space, so each launch ends on General.
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
};

test("a launch that finds the guarded folder moves the profiles into it, and every Space keeps its cookies", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  const old = profiles;
  const kept = folder("campus");
  expect(existsSync(join(old, "User Data", kept))).toBe(true);
  // The broken book names no store, so the old extension folder's path comes from the book before it breaks.
  const data = join(oldData("campus"), movingID);
  expect(existsSync(campusOld)).toBe(true);
  // A book Hush can't read names no store, so this launch must leave Campus's where it is.
  bookText = readFileSync(join(old, "WebKit Profiles.json"), "utf8");
  writeFileSync(join(old, "WebKit Profiles.json"), "[{\"name\":\"Gen");
  mkdirSync(join(hush.dir, "Guard"));
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env });
  profiles = join(hush.dir, "Guard", "Engine");
  const moved = await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(moved.profile).toEqual({ dir: profiles, guarded: true, moved: true, entitled: false });
  expect(existsSync(old)).toBe(false);
  expect(existsSync(`${old}.moved`)).toBe(true);
  expect(existsSync(join(profiles, "User Data", kept))).toBe(true);
  expect(await hush.page().evaluate(() => document.cookie)).toBe("space=general");
  expect(await hush.page().evaluate(() => localStorage.space)).toBe("general");
  expect(hush.log()).toContain("profile moved into the guarded folder");
  expect(hush.log()).toContain("FAIL webkit: the profile book can't be read, so no store moved");
  expect(existsSync(campusOld)).toBe(true);
  expect(existsSync(data)).toBe(true);
  expect(existsSync(join(profiles, "User Data", kept, "WebKit"))).toBe(false);
  expect(existsSync(join(profiles, "WebKit Stores.moved"))).toBe(false);
});

// The marker means no old folder is left, so a launch whose book names none of them leaves them and writes no marker.
test("a launch whose book names no old store leaves Campus's where it is, counts what is left and writes no marker", async () => {
  const quit = await hush.quit();
  expectQuit(quit, { failLines: ["FAIL WebKit Profiles.json isn't readable, so it moved aside to WebKit Profiles.broken.json",
    "FAIL webkit: the profile book can't be read, so no store moved"] });
  nextLog();
  expect(book().map((e: any) => e.folder)).not.toContain(folder("campus"));
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env });
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(hush.log()).toContain(census(0, 2));
  expect(existsSync(campusOld)).toBe(true);
  expect(existsSync(join(campusFolder(), "WebKit"))).toBe(false);
  expect(existsSync(marker())).toBe(false);

  // A loaded profile's folder waits for the next launch, so the launch below that has no lock has one to leave alone.
  await hush.call("space.create", { name: "Held", from: "new" });
  const made = await hush.waitFor("Held in the Space bar", s => s.sidebar.spaces.some((b: any) => b.id === "held"));
  await hush.key(String(made.sidebar.spaces.findIndex((b: any) => b.id === "held") + 1), "ctrl");
  await hush.waitFor("Held's start tab", s => s.space === "held" && s.page?.url === fixtures.url("/hello") && !s.page.loading);
  held = folder("held");
  deletedFolders.push(held);
  await hush.menu(...center((await hush.state()).sidebar.spaces.find((b: any) => b.id === "held").frame), "Delete Space…");
  await asking("Delete Held?");
  await hush.key("delete", "cmd");
  await hush.waitFor("Held's data cleared", () => hush.log().includes("a deleted profile's site and extension data were cleared"));
  expect(book().find((e: any) => e.folder === held)).toMatchObject({ removing: true });
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

// A second launch may run beside one that holds the lock, so a launch that can't open it moves nothing and removes nothing.
test("a launch that can't open the folder's lock moves no store, removes no deleted folder and reads Campus's data where it sits", async () => {
  const quit = await hush.quit();
  expectQuit(quit, { failLines: [census(0, 2)] });
  nextLog();
  // The book from before it broke names Campus's old store, and the one since names Held's waiting folder, so this launch gets both.
  const before = JSON.parse(bookText);
  writeFileSync(join(profiles, "WebKit Profiles.json"),
    JSON.stringify([...before, ...book().filter((e: any) => !before.some((o: any) => o.folder === e.folder))]));
  rmSync(lock(), { force: true });
  mkdirSync(lock());
  hush = await Hush.launch("spaces", { dir: hush.dir, args: [...args, "--hush-default-store-view"], env });
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(hush.log()).toContain(unlocked);
  expect(hush.log()).not.toContain("moved into its folder");
  expect(hush.log()).not.toContain("left the disk");
  expect(existsSync(join(profiles, "User Data", held))).toBe(true);
  expect(book().find((e: any) => e.folder === held)).toMatchObject({ removing: true });
  await readsCampus("unlocked");
  expect(existsSync(campusOld)).toBe(true);
  expect(existsSync(oldData("campus"))).toBe(true);
  expect(existsSync(join(campusFolder(), "WebKit"))).toBe(false);
  expect(existsSync(join(campusFolder(), "WebExtensions"))).toBe(false);
  expect(existsSync(marker())).toBe(false);
});

// A move that fails leaves the data where it was, so the profile reads it there and the next launch still has it to move.
test("a launch whose moves fail reads Campus's data in WebKit's own folders and makes no new place for it", async () => {
  const quit = await hush.quit();
  expectQuit(quit, { failLines: [unlocked, "FAIL webkit: a WKWebView opened on a store Hush didn't make, such as WebKit's default one outside every profile"] });
  nextLog();
  rmSync(lock(), { recursive: true });
  hush = await readOnly([oldStores, oldExtensions], () => Hush.launch("spaces", { dir: hush.dir, args, env }));
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(hush.log()).toContain("a deleted profile's files left the disk at launch");
  expect(existsSync(join(profiles, "User Data", held))).toBe(false);
  expect(hush.log()).toContain(unmoved("store"));
  expect(hush.log()).toContain(unmoved("extension data"));
  expect(hush.log()).toContain(census(2, 0));
  await readsCampus("failed");
  expect(existsSync(campusOld)).toBe(true);
  expect(existsSync(oldData("campus"))).toBe(true);
  expect(existsSync(join(campusFolder(), "WebKit"))).toBe(false);
  expect(existsSync(join(campusFolder(), "WebExtensions"))).toBe(false);
  expect(existsSync(marker())).toBe(false);
});

// The store can move while the extension data can't, so each place opens where its data sits and a later launch moves the rest.
test("a launch that moves Campus's store but not its extension data reads the store in Campus's folder and the data where it was", async () => {
  const quit = await hush.quit();
  expectQuit(quit, { failLines: [unmoved("store"), unmoved("extension data"), census(2, 0)] });
  nextLog();
  hush = await readOnly([oldExtensions], () => Hush.launch("spaces", { dir: hush.dir, args, env }));
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  expect(hush.log()).toContain("webkit: a profile's store moved into its folder");
  expect(hush.log()).toContain(unmoved("extension data"));
  expect(hush.log()).toContain(census(1, 0));
  expect(existsSync(campusOld)).toBe(false);
  expect(existsSync(join(campusFolder(), "WebKit"))).toBe(true);
  await readsCampus("half");
  expect(existsSync(oldData("campus"))).toBe(true);
  expect(existsSync(join(campusFolder(), "WebExtensions"))).toBe(false);
  expect(existsSync(marker())).toBe(false);
});

test("a launch with nothing in the way moves Campus's extension data into its folder, writes the marker, and every kind of data reads back", async () => {
  const quit = await hush.quit();
  expectQuit(quit, { failLines: [unmoved("extension data"), census(1, 0)] });
  nextLog();
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env });
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second" && !s.page.loading);
  for (const id of ["general", "campus"]) expect(existsSync(join(profiles, "User Data", folder(id), "WebKit"))).toBe(true);
  expect(existsSync(campusOld)).toBe(false);
  expect(existsSync(oldData("campus"))).toBe(false);
  expect(existsSync(join(campusFolder(), "WebExtensions", movingID))).toBe(true);
  expect(existsSync(marker())).toBe(true);
  expect(hush.log()).toContain("webkit: a profile's extension data moved into its folder");
  expect(hush.log()).toContain("webkit: every store sits in its profile's folder");
  // The moved profile's controller has a new id, and the extension still finds its storage and keeps what a plain relaunch kept.
  await readsCampus("moved");
});

test("after a relaunch the deleted Spaces stay gone, and a Space whose profile hasn't loaded deletes too", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  for (const gone of deletedFolders) expect(existsSync(join(profiles, "User Data", gone))).toBe(false);
  // With the guarded folder out of reach a launch stops, so a blank profile never stands in for the moved one.
  renameSync(join(hush.dir, "Guard"), join(hush.dir, "Guard.away"));
  await expect(Hush.launch("spaces", { dir: hush.dir, args, env })).rejects.toThrow("Hush exited 78 during boot");
  expect(existsSync(join(hush.dir, "Engine"))).toBe(false);
  expect(hush.log()).toContain("the profile moved into the guarded folder, and the folder can't be reached");
  renameSync(join(hush.dir, "Guard.away"), join(hush.dir, "Guard"));
  // Reading loses its saved color here, so the reorder test below has a Space whose color comes from its place.
  const file = join(hush.dir, "spaces.json");
  const saved = JSON.parse(readFileSync(file, "utf8"));
  delete saved.spaces.find((s: any) => s.id === "reading").color;
  writeFileSync(file, JSON.stringify(saved));
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env, cdp: false });
  const back = await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second");
  expect(back.profile).toEqual({ dir: profiles, guarded: true, moved: false, entitled: false });
  expect(back.sidebar.spaces.map((b: any) => b.id)).toEqual(["general", "campus", "office", "personal", "reading", "six"]);
  expect(loaded(back)).not.toContain("six");
  const six = folder("six");
  expect(existsSync(join(profiles, "User Data", six))).toBe(true);

  deletedFolders.push(six);
  await hush.menu(...center(back.sidebar.spaces.find((b: any) => b.id === "six").frame), "Delete Space…");
  // Six is alone on its profile, so the profile goes with it.
  expect((await asking("Delete Six?")).ask.message).toBe("Its tabs, sign-ins, history and site data go for good. This can't be undone.");
  await hush.key("delete", "cmd");
  const gone = await hush.waitFor("Six deleted", s => s.sidebar.spaces.length === 5 && s.toast.text === "Deleted Six");
  expect(gone.space).toBe("general");
  expect(savedSpaces().map((s: any) => s.id)).toEqual(["general", "campus", "office", "personal", "reading"]);

  // A profile loads only when its Space opens, so a Space made from Reading takes Reading's folder from spaces.json.
  expect(loaded(gone)).not.toContain("reading");
  const made = await hush.call("space.create", { name: "Ten", from: "Reading" });
  expect(made.space).toMatchObject({ id: "ten", sharesWith: ["reading"] });
  expect(folder("ten")).toBe(folder("reading"));
  const ten = await hush.waitFor("Ten in the Space bar", s => s.sidebar.spaces.length === 6);
  expect(loaded(ten)).not.toContain("reading");
  expect(loaded(ten)).not.toContain("ten");
  expect(ten.space).toBe("general");

  // A browser that takes over its profile must not answer another browser's dialog, so this checks Reading's
  // confirm waits through a switch to Ten and back.
  await hush.key("5", "ctrl");
  await hush.waitFor("Reading", s => s.space === "reading" && !s.page?.loading);
  await hush.open(fixtures.url("/confirm"));
  await hush.waitFor("the confirm", s => s.sheet?.message === "ok?");
  await hush.key("6", "ctrl");
  await hush.waitFor("Ten on Reading's profile", s => s.space === "ten" && !s.sheet && s.page?.title === "Hello");
  await hush.key("5", "ctrl");
  // WebKit sends a title the page set before its dialog only once the dialog is answered, so the address names the page there.
  const confirmPage = (s: any) => s.page?.url === fixtures.url("/confirm");
  await hush.waitFor("the confirm back", s => s.space === "reading" && s.sheet?.message === "ok?" && confirmPage(s));
  await hush.key("return");
  await hush.waitFor("the confirm answered", s => s.page?.title === "confirm true" && !s.sheet);

  // Reading still uses the profile, so the delete leaves the profile on disk.
  await hush.menu(...center(ten.sidebar.spaces.find((b: any) => b.id === "ten").frame), "Delete Space…");
  expect((await asking("Delete Ten?")).ask.message).toBe("Its tabs go for good. Its sign-ins, history and site data stay, since Reading " +
    "uses its profile. This can't be undone.");
  await hush.key("delete", "cmd");
  await hush.waitFor("Ten deleted", s => s.sidebar.spaces.length === 5 && s.toast.text === "Deleted Ten");
  expect(hush.log()).toContain("space deleted: ten, its profile stays with reading");
  expect(hush.log()).toContain("space deleted: six with its profile");
  expect(savedSpaces().map((s: any) => s.id)).toEqual(["general", "campus", "office", "personal", "reading"]);
});

test("a drag on the Space bar reorders the Spaces, and the menus, Ctrl keys and colors follow", async () => {
  const ids = (s: any) => s.sidebar.spaces.map((b: any) => b.id);
  const spot = (s: any, id: string) => s.sidebar.spaces.find((b: any) => b.id === id);
  const colors = (s: any) => Object.fromEntries(s.sidebar.spaces.map((b: any) => [b.id, b.color]));
  const start = await hush.state();
  expect(ids(start)).toEqual(["general", "campus", "office", "personal", "reading"]);
  expect(spot(start, "reading").color).toBe("Gray");
  const before = colors(start);

  const school = center(spot(start, "campus").frame);
  await hush.drag(center(spot(start, "reading").frame), school, { release: false });
  const held = await hush.waitFor("School's button slid over", s => Math.abs(spot(s, "campus").frame.x - spot(start, "office").frame.x) < 0.5);
  expect(ids(held)).toEqual(ids(start));
  await hush.drag(school, school, { press: false });
  const moved = await hush.waitFor("Reading second", s => ids(s)[1] === "reading");
  expect(ids(moved)).toEqual(["general", "reading", "campus", "office", "personal"]);
  expect(savedSpaces().map((s: any) => s.id)).toEqual(ids(moved));
  expect(colors(moved)).toEqual(before);
  const row = await bar("readi");
  expect(row.commandBar.rows.find((r: any) => r.kind === "command")).toMatchObject({ title: "Reading", detail: "Spaces, ⌃2" });
  await closeBar();
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  await hush.key("2", "ctrl");
  await hush.waitFor("Reading on Ctrl+2", s => s.space === "reading");

  await hush.drag(center(spot(moved, "personal").frame), center(spot(moved, "general").frame));
  const second = await hush.waitFor("Personal second", s => ids(s)[1] === "personal");
  expect(ids(second)).toEqual(["general", "personal", "reading", "campus", "office"]);
  await hush.drag(center(spot(second, "general").frame), center(spot(second, "office").frame));
  await hush.waitFor("General shown", s => s.space === "general");
  expect(ids(await hush.state())).toEqual(ids(second));
  expect(savedSpaces().map((s: any) => s.id)).toEqual(ids(second));

  await hush.menu(...center(spot(second, "campus").frame), "Move Space Right");
  await hush.waitFor("School last", s => ids(s).at(-1) === "campus");
  const none = await bar("move space");
  expect(none.commandBar.rows.some((r: any) => r.title?.startsWith("Move Space"))).toBe(false);
  await closeBar();
  await hush.key("4", "ctrl");
  await hush.waitFor("Office", s => s.space === "office");
  const rows = await bar("move space left");
  const at = rows.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === "Move Space Left");
  expect(at).toBeGreaterThanOrEqual(0);
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
  const left = await hush.waitFor("Office third", s => ids(s)[2] === "office");
  expect(ids(left)).toEqual(["general", "personal", "office", "reading", "campus"]);
  expect(left.space).toBe("office");
  expect(colors(left)).toEqual(before);
  await hush.capture("spaces-reordered");
});

// WebKit's helpers can write a loaded profile's files back after a remove, so a delete clears the data through WebKit and the folder goes
// at the next launch, before any profile opens.
test("Delete Space clears the profile's site data at once, and its folder leaves the box at the next launch", async () => {
  await hush.call("space.create", { name: "Stored", from: "new" });
  const made = await hush.waitFor("Stored in the Space bar", s => s.sidebar.spaces.some((b: any) => b.id === "stored"));
  await hush.key(String(made.sidebar.spaces.findIndex((b: any) => b.id === "stored") + 1), "ctrl");
  await hush.waitFor("Stored's start tab", s => s.space === "stored" && s.page?.url === fixtures.url("/hello") && !s.page.loading);
  const stored = folder("stored");
  const files = join(profiles, "User Data", stored);
  await hush.waitFor("Stored's store in its folder", () => existsSync(join(files, "WebKit")));
  // A profile made in the box keeps nothing under WebKit's own folder.
  expect(existsSync(oldStore("stored"))).toBe(false);
  deletedFolders.push(stored);
  const mine = fixtures.url("/hello?stored");
  await hush.open(mine);
  await hush.waitFor("Stored's page", s => s.page?.url === mine && !s.page.loading);
  const page = await hush.waitForPage("Stored's page", p => p.url() === mine);
  await page.evaluate(() => { document.cookie = "space=stored; max-age=3600"; });
  const crumbs = async (args: object) => (await hush.call("debug.cookies", args)).cookies.map((c: any) => `${c.name}=${c.value}`);
  await hush.waitFor("Stored's cookie in its store", async () => (await crumbs({ space: "stored" })).includes("space=stored"));
  // A store WebKit made on a folder and Campus's, made by id and moved, each hold every kind, so the run keeps both trees' names side by side.
  await writeKinds(page);
  const tree = (dir: string, depth = 3, at = ""): string[] => depth === 0 || !existsSync(join(dir, at)) ? [] : readdirSync(join(dir, at), { withFileTypes: true })
    .flatMap(e => [join(at, e.name) + (e.isDirectory() ? "/" : ""), ...(e.isDirectory() ? tree(dir, depth - 1, join(at, e.name)) : [])]).sort();
  writeFileSync(join(hush.dir, "layouts.json"), JSON.stringify({ folder: tree(join(files, "WebKit")), moved: tree(join(campusFolder(), "WebKit")) }, null, 1));

  await hush.menu(...center((await hush.state()).sidebar.spaces.find((b: any) => b.id === "stored").frame), "Delete Space…");
  await asking("Delete Stored?");
  await hush.key("delete", "cmd");
  await hush.waitFor("Stored deleted", s => !s.sidebar.spaces.some((b: any) => b.id === "stored"));
  await hush.waitFor("Stored's data cleared", () => hush.log().includes("a deleted profile's site and extension data were cleared, and its folder goes at the next launch"));
  expect(await crumbs({ deleted: true })).toEqual([]);
  expect(existsSync(files)).toBe(true);
  expect(book().find((e: any) => e.folder === stored)).toMatchObject({ removing: true });

  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("spaces", { dir: hush.dir, args, env, cdp: false });
  await hush.waitFor("the relaunch", s => s.space === "general" && s.page?.title === "Second");
  expect(hush.log()).toContain("a deleted profile's files left the disk at launch");
  expect(existsSync(files)).toBe(false);
  expect(book().map((e: any) => e.folder)).not.toContain(stored);
});
