import { afterAll, beforeAll, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S46 arcimport: File > Import from Arc… reads Arc's StorableSidebar.json, here from the test folder's Arc folder, and asks first.
// Each Arc Space's pinned tabs and folders, and the profile's favorites, go after the Hush Space with its name, or into a
// new Space. Splits come over as plain tabs, the ask counts the notes, easels and other tabs that stay in Arc, and a
// second import adds nothing. Each new tab takes the icon Arc's Favicons file has for its page, else for its host,
// written into the Space's own profile.
const fixtures = serveFixtures();
const hello = fixtures.url("/hello");
const local = fixtures.url("/second").replace("127.0.0.1", "localhost");
const nowhere = "https://nowhere.test/";
const red = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAKklEQVR4nGO4o6FBU8QwasGoBaMWjFowasGoBaMWjFowasGoBaMWDBULAIahsD2ItTF0AAAAAElFTkSuQmCC", "base64");
const args = ["--hush-url", hello];
let hush: Hush;
// The test folder already holds Hush's own data, so Arc's files go in a folder of their own.
const arcDir = () => join(hush.dir, "Arc");

const tab = (id: string, parent: string, url: string, title = "", rename: string | null = null) =>
  ({ id, parentID: parent, childrenIds: [], title: rename, data: { tab: { savedURL: url, savedTitle: title } } });
const folder = (id: string, parent: string, title: string, children: string[]) =>
  ({ id, parentID: parent, childrenIds: children, title, data: { list: {} } });
const box = (id: string, kind: string, children: string[], parent: string | null = null) =>
  ({ id, parentID: parent, childrenIds: children, title: null,
     data: kind === "container" ? { itemContainer: { containerType: { spaceItems: {} } } } : { [kind]: {} } });
const space = (id: string, title: string, pinned: string, unpinned: string) =>
  ({ id, title, containerIDs: ["pinned", pinned, "unpinned", unpinned], profile: { default: true } });

// Arc writes each list as an id then its record.
function writeArc() {
  const spaces = [space("s1", "General", "p1", "u1"), space("s2", "Reading", "p2", "u2"), space("s3", "Campus", "p3", "u3")];
  const items = [
    box("p1", "container", ["hello", "work", "split", "mail", "easel", "doc", "file", "local", "nowhere"]), box("u1", "container", ["open"]),
    tab("hello", "p1", hello, "Hello"),
    folder("work", "p1", "Work", ["second", "deep"]),
    tab("second", "work", fixtures.url("/second"), "Second"),
    folder("deep", "work", "Deep", ["third"]),
    tab("third", "deep", fixtures.url("/third"), "Third"),
    box("split", "splitView", ["left", "right"], "p1"),
    tab("left", "split", fixtures.url("/hello?left")), tab("right", "split", fixtures.url("/hello?right")),
    tab("mail", "p1", fixtures.url("/second?mail"), "Inbox (3)", "Mail"),
    box("easel", "easel", [], "p1"), box("doc", "arcDocument", [], "p1"),
    tab("file", "p1", "file:///tmp/notes.txt"),
    tab("local", "p1", local, "Local"), tab("nowhere", "p1", nowhere, "Nowhere"),
    tab("open", "u1", fixtures.url("/third?open")),
    box("p2", "container", ["ra", "rb"]), box("u2", "container", []),
    tab("ra", "p2", fixtures.url("/third?a"), "Reading A"), tab("rb", "p2", fixtures.url("/third?b"), "Reading B"),
    box("p3", "container", []), box("u3", "container", []),
    box("t1", "container", ["fav"]),
    tab("fav", "t1", fixtures.url("/second?fav"), "Fav"),
  ];
  const root = { version: 1, sidebar: { containers: [{ global: {} }, {
    spaces: spaces.flatMap(s => [s.id, s]), items: items.flatMap(i => [i.id, i]), topAppsContainerIDs: [{ default: true }, "t1"],
  }] } };
  mkdirSync(arcDir(), { recursive: true });
  writeFileSync(join(arcDir(), "StorableSidebar.json"), JSON.stringify(root));
  writeFavicons();
}

// Arc saw an icon on another page of 127.0.0.1 and on the exact localhost page, and never on nowhere.test.
function writeFavicons() {
  const folder = join(arcDir(), "User Data", "Default");
  mkdirSync(folder, { recursive: true });
  const db = new Database(join(folder, "Favicons"), { create: true });
  db.run("CREATE TABLE icon_mapping(id INTEGER PRIMARY KEY, page_url LONGVARCHAR NOT NULL, icon_id INTEGER, page_url_type INTEGER DEFAULT 0)");
  db.run("CREATE TABLE favicons(id INTEGER PRIMARY KEY, url LONGVARCHAR NOT NULL, icon_type INTEGER DEFAULT 1)");
  db.run("CREATE TABLE favicon_bitmaps(id INTEGER PRIMARY KEY, icon_id INTEGER NOT NULL, last_updated INTEGER DEFAULT 0, image_data BLOB, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, last_requested INTEGER DEFAULT 0)");
  db.run("INSERT INTO favicons VALUES (1, ?, 1), (2, ?, 1)", [fixtures.url("/favicon.ico"), local.replace("/second", "/icon.png")]);
  db.run("INSERT INTO favicon_bitmaps(icon_id, image_data, width, height) VALUES (1, ?, 32, 32), (2, ?, 32, 32)", [red, red]);
  db.run("INSERT INTO icon_mapping(page_url, icon_id) VALUES (?, 1), (?, 2)", [fixtures.url("/elsewhere"), local]);
  db.close();
}

beforeAll(async () => {
  hush = await Hush.launch("arcimport", { args });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) {
    const quit = await hush.quit();
    expectQuit(quit);
  }
  hush?.dropProfile();
});

const bar = (s: any) => s.commandBar;
const tabsFile = () => JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8"));
const urls = (tabs: any[]) => tabs.map(t => t.url);
// Idle times change on every save, so only the tabs and their layout count.
const layout = () => Object.fromEntries(Object.entries(tabsFile().spaces).map(([id, list]: [string, any]) =>
  [id, { pinned: list.pinned, favorites: list.favorites, folders: list.folders }]));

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
}

test("with no Arc sidebar on the Mac, the import says so and changes nothing", async () => {
  await runImport();
  const s = await hush.waitFor("the toast", s => s.toast?.shown && !bar(s).shown);
  expect(s.toast.text).toBe("Arc's sidebar isn't on this Mac");
  expect(s.nativeSheet).toBe(false);
  expect(s.tabs.general.pinned).toEqual([]);
});

test("the ask lists what goes where, and Escape cancels it", async () => {
  writeArc();
  await runImport();
  const s = await hush.waitFor("the ask", s => s.ask?.focused);
  expect(s.nativeSheet).toBe(false);
  expect(s.ask).toMatchObject({
    title: "Import from Arc?",
    message: "Arc's pinned tabs, folders and favorites go after each Space's own, and tabs a Space already pins stay out.\n\n" +
      "General: 9 tabs into General\nReading: 2 tabs into a new Space on General's profile\n\n" +
      "Staying in Arc: 1 note, 1 easel and 1 tab that isn't a web page",
    text: null,
    destructive: false,
  });
  expect(s.ask.buttons.map((b: any) => [b.title, b.keys, b.role])).toEqual([["Import", "↩", "primary"], ["Cancel", "esc", "plain"]]);
  // The dialog grows with the summary, and its buttons stay inside the window.
  expect(s.ask.frame.h).toBeGreaterThan(200);
  expect(s.ask.frame.y + s.ask.frame.h).toBeLessThan(s.window.frame.h);
  await hush.capture("arcimport-ask");
  await hush.key("escape");
  const after = await hush.waitFor("the ask gone", s => !s.ask);
  expect(after.tabs.general.pinned).toEqual([]);
  expect(after.sidebar.spaces.map((space: any) => space.id)).not.toContain("reading");
});

test("Import brings the pinned tabs, folders and favorites, and makes the missing Space", async () => {
  await runImport();
  await hush.waitFor("the ask", s => s.ask?.focused);
  await hush.key("return");
  let s = await hush.waitFor("the import toast", s => !s.ask && s.toast?.shown);
  expect(s.toast.text).toBe("Imported 11 tabs from Arc into 2 Spaces");
  const icons = (s: any) => [...s.tabs.general.pinned, ...s.tabs.general.favorites].map((t: any) => t.icon);
  const arcIcons = [true, true, true, true, true, true, true, false, true];
  s = await hush.waitFor("Arc's icons", s => s.tabs.general.pinned.length === 8 && Bun.deepEquals(icons(s), arcIcons));
  const general = s.tabs.general;
  expect(general.pinned.map((t: any) => [t.url, t.title, t.name])).toEqual([
    [hello, "Hello", null],
    [fixtures.url("/second"), "Second", null],
    [fixtures.url("/third"), "Third", null],
    [fixtures.url("/hello?left"), "", null],
    [fixtures.url("/hello?right"), "", null],
    [fixtures.url("/second?mail"), "Inbox (3)", "Mail"],
    [local, "Local", null],
    [nowhere, "Nowhere", null],
  ]);
  expect(general.pinned.every((t: any) => t.home === t.url && !t.loaded)).toBe(true);
  expect(urls(general.favorites)).toEqual([fixtures.url("/second?fav")]);
  const [work, deep] = general.folders;
  expect(general.folders.map((f: any) => [f.name, f.collapsed, f.parent])).toEqual([["Work", true, null], ["Deep", true, work.id]]);
  expect(work.items).toEqual([general.pinned[1].id, deep.id]);
  expect(deep.items).toEqual([general.pinned[2].id]);
  expect(urls(general.open)).toEqual([hello]);
  expect(s.sidebar.spaces.map((space: any) => space.id)).toContain("reading");
  await hush.capture("arcimport-done");

  await hush.waitFor("tabs.json", () => urls(tabsFile().spaces.reading?.pinned ?? []).length === 2);
  expect(urls(tabsFile().spaces.reading.pinned)).toEqual([fixtures.url("/third?a"), fixtures.url("/third?b")]);
  const saved = JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
  expect(saved.map((space: any) => [space.id, space.name])).toContainEqual(["reading", "Reading"]);
  // Arc's Reading sits on the same Arc profile as General, so it keeps General's sign-ins in Hush too.
  const profile = (id: string) => saved.find((space: any) => space.id === id).profile;
  expect(profile("reading")).toBe(profile("general"));
});

test("a second import adds nothing", async () => {
  const before = layout();
  await runImport();
  const s = await hush.waitFor("the ask", s => s.ask?.focused);
  expect(s.ask.message).toContain("Reading: 2 tabs into Reading");
  await hush.key("return");
  const after = await hush.waitFor("the toast", s => !s.ask && s.toast?.shown && s.toast.text.startsWith("Arc"));
  expect(after.toast.text).toBe("Arc's tabs are already in Hush");
  expect(after.tabs.general.pinned.length).toBe(8);
  await Bun.sleep(300);
  expect(layout()).toEqual(before);
});

test("the new Space opens on its first imported tab", async () => {
  await hush.key("5", "ctrl");
  const s = await hush.waitFor("Reading's first tab", s => s.space === "reading" && s.page?.url === fixtures.url("/third?a") && !s.page.loading && s.tabs.reading.pinned[0].title === "Third");
  expect(s.tabs.reading.pinned.map((t: any) => t.title)).toEqual(["Third", "Reading B"]);
  // The shown tab's own load can redo its icon, so the check reads the tab that stays asleep.
  await hush.waitFor("Reading's icons", s => s.tabs.reading.pinned[1].icon);
});

test("a relaunch keeps the icons in each Space's profile", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("arcimport", { args, dir: hush.dir });
  await hush.waitFor("Reading back", s => s.space === "reading" && s.tabs.reading?.pinned[1]?.icon === true);
  await hush.key("1", "ctrl");
  const s = await hush.waitFor("General's icons", s => s.space === "general" && s.tabs.general?.pinned.length === 8 &&
    s.tabs.general.pinned.filter((t: any) => t.icon).length === 7);
  expect(s.tabs.general.pinned.at(-1).icon).toBe(false);
  await hush.capture("arcimport-icons");
});
