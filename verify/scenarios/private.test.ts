import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center } from "../lib/sidebar";

// S42 private window: Shift+Cmd+N opens a full BrowserWindow on the private profile of each Space, always dark, with the
// sidebar, command bar, pins and folders of a main window, and a quiet Private label at the top of its sidebar. Each Space starts
// empty. Its cookies stay out of the Space and are gone once the last private window closes, its pages leave no history,
// a link it opens in a new tab becomes a tab in the same window, and the page menu opens a link in a private window.
// It has no Ask Claude, no lending and no agent task, and Claude's tabs_list never lists its open tabs. It lists the Space's real
// favorites, pins and folders and loads none until clicked, then at each one's home, signed out. Browsing in it leaves tabs.json
// byte-identical, and only an explicit edit (pin, rename, unpin) changes the shared list in both windows. Its loads, pop-ups,
// dialogs, downloads and self-closes log with "a private page" where a tab's lines name the host and the file.
// Text typed in its command bar goes to no suggest server before Return. An address it opens reaches its site without its known
// tracking codes, and one in a main window arrives whole.
const fixtures = serveFixtures();
const port = new URL(fixtures.url("/")).port;
const host = `127.0.0.1:${port}`;
const itemHtml = readFileSync(join(import.meta.dir, "../lib/store-item.html"), "utf8");
const storeItem = "p".repeat(32);
let downloads = 0;
// A test instance never reaches the Chrome Web Store, so a stand-in serves one item page and counts every download asked of it.
const store = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch(request) {
  const url = new URL(request.url);
  if (url.pathname === "/store/crx") downloads++;
  if (!url.pathname.startsWith("/store/detail/")) return new Response("no such page", { status: 404 });
  const [, , , name, id] = url.pathname.split("/");
  const page = itemHtml.replace("<title>Stand-in store item</title>", `<title>${name} ${id}</title>`).replace("Stand-in Extension", name);
  return new Response(page, { headers: { "content-type": "text/html" } });
} });
const landed: string[] = [];
const trackedLink = (href: string, top: string, more = "") =>
  `<a href="${href}"${more} style="position:fixed;left:0;top:${top};width:100%;height:50%">${href}</a>`;
// A page of two links with a tracking code each, the lower one for a new tab, and the query each page they lead to was asked with.
const tracked = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch(request) {
  const url = new URL(request.url);
  if (url.pathname === "/landed") landed.push(url.search);
  const page = url.pathname === "/landed" ? "<title>Landed</title>"
    : `<title>From</title>${trackedLink("/landed?gclid=quill&amp;keep=1", "0")}${trackedLink("/landed?keep=2&amp;fbclid=quill", "50%", ` target="_blank"`)}`;
  return new Response(`<!doctype html>${page}`, { headers: { "content-type": "text/html" } });
} });
const launchArgs = ["--host-resolver-rules=MAP privmark.test 127.0.0.1,MAP tabmark.test 127.0.0.1,MAP extmark.test 127.0.0.1", "--hush-store", `http://127.0.0.1:${store.port}/store/`,
  `--hush-suggest=${fixtures.url("")}`];
let hush: Hush;
let mcp: Mcp;

beforeAll(async () => {
  hush = await Hush.launch("private", { args: ["--hush-url", fixtures.url("/jar"), ...launchArgs] });
  await hush.waitFor("the jar tab", s => s.page?.title === "Jar empty");
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
});

afterAll(async () => {
  await mcp.close();
  fixtures.stop();
  store.stop(true);
  tracked.stop(true);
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

test("text typed in a private window's command bar goes to no suggest server, while its own history still answers and the main window still asks", async () => {
  const win = lastPrivate(await hush.state()).i;
  const w = hush.window(win);
  const asks = () => fixtures.suggestAsks().map(a => a.query);
  const openBar = async (i: number) => {
    await hush.window(i).key("t", "cmd");
    await hush.waitFor(`the command bar of window ${i}`, s => s.windows[i].commandBar.shown && s.windows[i].commandBar.inField);
  };
  const closeBar = async (i: number) => {
    await hush.window(i).key("escape");
    await hush.waitFor(`the bar of window ${i} gone`, s => !s.windows[i].commandBar.shown);
  };
  // An open page answers as a tab, so the page closes to leave only its history row.
  await load(win, fixtures.url("/second"), "Second");
  await w.key("w", "cmd");
  await hush.waitFor("Second closed in private", s => !s.windows[win].tabs.general.open.some((t: any) => t.title === "Second"));
  fixtures.suggest("second", ["second opinion"]);

  await openBar(win);
  await w.type("second");
  const { rows } = (await hush.waitFor("the private bar's last answer", s => s.windows[win].commandBar.answered === "second")).windows[win].commandBar;
  expect(asks()).toEqual([]);
  expect(rows.filter((r: any) => r.kind === "search").map((r: any) => r.title)).toEqual(["second"]);
  expect(rows.some((r: any) => r.kind === "history" && r.target.url === fixtures.url("/second"))).toBe(true);
  await closeBar(win);

  // The main window's question leaves after any the private bar would have sent, so the list is whole once it is there.
  await openBar(0);
  await hush.type("forecast");
  await hush.waitFor("the main bar's last answer", s => s.commandBar.answered === "forecast");
  await closeBar(0);
  expect(asks()).toEqual(["forecast"]);
});

test("a private window lists the Space's pins, favorites and folders without loading them, and an explicit edit in either window changes the shared list", async () => {
  const row = (s: any, title: string) => s.sidebar.rows.find((r: any) => r.title === title);
  const saved = async (text: string) => {
    for (let i = 0; i < 100 && !savedTabs().toString().includes(text); i++) await new Promise(r => setTimeout(r, 100));
    expect(savedTabs().toString()).toContain(text);
  };
  const quiet = () => new Promise(r => setTimeout(r, 1500));
  let s = await hush.state();
  // The window from the tests above holds a baked jar, and the next window shares its profile until the last one closes.
  await closeWindow(lastPrivate(s).i);
  expect(hush.log()).toContain("private profile dropped for");
  s = await hush.state();
  await hush.menu(...center(row(s, "Jar empty").frame), "Pin Tab");
  s = await hush.waitFor("the jar tab pinned", s => s.tabs.general.pinned.length === 1);
  const jar = s.tabs.general.pinned[0];
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("Second open", s => s.page?.title === "Second" && !s.page.loading);
  await hush.menu(...center(row(s, "Second").frame), "Add to Favorites");
  s = await hush.waitFor("Second a favorite", s => s.sidebar.favorites.length === 1);
  const second = s.sidebar.favorites[0].id;
  await hush.menu(...center(row(s, "Jar empty").frame), "New Folder");
  await hush.waitFor("the folder's name field", s => s.sidebar.folders[0]?.renaming);
  await hush.type("Shelf");
  await hush.key("return");
  s = await hush.waitFor("the folder named", s => s.tabs.general.folders[0]?.name === "Shelf");
  const folder = s.tabs.general.folders[0].id;
  await saved("Shelf");

  const pages = (await hush.state()).counts.pages;
  const win = await newPrivate();
  const w = hush.window(win);
  s = await hush.state();
  const mine = s.windows[win];
  expect(mine.tabs.general.pinned.map((t: any) => t.id)).toEqual([jar.id]);
  expect(mine.tabs.general.favorites.map((t: any) => t.id)).toEqual([second]);
  expect(mine.tabs.general.folders.map((f: any) => f.name)).toEqual(["Shelf"]);
  expect(mine.tabs.general.open).toEqual([]);
  expect(mine.tabs.general.active).toBeNull();
  expect(mine.emptyCard.shown).toBe(true);
  expect(mine.page).toBeNull();
  expect(mine.tabs.general.pinned[0].loaded).toBe(false);
  expect(mine.sidebar.favorites.map((t: any) => t.id)).toEqual([second]);
  expect(s.counts.pages).toBe(pages);
  await w.capture("private-shared-pins");

  // A pin opens at its home on the private profile, so the main window's entry and jar stay as they were.
  const before = savedTabs();
  await quiet();
  await w.click(...center(row(mine, "Jar empty").frame));
  s = await hush.waitFor("the pin's home in private", s => s.windows[win].page?.title === "Jar empty" && !s.windows[win].page.loading);
  expect(s.windows[win].tabs.general.pinned[0].loaded).toBe(true);
  await load(win, fixtures.url("/bake"), "Baked");
  const baked = (await hush.state()).windows[win].tabs.general.open[0];
  await w.click(...center(row((await hush.state()).windows[win], "Jar empty").frame));
  await hush.waitFor("the pin shown again", s => s.windows[win].page?.title === "Jar empty");
  await w.key("r", "cmd");
  await hush.waitFor("the private jar holds its cookie", s => s.windows[win].page?.title === "Jar crumb=1" && !s.windows[win].page.loading);
  await quiet();
  expect(savedTabs().equals(before)).toBe(true);
  s = await hush.state();
  expect(s.tabs.general.pinned[0]).toMatchObject({ id: jar.id, url: jar.url, title: jar.title });
  await hush.click(...center(row(s, "Jar empty").frame));
  await hush.key("r", "cmd");
  await hush.waitFor("the main jar still empty", s => s.page?.title === "Jar empty" && !s.page.loading);

  // Pinning a private open tab is an explicit edit, so the main window and tabs.json get it at the page it is on.
  s = await hush.state();
  await w.menu(...center(row(s.windows[win], "Baked").frame), "Pin Tab");
  s = await hush.waitFor("the pin in the main window", s => s.tabs.general.pinned.some((t: any) => t.id === baked.id));
  expect(s.tabs.general.pinned.find((t: any) => t.id === baked.id)).toMatchObject({ url: fixtures.url("/bake"), home: fixtures.url("/bake") });
  await saved(fixtures.url("/bake"));
  await hush.menu(...center(s.sidebar.folders[0].frame), "Rename Folder");
  await hush.waitFor("the folder's name field", s => s.sidebar.folders[0]?.renaming);
  await hush.type("Renamed");
  await hush.key("return");
  s = await hush.waitFor("the folder renamed in private", s => s.windows[win].tabs.general.folders[0]?.name === "Renamed");
  expect(s.tabs.general.folders[0].name).toBe("Renamed");
  await load(win, fixtures.url("/third"), "Third");

  // Claude's list shows the shared pins and none of the private open tabs.
  const listed = await mcp.tool("tabs_list", {});
  expect(listed.isError).toBe(false);
  expect(listed.text).toContain(fixtures.url("/bake"));
  expect(listed.text).toContain("Renamed");
  for (const leak of [fixtures.url("/third"), "Third"]) expect(listed.text).not.toContain(leak);

  // Unpinning in the main window removes the entry from private and closes its page there.
  s = await hush.state();
  const held = s.counts.pages;
  await hush.menu(...center(row(s, "Jar empty").frame), "Unpin Tab");
  s = await hush.waitFor("the jar entry gone from private", s => !s.windows[win].tabs.general.pinned.some((t: any) => t.id === jar.id));
  expect(s.windows[win].tabs.general.pinned.map((t: any) => t.id)).toEqual([baked.id]);
  expect(s.counts.pages).toBe(held - 1);
  expect(s.tabs.general.open.some((t: any) => t.id === jar.id)).toBe(true);

  // Closing the window writes nothing and leaves the shared entries where they are.
  await quiet();
  const kept = savedTabs();
  await closeWindow(win);
  await quiet();
  expect(savedTabs().equals(kept)).toBe(true);
  expect(hush.log()).toContain("private profile dropped for");
  const again = await newPrivate();
  s = await hush.state();
  expect(s.windows[again].tabs.general.pinned.map((t: any) => t.id)).toEqual([baked.id]);
  expect(s.windows[again].tabs.general.favorites.map((t: any) => t.id)).toEqual([second]);
  expect(s.windows[again].tabs.general.folders.map((f: any) => f.name)).toEqual(["Renamed"]);
  expect(s.windows[again].tabs.general.open).toEqual([]);
  await closeWindow(again);

  // The main window goes back to the one open tab the later tests expect.
  s = await hush.state();
  await hush.menu(...center(s.sidebar.folders[0].frame), "Delete Folder");
  s = await hush.waitFor("the folder deleted", s => s.tabs.general.folders.length === 0);
  await hush.menu(...center(s.sidebar.favorites[0].frame), "Remove from Favorites");
  s = await hush.waitFor("Second pinned", s => s.tabs.general.pinned.some((t: any) => t.id === second));
  await hush.menu(...center(row(s, "Second").frame), "Unpin Tab");
  s = await hush.waitFor("Second open", s => s.tabs.general.open.some((t: any) => t.id === second));
  await hush.menu(...center(row(s, "Second").frame), "Close Tab");
  s = await hush.waitFor("Second closed", s => !s.tabs.general.open.some((t: any) => t.id === second));
  await hush.menu(...center(row(s, "Baked").frame), "Unpin Tab");
  s = await hush.waitFor("Baked open", s => s.tabs.general.open.some((t: any) => t.id === baked.id));
  await hush.menu(...center(row(s, "Baked").frame), "Close Tab");
  s = await hush.waitFor("one open tab", s => open(s).length === 1 && s.tabs.general.pinned.length === 0);
  expect(open(s)[0].id).toBe(jar.id);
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

test("an address opened in a private window, typed or from a link in the same tab or a new one, reaches its site without its tracking code, and a main window sends it whole", async () => {
  const from = `http://127.0.0.1:${tracked.port}/`;
  const win = await newPrivate();
  let s = await load(win, `${from}landed?msclkid=quill&keep=0`, "Landed");
  expect(s.windows[win].page.url).toBe(`${from}landed?keep=0`);
  for (const [part, query] of [[0.75, "?keep=2"], [0.25, "?keep=1"]] as const) {
    const { frame } = (await load(win, from, "From")).windows[win].page;
    await hush.window(win).click(frame.x + frame.w / 2, frame.y + frame.h * part);
    s = await hush.waitFor(`the page the link leads to with ${query}`, s => s.windows[win].page?.title === "Landed" && !s.windows[win].page.loading);
    expect(s.windows[win].page.url).toBe(`${from}landed${query}`);
  }
  expect(landed).toEqual(["?keep=0", "?keep=2", "?keep=1"]);
  await closeWindow(win);

  const tabs = open(await hush.state()).length;
  await hush.newTab(from);
  const { frame } = (await hush.waitFor("the page of links in the main window", s => s.page?.title === "From" && !s.page.loading)).windows[0].page;
  await hush.click(frame.x + frame.w / 2, frame.y + frame.h / 4);
  await hush.waitFor("the page the link leads to in the main window", s => s.page?.title === "Landed" && !s.page.loading);
  expect(landed.at(-1)).toBe("?gclid=quill&keep=1");
  await hush.key("w", "cmd");
  await hush.waitFor("the tab closed", s => open(s).length === tabs);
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
  hush = await Hush.launch("private", { dir, args: launchArgs });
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

test("a pin the main window moves into a Space only a private window has open reaches that window and survives its next edit", async () => {
  const row = (s: any, title: string) => s.sidebar.rows.find((r: any) => r.title === title);
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("Second open", s => s.page?.title === "Second" && !s.page.loading && row(s, "Second") != null);
  await hush.menu(...center(row(s, "Second").frame), "Pin Tab");
  s = await hush.waitFor("Second pinned", s => s.tabs.general.pinned.length === 1);
  const moving = s.tabs.general.pinned[0].id;
  await hush.click(...center(row(s, "Jar empty").frame));
  await hush.waitFor("the jar shown", s => s.page?.title === "Jar empty");

  const win = await newPrivate();
  const w = hush.window(win);
  s = await hush.state();
  const index = s.sidebar.spaces.findIndex((b: any) => s.tabs[b.id] === undefined);
  const { id: target, name } = s.sidebar.spaces[index];
  await w.key(String(index + 1), "ctrl");
  s = await hush.waitFor("the private window on a Space the main window hasn't opened", s => s.windows[win].space === target);
  expect(s.tabs[target]).toBeUndefined();

  await hush.menu(...center(row(s, "Second").frame), `Move to Space > ${name}`);
  s = await hush.waitFor("the pin in the private window's Space", s => s.windows[win].tabs[target]?.pinned.some((t: any) => t.id === moving));
  expect(s.tabs.general.pinned).toEqual([]);

  // The private window's next edit hands its list back, so the moved pin must already be in it.
  s = await hush.state();
  await w.menu(...center(row(s.windows[win], "Second").frame), "Add to Favorites");
  await hush.waitFor("the pin a favorite in private", s => s.windows[win].tabs[target].favorites.some((t: any) => t.id === moving));
  for (let i = 0; i < 40 && !JSON.parse(savedTabs().toString()).spaces[target]?.favorites?.includes(moving); i++) await Bun.sleep(50);
  expect(JSON.parse(savedTabs().toString()).spaces[target].favorites).toContain(moving);
  await closeWindow(win);
});

test("a site's tab icon is asked for with no cookie or cache tag from another visit, so it can't tie a private visit or another Space's to the user", async () => {
  const asks: { cookie: string | null; tag: string | null }[] = [];
  // Its icon marks whoever fetches it first the two ways a site can: a cookie, and a cache tag a kept copy sends back.
  // A connection kept from one visit to the next tells it too, so the server keeps its side open for the whole test.
  const connections: number[] = [];
  const marker = Bun.serve({ port: 0, hostname: "127.0.0.1", idleTimeout: 120, fetch(req, server) {
    if (new URL(req.url).pathname !== "/mark.svg") {
      return new Response(`<!doctype html><title>Marked</title><link rel="icon" href="/mark.svg">`, { headers: { "content-type": "text/html" } });
    }
    asks.push({ cookie: req.headers.get("cookie"), tag: req.headers.get("if-none-match") });
    connections.push(server.requestIP(req)!.port);
    return new Response(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="#ff0000"/></svg>`,
      { headers: { "content-type": "image/svg+xml", "cache-control": "no-cache", etag: `"visitor"`, "set-cookie": "visitor=1; Path=/; Max-Age=3600" } });
  } });
  const url = `http://127.0.0.1:${marker.port}/`;
  const red = (tab: any) => tab?.url === url && tab.iconColor?.[0] > 240 && tab.iconColor[1] < 15 && tab.iconColor[2] < 15;
  const shown = (w: any) => w.tabs[w.space]?.open.some(red);
  const opened = privates(await hush.state()).length;
  try {
    await hush.newTab(url);
    await hush.waitFor("the icon in the main window", s => shown(s.windows[0]));
    // Visits in different profiles never share a session, so only a second one in the same Space shows that the session itself keeps nothing.
    await hush.newTab(url);
    await hush.waitFor("the icon asked for again in the main window", s => asks.length === 2 && s.windows[0].tabs.general.open.filter(red).length === 2);
    const win = await newPrivate();
    await load(win, url, "Marked");
    await hush.waitFor("the icon in the private window", s => shown(s.windows[win]));
    await closeWindow(win);
    await hush.key("2", "ctrl");
    await hush.waitFor("the second Space", s => s.space !== "general" && s.tabs[s.space]);
    await hush.newTab(url);
    await hush.waitFor("the icon in the second Space", s => s.space !== "general" && shown(s.windows[0]));
    await hush.key("w", "cmd");
    await hush.waitFor("its tab closed", s => !shown(s.windows[0]));
  } finally {
    marker.stop(true);
    for (let s = await hush.state(); privates(s).length > opened; s = await hush.state()) await closeWindow(lastPrivate(s).i);
    await hush.key("1", "ctrl");
    await hush.waitFor("the first Space back", s => s.space === "general");
  }
  const marked = (s: any) => s.windows[0].tabs.general.open.filter((t: any) => t.url === url);
  for (let left = marked(await hush.state()).length; left > 0; left--) {
    await hush.click(...center((await hush.state()).sidebar.rows.find((r: any) => r.title === "Marked").frame));
    await hush.waitFor("a marked tab shown", s => s.page?.url === url);
    await hush.key("w", "cmd");
    await hush.waitFor("the marked tab closed", s => marked(s).length === left - 1);
  }
  expect(asks).toEqual(Array(4).fill({ cookie: null, tag: null }));
  // The first Space's two visits may share a connection, so only its second one counts here.
  expect(new Set(connections.slice(1)).size).toBe(3);
});

test("a private window's Extensions page says it can't add an extension, and every verb that adds one is refused", async () => {
  const win = await newPrivate();
  await load(win, "hush://extensions", "Extensions");
  const page = hush.pages().find(p => p.url().includes("://extensions"))!;
  const send = (body: Record<string, unknown>) => page.evaluate(body => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage(body), body);
  for (const verb of ["load", "file", "store", "developer", "reload"]) {
    expect(await send({ verb, id: "a".repeat(32), text: "a".repeat(32), on: true })).toEqual({ ok: false, note: "A private window can't add an extension." });
  }
  expect(await send({ verb: "list" })).toMatchObject({ private: true, rows: [] });
  expect(existsSync(join(hush.dir, "extensions.json"))).toBe(false);
  expect(await page.evaluate(() => [document.querySelector(".empty h2")?.textContent, document.querySelector(".empty p")?.textContent])).toEqual([
    "No extensions in this Space", "A private window can't add an extension. Add one from a main window, and you can then let it run here."]);
  await hush.window(win).capture("private-extensions");
  await closeWindow(win);
});

const probes: { yes: string; no: string } = { yes: "", no: "" };
const privateURL = () => `http://extmark.test:${port}/second?probe=private`;
const openedURL = () => `http://extmark.test:${port}/second?probe=opened`;
const noOpenedURL = () => fixtures.url("/second?probe=noopened");
const noWindowURL = () => fixtures.url("/second?probe=nowindow");
const deniedSite = "https://denyhost.test/*";
const extensionList = async () => ((await hush.call("debug.extensions", { space: "general" })).list as any[]);
const shownIn = (s: any, win: number) => s.windows[win].extensions.actions.filter((a: any) => a.shown).map((a: any) => a.id).sort();

async function managerPage() {
  await hush.newTab("hush://extensions");
  const page = await hush.waitForPage("Hush's extension list", p => p.url().includes("://extensions"), 8000);
  await page.waitForLoadState();
  return page;
}
const post = (page: any, body: Record<string, unknown>) => page.evaluate((body: any) => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage(body), body);

async function openPopup(win: number, id: string) {
  const s = await hush.state();
  await hush.window(win).click(...center(s.windows[win].extensions.actions.find((a: any) => a.id === id).frame));
  return hush.waitFor(`the popup of ${id} in window ${win} ready`, s => s.windows[win].extensions.popup?.id === id && s.windows[win].extensions.popup.title.endsWith(" ready"));
}

test("an extension with private access runs on a main page and a private page at once with their own cookies and storage, its popup opens from the private toolbar and sees the private tab, and one without access has no button there", async () => {
  const make = (name: string, files: Record<string, string>, manifest: Record<string, unknown>) => {
    const dir = join(runDir, name.replace(/\W/g, "-"));
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "manifest.json"), JSON.stringify({ manifest_version: 3, name, version: "1.0", ...manifest }));
    for (const [file, text] of Object.entries(files)) writeFileSync(join(dir, file), text);
    return dir;
  };
  const yes = make("Probe Yes", {
    "cs.js": `document.documentElement.dataset.probeYes = "ran";`,
    "popup.html": `<!doctype html><title>Popup</title><body style="width:240px;height:130px;margin:0;background:#fff;color:#111;font:13px system-ui"><p id="line" style="margin:10px">Looking</p><input id="q" autofocus style="margin:0 10px"><script src="popup.js"></script>`,
    "popup.js": `const q = document.getElementById("q"), line = document.getElementById("line");
let urls = "", said = "";
const show = () => { document.title = "tabs " + urls + (said ? " " + said : "") + (document.activeElement === q ? " ready" : ""); };
chrome.tabs.query({ active: true, currentWindow: true }).then(tabs => { urls = tabs.map(tab => tab.url).join(" "); line.textContent = "Active tab: " + urls; show(); });
q.addEventListener("focus", show);
q.addEventListener("input", () => {
  const key = q.value.slice(-1);
  q.value = "";
  if (key === "p") chrome.permissions.request({ permissions: ["clipboardWrite"] }).then(yes => { said = "asked " + yes; show(); }, error => { said = "error " + error.message; show(); });
  if (key === "o") chrome.runtime.openOptionsPage(() => window.close());
  if (key === "w") chrome.tabs.create({ url: ${JSON.stringify(openedURL())} }, () => window.close());
  if (key === "s") chrome.permissions.request({ origins: [${JSON.stringify(deniedSite)}] }).then(yes => { said = "site " + yes; show(); }, error => { said = "error " + error.message; show(); });
});`,
    "options.html": `<!doctype html><title>Probe Options</title><h1>Probe options</h1>`,
  }, { permissions: ["tabs"], optional_permissions: ["clipboardWrite"], optional_host_permissions: ["https://*/*"], options_page: "options.html", action: { default_popup: "popup.html", default_title: "Probe Yes" },
    content_scripts: [{ matches: ["http://*/*"], js: ["cs.js"], run_at: "document_end" }] });
  const no = make("Probe No", {
    "cs.js": `document.documentElement.dataset.probeNo = "ran";
window.addEventListener("message", event => {
  if (event.data === "probe-no-tab") chrome.runtime.sendMessage({ tab: ${JSON.stringify(noOpenedURL())} });
  if (event.data === "probe-no-window") chrome.runtime.sendMessage({ window: ${JSON.stringify(noWindowURL())} });
});`,
    "bg.js": `chrome.runtime.onMessage.addListener(message => {
  if (message?.tab) chrome.tabs.create({ url: message.tab });
  if (message?.window) chrome.windows.create({ url: message.window });
});`,
    "popup.html": `<!doctype html><title>Popup No</title><body style="width:160px;height:80px">no`,
  }, { action: { default_title: "Probe No", default_popup: "popup.html" }, background: { service_worker: "bg.js" },
    commands: { _execute_action: { suggested_key: { default: "Ctrl+Shift+Y" } } },
    content_scripts: [{ matches: ["http://*/*"], js: ["cs.js"], run_at: "document_end" }] });
  for (const [path, name] of [[yes, "Probe Yes"], [no, "Probe No"]]) {
    await hush.call("debug.extensionAsk", { path, name });
    let ask = await hush.waitFor(`the add ask for ${name}`, s => s.permission?.title === `Add “${name}”?`);
    if (ask.permission.everywhere?.on) {
      await hush.click(...center(ask.permission.everywhere.frame));
      ask = await hush.waitFor("the switch off", s => s.permission?.everywhere?.on === false);
    }
    await hush.click(...center(ask.permission.allow));
    await hush.waitFor(`${name} added`, s => s.permission === null && s.extensions.actions.some((a: any) => a.name === name));
  }
  const held = await extensionList();
  probes.yes = held.find(e => e.name === "Probe Yes").id;
  probes.no = held.find(e => e.name === "Probe No").id;
  const [yesID, noID] = [probes.yes, probes.no];

  const manager = await managerPage();
  expect(await post(manager, { verb: "private", id: yesID, on: true })).toEqual({ ok: true });
  expect((await extensionList()).find((e: any) => e.id === yesID).inPrivate).toBe(true);
  await hush.key("w", "cmd");

  const timed = () => hush.log().split("\n").filter(l => /^\d{4}-\d\d-\d\d \S+ page loaded (?!a private page)/.test(l)).length;
  const marks = (page: any) => page.evaluate(() => ({ yes: document.documentElement.dataset.probeYes ?? null, no: document.documentElement.dataset.probeNo ?? null }));
  await hush.newTab(fixtures.url("/second?probe=main"));
  const mainPage = await hush.waitForPage("the main probe page", p => p.url().includes("probe=main"));
  await mainPage.waitForFunction(() => document.documentElement.dataset.probeYes === "ran" && document.documentElement.dataset.probeNo === "ran", undefined, { timeout: 8000 });
  const before = timed();

  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  const privatePage = hush.pages().find(p => p.url().includes("probe=private"))!;
  await privatePage.waitForFunction(() => document.documentElement.dataset.probeYes === "ran", undefined, { timeout: 8000 });
  expect(await marks(privatePage)).toEqual({ yes: "ran", no: null });
  expect(await marks(mainPage)).toEqual({ yes: "ran", no: "ran" });
  expect(timed()).toBe(before);

  await mainPage.evaluate(() => { document.cookie = "cm=1; path=/"; localStorage.setItem("cm", "1"); });
  await privatePage.evaluate(() => { document.cookie = "cp=1; path=/"; localStorage.setItem("cp", "1"); });
  const jar = (page: any) => page.evaluate(() => ({ cookie: document.cookie, keys: Object.keys(localStorage) }));
  expect(await jar(mainPage)).toEqual({ cookie: "cm=1", keys: ["cm"] });
  expect(await jar(privatePage)).toEqual({ cookie: "cp=1", keys: ["cp"] });

  let s = await hush.state();
  expect(shownIn(s, win)).toEqual([yesID]);
  expect(shownIn(s, 0)).toEqual([yesID, noID].sort());
  expect(s.windows[win].extensions.offHere).toEqual([noID]);
  expect(s.windows[0].extensions.offHere).toEqual([]);
  await hush.window(win).capture("private-extension-button");

  s = await openPopup(win, yesID);
  expect(s.windows[win].extensions.popup.title).toBe(`tabs ${privateURL()} ready`);
  expect(s.windows[0].extensions.popup).toBeNull();
  await hush.window(win).capture("private-extension-popup");
  await hush.window(win).key("escape");
  await hush.waitFor("the popup closed", s => s.windows[win].extensions.popup === null);
  await closeWindow(win);
});

test("an extension's own page opens in the Space's main window and a web page it opens from a private window stays in that private window", async () => {
  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  const mainTabs = (s: any) => open(s).map((t: any) => t.url) as string[];
  const privateTabs = (s: any) => s.windows[win].tabs.general.open.map((t: any) => t.url) as string[];
  const optionsURL = `chrome-extension://${probes.yes}/options.html`;

  await openPopup(win, probes.yes);
  await hush.window(win).type("o");
  let s = await hush.waitFor("the options page in the main window", s => mainTabs(s).some(url => url.startsWith(optionsURL)));
  expect(privateTabs(s).some(url => url.startsWith("chrome-extension://"))).toBe(false);
  expect(s.windows[win].page.url).toBe(privateURL());

  await openPopup(win, probes.yes);
  await hush.window(win).type("w");
  s = await hush.waitFor("the web page in the private window", s => privateTabs(s).includes(openedURL()));
  expect(mainTabs(s)).not.toContain(openedURL());
  await closeWindow(win);
});

const grantsText = () => {
  const profileDir = join(hush.dir, "User Data");
  return readdirSync(profileDir).map(profile => join(profileDir, profile, "web-extension-grants.json"))
    .filter(file => existsSync(file)).map(file => readFileSync(file, "utf8")).join("\n");
};

test("a permission asked on a private tab is held in memory only and goes when the last private window closes, while one asked on a main page is saved", async () => {
  const manager = await managerPage();
  const held = async () => (await post(manager, { verb: "permissions", id: probes.yes })) as string[];
  expect(await held()).not.toContain("clipboardWrite");

  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  await openPopup(win, probes.yes);
  await hush.window(win).type("p");
  const asked = await hush.waitFor("the permission prompt in the private window", s => s.permission !== null);
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  const end = performance.now() + 5000;
  while (!(await held()).includes("clipboardWrite") && performance.now() < end) await Bun.sleep(50);
  expect(await held()).toContain("clipboardWrite");
  await Bun.sleep(300);
  expect(grantsText()).not.toContain("clipboardWrite");
  await hush.window(win).key("escape");
  await closeWindow(win);
  const gone = performance.now() + 5000;
  while ((await held()).includes("clipboardWrite") && performance.now() < gone) await Bun.sleep(50);
  expect(await held()).not.toContain("clipboardWrite");
  expect(grantsText()).not.toContain("clipboardWrite");

  await hush.newTab(fixtures.url("/second?probe=main2"));
  await hush.waitForPage("the second main probe page", p => p.url().includes("probe=main2"));
  await hush.waitFor("the main page", s => s.page?.url?.includes("probe=main2") && !s.page.loading);
  await openPopup(0, probes.yes);
  await hush.window(0).type("p");
  const mainAsk = await hush.waitFor("the permission prompt in the main window", s => s.permission !== null);
  await hush.click(...center(mainAsk.permission.allow));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  const saved = performance.now() + 5000;
  while (!grantsText().includes("clipboardWrite") && performance.now() < saved) await Bun.sleep(50);
  expect(grantsText()).toContain("clipboardWrite");
  await manager.close();
  await hush.key("w", "cmd");
});

test("a site the user refuses on a private tab reaches the grants file neither as granted nor as denied", async () => {
  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  await openPopup(win, probes.yes);
  await hush.window(win).type("s");
  const asked = await hush.waitFor("the site prompt in the private window", s => s.permission !== null);
  await hush.click(...center(asked.permission.deny));
  await hush.waitFor("the popup told it was refused", s => s.windows[win].extensions.popup?.title.includes("site false"));
  await Bun.sleep(500);
  expect(grantsText()).not.toContain("denyhost");
  await hush.window(win).key("escape");
  await closeWindow(win);
  expect(grantsText()).not.toContain("denyhost");
});

test("the options verb on a private window's Extensions page opens the options page in the main window and no tab in the private window", async () => {
  const win = await newPrivate();
  await load(win, "hush://extensions", "Extensions");
  const page = hush.pages().find(p => p.url().includes("://extensions"))!;
  const optionsURL = `chrome-extension://${probes.yes}/options.html`;
  expect(await post(page, { verb: "options", id: probes.yes })).toBe(true);
  const s = await hush.waitFor("the options page in the main window", s => open(s).some(t => t.url.startsWith(optionsURL)));
  expect(s.windows[win].tabs.general.open.map((t: any) => t.url).some((url: string) => url.startsWith("chrome-extension://"))).toBe(false);
  expect(s.windows[win].page.url).toBe("hush://extensions");
  await closeWindow(win);
  await hush.key("w", "cmd");
});

test("an extension without private access opens no popup from its key in a private window, where the same key opens it in the main window", async () => {
  await hush.newTab(fixtures.url("/second?probe=keymain"));
  await hush.waitFor("the main page", s => s.page?.url?.includes("probe=keymain") && !s.page.loading);
  await hush.key("y", "cmd", "shift");
  await hush.waitFor("Probe No's popup in the main window", s => s.windows[0].extensions.popup?.id === probes.no);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.windows[0].extensions.popup === null);
  await hush.key("w", "cmd");

  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  await hush.window(win).key("y", "cmd", "shift");
  await Bun.sleep(1500);
  const s = await hush.state();
  expect([s.windows[win].extensions.popup, s.windows[0].extensions.popup]).toEqual([null, null]);
  await closeWindow(win);
});

test("a tab an extension without private access opens goes to the main window while a private window is in front", async () => {
  await hush.newTab(fixtures.url("/second?probe=nomain"));
  const page = await hush.waitForPage("the main page the extension reads", p => p.url().includes("probe=nomain"));
  await page.waitForFunction(() => document.documentElement.dataset.probeNo === "ran", undefined, { timeout: 8000 });
  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  await page.evaluate(() => window.postMessage("probe-no-tab", "*"));
  await hush.waitFor("the tab in the main window", s => open(s).some(t => t.url === noOpenedURL()));
  await page.evaluate(() => window.postMessage("probe-no-window", "*"));
  const s = await hush.waitFor("the window's page in the main window", s => open(s).some(t => t.url === noWindowURL()));
  const inPrivate = s.windows[win].tabs.general.open.map((t: any) => t.url);
  expect(inPrivate).not.toContain(noOpenedURL());
  expect(inPrivate).not.toContain(noWindowURL());
  await closeWindow(win);
  for (let i = 0; i < 3; i++) await hush.key("w", "cmd");
});

let storeVisit: string[] = [];

test("Add Extension to Hush is dim when a private window is key, and enabled in the main window on a store item page", async () => {
  const before = hush.log().split("\n").length;
  await hush.newTab(`http://127.0.0.1:${store.port}/store/detail/item/${storeItem}`);
  await hush.waitFor("the add offer in the main window", s => s.windows[0].toolbar.store?.shown && s.windows[0].toolbar.store.enabled);
  const win = await newPrivate();
  expect((await hush.mainMenu("Extensions", 0)).dim).not.toContain("Add Extension to Hush");
  expect((await hush.mainMenu("Extensions", win)).dim).toContain("Add Extension to Hush");
  await closeWindow(win);
  await hush.key("w", "cmd");
  storeVisit = hush.log().split("\n").slice(before);
});

test("a private window's Extensions page lists the same rows, says which are off there, leaves out what adds one, and keeps the switch, Run in Private Windows and Remove", async () => {
  const win = await newPrivate();
  await load(win, "hush://extensions", "Extensions");
  const page = hush.pages().find(p => p.url().includes("://extensions"))!;
  await page.waitForFunction((id: string) => Boolean(document.querySelector(`[data-extension="${id}"]`)), probes.no, { timeout: 8000 });
  const rows = await page.evaluate(() => [...document.querySelectorAll("[data-extension]")].map(row => ({
    id: (row as HTMLElement).dataset.extension, where: row.querySelector(".tag.off")?.textContent ?? null, toggle: Boolean(row.querySelector("button[role=switch]")) })));
  expect(rows.map(row => [row.id, row.toggle, row.where === "Off in private windows"]).sort()).toEqual([[probes.yes, true, false], [probes.no, true, true]].sort());
  expect(await page.evaluate(() => ({ find: Boolean(document.querySelector("[data-key=find]")), dev: Boolean(document.querySelector(".dev")),
    sug: Boolean(document.querySelector(".sug")), load: Boolean(document.querySelector("[data-key=load],[data-key=file],[data-key=link]")),
    check: Boolean(document.querySelector("[data-key=check]")) }))).toEqual({ find: false, dev: false, sug: false, load: false, check: true });
  const refused = { ok: false, note: "A private window can't add an extension." };
  for (const verb of ["load", "file", "store", "developer", "reload", "group", "later"]) {
    expect(await post(page, { verb, id: probes.yes, text: probes.yes, space: "general", on: true })).toEqual(refused);
  }
  expect(await post(page, { verb: "update", id: probes.yes })).toEqual({ ok: false, note: "A private window can't update an extension." });
  expect(await post(page, { verb: "check" })).toEqual({ ok: true });
  await hush.window(win).capture("private-extensions-page");

  await page.evaluate((id: string) => (document.querySelector(`[data-key="open:${id}"]`) as HTMLElement).click(), probes.yes);
  await page.waitForFunction(() => Boolean(document.querySelector("[data-key=remove]")), undefined, { timeout: 8000 });
  const detail = await page.evaluate(() => ({
    on: document.querySelector("[data-key=private]")?.getAttribute("aria-checked"), cap: document.querySelector(".cap")?.textContent ?? "",
    remove: Boolean(document.querySelector("[data-key=remove]")), again: /Reload/.test(document.body.innerText),
    spaces: [...document.querySelectorAll("h2")].some(h => h.textContent === "Spaces") }));
  expect(detail).toMatchObject({ on: "true", remove: true, again: false, spaces: false });
  expect(detail.cap).toBe("It can read the pages you open in a private window. What it saves about them stays after the window closes.");
  await page.evaluate(() => document.querySelector("[data-key=private]")!.scrollIntoView({ block: "center" }));
  await hush.window(win).capture("private-detail-on");
  await closeWindow(win);
});

test("a store item page in a private window offers Add From a Main Window and never asks the store for the file", async () => {
  const win = await newPrivate();
  const url = `http://127.0.0.1:${store.port}/store/detail/item/${storeItem}`;
  await load(win, url, `item ${storeItem}`);
  const s = await hush.waitFor("the private store offer", s => s.windows[win].toolbar.store?.shown && s.windows[win].toolbar.store.title === "Add From a Main Window");
  expect(s.windows[win].toolbar.store.enabled).toBe(false);
  const page = hush.pages().find(p => p.url().includes("/store/detail/item/"))!;
  const label = () => page.evaluate(() => ({ text: document.querySelector(".head button span[jsname]")?.textContent ?? null,
    disabled: (document.querySelector(".head button") as HTMLButtonElement | null)?.disabled ?? null }));
  const end = performance.now() + 5000;
  while ((await label()).text !== "Add From a Main Window" && performance.now() < end) await Bun.sleep(50);
  expect(await label()).toEqual({ text: "Add From a Main Window", disabled: true });
  await page.evaluate(() => (document.querySelector(".head button") as HTMLButtonElement).click());
  await Bun.sleep(500);
  expect(downloads).toBe(0);
  expect((await hush.state()).permission).toBeNull();
  await hush.window(win).capture("private-store-page");
  await closeWindow(win);
});

test("Run in Private Windows going off takes the button from an open private window at once and a private page loaded after gets no content script", async () => {
  const win = await newPrivate();
  await load(win, privateURL(), "Second");
  expect(shownIn(await hush.state(), win)).toEqual([probes.yes]);
  const manager = await managerPage();
  expect(await post(manager, { verb: "private", id: probes.yes, on: false })).toEqual({ ok: true });
  const s = await hush.waitFor("the button gone", s => shownIn(s, win).length === 0);
  expect([...s.windows[win].extensions.offHere].sort()).toEqual([probes.yes, probes.no].sort());
  await load(win, `http://extmark.test:${port}/second?probe=after`, "Second");
  const after = hush.pages().find(p => p.url().includes("probe=after"))!;
  await Bun.sleep(1000);
  expect(await after.evaluate(() => document.documentElement.dataset.probeYes ?? null)).toBeNull();
  await manager.close();
  await closeWindow(win);
});

test("a private window's puzzle list has no Find row, lists what is off there under a header, and Turn On shows the button and a reload line without moving a row", async () => {
  const win = await newPrivate();
  const w = hush.window(win);
  await load(win, privateURL(), "Second");
  const list = (s: any) => s.windows[win].extensions.list;
  const opened = async () => {
    await w.click(...center((await hush.state()).windows[win].extensions.more));
    return hush.waitFor("the private window's list", s => list(s));
  };
  let s = await opened();
  expect(s.windows[win].extensions.offHere).toEqual(list(s).off.map((row: any) => row.id));
  expect(list(s).rows).toEqual([]);
  expect(list(s).off.map((row: any) => row.name).sort()).toEqual(["Probe No", "Probe Yes"]);
  expect(list(s).off.every((row: any) => row.turnOn && row.line === "")).toBe(true);
  expect(list(s).header).not.toBeNull();
  expect(list(s).manage).not.toBeNull();
  expect(list(s).store).toBeNull();
  await w.capture("private-puzzle-list");

  const yes = list(s).off.find((row: any) => row.id === probes.yes);
  const frames = list(s).off.map((row: any) => row.frame);
  const whole = list(s).frame;
  await w.click(...center(yes.turnOn));
  s = await hush.waitFor("Probe Yes on in the private toolbar", s => shownIn(s, win).includes(probes.yes) && list(s)?.off.find((row: any) => row.id === probes.yes)?.turnOn === null);
  expect(list(s).off.find((row: any) => row.id === probes.yes).line).toBe("Reload this page to use it here.");
  expect(list(s).off.map((row: any) => row.frame)).toEqual(frames);
  expect(list(s).frame).toEqual(whole);
  expect(list(s).rows).toEqual([]);
  expect((await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === probes.yes).inPrivate).toBe(true);
  const page = hush.pages().filter(p => p.url().includes("probe=private")).at(-1)!;
  await w.capture("private-puzzle-list-turned-on");

  await w.key("escape");
  await hush.waitFor("the list closed", s => list(s) === null);
  s = await opened();
  expect(list(s).rows.map((row: any) => [row.id, row.pinned])).toEqual([[probes.yes, true]]);
  expect(list(s).off.map((row: any) => row.id)).toEqual([probes.no]);
  await w.key("escape");
  await hush.waitFor("the list closed", s => list(s) === null);
  await w.key("r", "cmd");
  const marked = () => page.evaluate(() => document.documentElement.dataset.probeYes ?? null).catch(() => null);
  for (let i = 0; i < 100 && (await marked()) !== "ran"; i++) await Bun.sleep(100);
  expect(await marked()).toBe("ran");
  await closeWindow(win);
  const manager = await managerPage();
  expect(await post(manager, { verb: "private", id: probes.yes, on: false })).toEqual({ ok: true });
  await manager.close();
});

test("Hush writes nothing about a private page: no private host, no query, no store item", async () => {
  const log = hush.log().split("\n").filter(l => !/ hostmap: /.test(l) && !storeVisit.includes(l)).join("\n");
  for (const leak of ["extmark.test", "probe=private", "probe=opened", "probe=after", storeItem, `127.0.0.1:${store.port}`]) {
    expect(log.split("\n").filter(l => l.includes(leak))).toEqual([]);
  }
});
