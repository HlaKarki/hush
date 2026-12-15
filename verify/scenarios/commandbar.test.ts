import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { bundle, Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { ownCopy } from "../lib/linkapp";
import { center, row } from "../lib/sidebar";

// S16 command bar and link routing: Cmd+T opens the bar and closes it keeping the text, its rows come from history, search suggestions and the open tabs,
// with nothing typed it lists the other tabs, most recent first, and the newest closed tabs, which show a globe until a favicon loads.
// A tab or closed tab row shows its site after the title, so rows with the same title tell apart.
// A page listed as an open tab in this Space leaves out its history row. Another Space's tab keeps its history row, opens
// its page here on Return and switches to that Space on Option+Return.
// About Hush on the Hush menu or its row shows the build and the engine in Hush's own dialog with one OK.
// Cmd+K lists the same five actions with their keys for every row, and one the row can't take says why in a toast.
// The toolbar's, the sidebar's and the Ask Claude panel's buttons end their tooltips with the menu's shortcut for the same command.
// Shift+Fn+Delete, Ctrl+X or a row's X on a history or Recently Closed row forgets the page: its history, its closed tabs
// and its other rows, and the next visits land on their own pages.
// History rows rank by where each typed word starts, typed and visit counts and recency. Hush asks the search
// engine's suggest server itself: history answers first and suggestions last, an older text's question is cancelled, a site
// search asks that site's server, and a test instance asks only a server the test named.
// A URL opens in the Space whose sites match it,
// from the bar or from another app. A link from another app that
// no Space claims opens in a Little window, until the user turns that off.
// A menu command, by key or click, and a button's action count toward the day's usage, which usage.json keeps on this Mac.
const fixtures = serveFixtures();
const local = (path: string) => fixtures.url(path).replace("127.0.0.1", "localhost");
const copy = ownCopy(bundle);
let hush: Hush;

beforeAll(async () => {
  const dir = join(runDir, `commandbar-${Math.random().toString(36).slice(2, 6)}`);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "spaces.json"), JSON.stringify({
    version: 1,
    spaces: [{ id: "general", name: "General" }, { id: "campus", name: "Campus", sites: ["localhost"] }],
  }));
  // WebKit asks a search engine for suggestions itself, so its test instance asks this server and never Google.
  const suggest = `--hush-suggest=${fixtures.url("")}`;
  hush = await Hush.launch("commandbar", { dir, bundle: copy.app, args: ["--hush-url", fixtures.url("/hello"), suggest] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
  copy.drop();
});

const bar = (s: any) => s.commandBar;
const tabs = (s: any, space = "general") => s.tabs[space];

async function openBar() {
  await hush.key("t", "cmd");
  return hush.waitFor("the command bar", s => bar(s).shown && bar(s).inField && bar(s).text === "");
}

// Rows can change while the engine answers, so this steps down until the wanted row is the selected one.
async function choose(what: string, wanted: (row: any) => boolean) {
  let s = await hush.waitFor(what, s => bar(s).rows.some(wanted));
  for (let i = 0; i < 8 && !wanted(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(wanted(bar(s).rows[bar(s).selected])).toBe(true);
  await hush.key("return");
}

test("Cmd+T closes the bar and the next Cmd+T brings back the text, while Escape and a click outside drop it and leave the tabs alone", async () => {
  const s = await openBar();
  // The bar centers on the page card and not the window, so its middle is checked against the card's.
  const card = s.sidebar.card;
  expect(Math.abs(bar(s).panel.x + bar(s).panel.w / 2 - (card.x + card.w / 2))).toBeLessThan(1);
  // Only the shown tab is open and none is closed yet, so the empty bar has no row for Cmd+K to act on.
  expect(bar(s).rows).toEqual([]);
  await hush.key("k", "cmd");
  const none = await hush.waitFor("no row to act on", s => s.toast?.shown && s.toast.text === "Type to find a row first");
  expect(bar(none)).toMatchObject({ shown: true, actions: null });
  await hush.type("nowhere");
  const typed = await hush.waitFor("the typed row", s => bar(s).rows[0]?.title === "nowhere");
  expect(bar(typed).rows[0]).toMatchObject({ kind: "search", detail: "Google Search" });
  await hush.capture("command-bar");

  await hush.key("t", "cmd");
  await hush.waitFor("the bar gone", s => !bar(s).shown && s.responder.inPage);
  await hush.key("t", "cmd");
  const back = await hush.waitFor("the text back", s => bar(s).shown && bar(s).inField && bar(s).rows[0]?.title === "nowhere");
  expect(bar(back)).toMatchObject({ text: "nowhere", selection: [7, 0] });
  await hush.type(" else");
  await hush.waitFor("typing goes on", s => bar(s).text === "nowhere else" && bar(s).rows[0]?.title === "nowhere else");
  expect(tabs(back).open).toHaveLength(1);

  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown && s.responder.inPage);

  // A pasted group of links comes one a line, so the bar joins the lines to keep them off the rows.
  await openBar();
  await hush.call("debug.clipboard", { text: "\ntea\nmilk  \r\n\n honey\n" });
  await hush.key("v", "cmd");
  const pasted = await hush.waitFor("the pasted lines as one", s => bar(s).rows[0]?.title === "tea milk honey");
  expect(bar(pasted)).toMatchObject({ text: "tea milk honey", typed: "tea milk honey", selection: [14, 0] });
  await hush.capture("command-bar-pasted-lines");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown && s.responder.inPage);

  await openBar();
  const shown = await hush.state();
  await hush.click(...center(row(shown, tabs(shown).open[0].id).frame));
  const closed = await hush.waitFor("the bar gone", s => !bar(s).shown && s.responder.inPage);
  expect(tabs(closed).open).toHaveLength(1);
});

test("a history row carries its page title, and the arrow keys pick it", async () => {
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second" && tabs(s).open.length === 2);
  await hush.key("w", "cmd");
  await hush.waitFor("Second closed", s => tabs(s).open.length === 1);

  await openBar();
  await hush.type("secon");
  await choose("a history row for Second", r => r.kind === "history" && r.title === "Second");
  const s = await hush.waitFor("Second again", s => s.page?.title === "Second" && tabs(s).open.length === 2);
  expect(tabs(s).open.map((t: any) => t.title)).toEqual(["Hello", "Second"]);
});

test("Switch to Tab shows the open tab instead of opening another, and its history row gives way", async () => {
  await openBar();
  await hush.type("hello");
  const listed = await hush.waitFor("the bar's last answer", s => bar(s).answered === "hello");
  expect(bar(listed).rows.filter((r: any) => r.kind === "tab").map((r: any) => r.title)).toEqual(["Hello"]);
  expect(bar(listed).rows.some((r: any) => r.target.url === fixtures.url("/hello"))).toBe(false);
  await choose("a tab row for Hello", r => r.kind === "tab" && r.title === "Hello");
  const s = await hush.waitFor("Hello shown", s => s.page?.title === "Hello" && !bar(s).shown);
  expect(tabs(s).open).toHaveLength(2);
  expect(tabs(s).active).toBe(tabs(s).open.find((t: any) => t.title === "Hello").id);
});

test("a URL whose host is in a Space's sites opens in that Space", async () => {
  await hush.newTab(local("/hello"));
  const s = await hush.waitFor("the Campus tab", s => s.space === "campus" && tabs(s, "campus")?.open.some((t: any) => t.url === local("/hello")));
  expect(tabs(s).open).toHaveLength(2);
  expect(tabs(s, "campus").open).toHaveLength(1);
  expect(tabs(s, "campus").active).toBe(tabs(s, "campus").open[0].id);
});

test("another Space's tab opens its page here on Return, keeps its history row, and Option+Return switches to that Space", async () => {
  const hello = fixtures.url("/hello");
  const helloRow = (r: any) => r.kind === "tab" && r.target.space === "general" && r.title === "Hello";
  // Each Space keeps its own history, so Campus needs a visit of its own for the history row.
  await hush.call("debug.visit", { space: "campus", url: hello, title: "Hello", ago: 60, typed: 1 });
  await openBar();
  await hush.type("hello");
  let s = await hush.waitFor("the bar's last answer", s => s.space === "campus" && bar(s).answered === "hello");
  expect(bar(s).rows.find(helloRow).detail).toBe("Open here, also in General");
  expect(bar(s).rows.some((r: any) => r.kind === "history" && r.target.url === hello)).toBe(true);
  const campus = tabs(s, "campus").open.length, general = tabs(s).open.length;
  await choose("General's Hello row", helloRow);
  s = await hush.waitFor("Hello opened in Campus", s => !bar(s).shown && s.space === "campus" && tabs(s, "campus").open.length === campus + 1);
  expect(tabs(s, "campus").open.at(-1).url).toBe(hello);
  expect(tabs(s, "campus").active).toBe(tabs(s, "campus").open.at(-1).id);
  expect(tabs(s).open).toHaveLength(general);
  await hush.key("w", "cmd");
  await hush.waitFor("Campus's Hello closed", s => tabs(s, "campus").open.length === campus);

  await openBar();
  await hush.type("hello");
  s = await hush.waitFor("General's Hello row", s => bar(s).answered === "hello" && bar(s).rows.some(helloRow));
  for (let i = 0; i < 8 && !helloRow(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  await hush.key("k", "cmd");
  s = await hush.waitFor("the row's actions", s => bar(s).actions !== null);
  expect(bar(s).actions.rows.slice(0, 2).map((r: any) => [r.title, r.shortcut, r.blocked])).toEqual([
    ["Open Here", "↩", null], ["Switch to Tab in General", "⌥↩", null],
  ]);
  await hush.capture("command-bar-other-space");
  await hush.key("escape");
  await hush.key("return", "opt");
  s = await hush.waitFor("General's Hello shown", s => !bar(s).shown && s.space === "general" && s.page?.title === "Hello");
  expect(tabs(s, "campus").open).toHaveLength(campus);
});

test("a link from another app opens as a tab, or in a Little window with the switch on unless a Space's sites claim it, and never starts a second Hush", async () => {
  await hush.key("1", "ctrl");
  const before = await hush.waitFor("General", s => s.space === "general");
  expect(before.littleLinks).toBe(false);
  const others = () => Bun.spawnSync(["pgrep", "-f", `${copy.app}/Contents/MacOS/Hush`]).stdout.toString()
    .split("\n").filter(pid => pid && Number(pid) !== hush.pid);
  // If open ever starts a second Hush instead, --hush-test keeps that one off the user's real profile.
  const open = (...urls: string[]) => {
    expect(copy.pids()).toEqual([hush.pid]);
    expect(copy.open([...urls, "--args", "--hush-test", join(hush.dir, "stray")])).toBe(0);
  };
  // An open Third would hide Third's history row, which the Cmd+K test needs.
  open(fixtures.url("/find"), local("/second"));
  let s = await hush.waitFor("Find as a General tab and Second as a Campus tab", s =>
    tabs(s, "general").open.at(-1)?.url === fixtures.url("/find") && s.space === "campus" && tabs(s, "campus").open.at(-1)?.url === local("/second"));
  expect(s.little).toHaveLength(0);
  expect(tabs(s).open).toHaveLength(tabs(before).open.length + 1);
  expect(tabs(s, "campus").open).toHaveLength(tabs(before, "campus").open.length + 1);
  expect(s.app.active).toBe(false);

  await openBar();
  await hush.type("links from other apps");
  await choose("the setting's row", r => r.kind === "command" && r.title === "Open Links from Other Apps in Little Windows");
  s = await hush.waitFor("the setting on", s => !bar(s).shown && s.littleLinks === true);
  const campus = tabs(s, "campus").open.length;
  open(fixtures.url("/third"), local("/second"));
  s = await hush.waitFor("Third in a Little window and Second as a Campus tab", s =>
    s.little[0]?.url === fixtures.url("/third") && tabs(s, "campus").open.length === campus + 1);
  expect(s.little).toHaveLength(1);
  expect(s.little[0].space).toBe("campus");
  expect(tabs(s, "campus").open.at(-1).url).toBe(local("/second"));
  await hush.waitFor("the Little setting saved", () => JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8")).littleLinks === true);
  await hush.little().key("w", "cmd");
  await hush.waitFor("the Little window closed", s => s.little.length === 0);
  expect({ others: others(), stray: existsSync(join(hush.dir, "stray")) }).toEqual({ others: [], stray: false });
  await hush.key("1", "ctrl");
  await hush.waitFor("Find shown", s => s.space === "general" && s.page?.title === "Find");
  await hush.key("w", "cmd");
  await hush.waitFor("Find closed", s => tabs(s).open.length === tabs(before).open.length);
});

test("rows show their site's favicon, and the search row keeps its symbol", async () => {
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  await hush.newTab(fixtures.url("/late"));
  const loaded = await hush.waitFor("Late with its favicon", s =>
    tabs(s).open.some((t: any) => t.url === fixtures.url("/late") && t.icon));
  const late = tabs(loaded).open.find((t: any) => t.url === fixtures.url("/late")).id;
  // The tab showing is left out of the rows, so the bar opens from the other Space.
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus");
  await openBar();
  await hush.type("late");
  const s = await hush.waitFor("the Late tab row with its favicon", s =>
    bar(s).rows.some((r: any) => r.target.tab === late && r.icon === "favicon"));
  expect(bar(s).rows[0]).toMatchObject({ kind: "search", icon: "symbol" });
  await hush.capture("command-bar-favicon");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});

test("typing the start of a visited address fills in the rest, and Backspace drops only the fill", async () => {
  // Chromium fills in an address with a path once the user has typed it twice, and the history test opened Second twice.
  const typed = fixtures.url("/sec").replace("http://", "");
  const whole = fixtures.url("/second").replace("http://", "");
  await hush.key("1", "ctrl");
  const open = tabs(await hush.waitFor("General", s => s.space === "general")).open.length;
  await openBar();
  await hush.type(typed);
  let s = await hush.waitFor("the fill", s => bar(s).text === whole && bar(s).fill === "ond");
  expect(bar(s).typed).toBe(typed);
  expect(bar(s).selection).toEqual([typed.length, 3]);
  await hush.capture("command-bar-fill");

  await hush.key("delete");
  // The bar's answer for the text after the delete must not fill in again.
  s = await hush.waitFor("an answer after the delete", s => bar(s).typed === typed && bar(s).answered === typed);
  expect(bar(s)).toMatchObject({ text: typed, fill: "" });

  await hush.type("o");
  s = await hush.waitFor("the fill back", s => bar(s).text === whole && bar(s).fill === "nd");
  expect(bar(s).selection).toEqual([typed.length + 1, 2]);

  // Tab takes the filled-in address as typed text, and with no fill left it steps through the rows.
  const lit = (s: any) => bar(s).rows.findIndex((r: any) => r.fill === "selected");
  await hush.key("tab");
  s = await hush.waitFor("the fill taken", s => bar(s).typed === whole && bar(s).answered === whole);
  expect(bar(s)).toMatchObject({ shown: true, text: whole, fill: "" });
  expect(bar(s).selection).toEqual([whole.length, 0]);
  expect(lit(s)).toBe(0);
  expect(bar(s).rows.length).toBeGreaterThan(1);
  await hush.key("tab");
  s = await hush.waitFor("the second row selected", s => lit(s) === 1);
  expect(bar(s)).toMatchObject({ shown: true, text: whole });
  await hush.key("tab", "shift");
  s = await hush.waitFor("the first row selected again", s => lit(s) === 0);
  await hush.key("return");
  s = await hush.waitFor("Second opened", s => !bar(s).shown && s.page?.url === fixtures.url("/second") && tabs(s).open.length === open + 1);
  expect(s.space).toBe("general");
});

test("menu commands list with their menu and shortcut, Return on one runs it, and the buttons' tooltips show the same shortcuts", async () => {
  const shown = tabs(await hush.state()).active;
  await openBar();
  await hush.type("pin");
  let s = await hush.waitFor("the Pin Tab row", s => bar(s).rows.some((r: any) => r.kind === "command"));
  expect(bar(s).rows[1]).toMatchObject({ kind: "command", title: "Pin Tab", detail: "Tabs, ⇧⌘D", icon: "symbol", symbol: "command" });
  await hush.capture("command-bar-command");
  await hush.key("down");
  await hush.key("return");
  s = await hush.waitFor("the shown tab pinned", s => !bar(s).shown && tabs(s).pinned.some((t: any) => t.id === shown));
  expect(tabs(s).active).toBe(shown);

  await openBar();
  await hush.type("unpin");
  s = await hush.waitFor("the Unpin Tab row", s => bar(s).rows.some((r: any) => r.kind === "command"));
  expect(bar(s).rows[1]).toMatchObject({ kind: "command", title: "Unpin Tab" });
  await hush.key("escape");
  s = await hush.waitFor("the bar gone", s => !bar(s).shown && s.toolbar.reload.label === "Reload ⌘R");
  for (const tip of [["Back", "Back ⌘["], ["Forward", "Forward ⌘]"], ["Ask Claude", "Ask Claude ⌘E"], ["General", "General ⌃1"],
    ["Campus", "Campus ⌃2"], ["New Tab", "New Tab ⌘T"], ["Clear", "Close the open tabs ⇧⌘K"]]) expect(s.tips).toContainEqual(tip);
  expect(s.sidebar.spaces.map((b: any) => [b.name, b.tip])).toEqual([["General", "General ⌃1"], ["Campus", "Campus ⌃2"]]);

  await hush.key("e", "cmd");
  s = await hush.waitFor("the Ask Claude panel", s => s.answerCard.shown);
  expect(s.tips).toContainEqual(["Close", "Close ⌘E"]);
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.shown && !s.tips.some((t: string[]) => t[1] === "Close ⌘E"));
});

test("the bar lists no Settings row and Cmd+, does nothing, since the engine has no settings page", async () => {
  const settings = (r: any) => r.kind === "command" && r.title === "Settings…";
  const before = tabs(await hush.state());
  await openBar();
  await hush.type("settings");
  const s = await hush.waitFor("the bar's answer for the typed text", s => bar(s).text === "settings" && bar(s).answered === "settings");
  expect(bar(s).rows.some(settings)).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
  await hush.key(",", "cmd");
  // A tab from the key would come a turn later, so the bar opens and closes before the second look.
  await openBar();
  await hush.key("escape");
  const after = await hush.waitFor("the bar gone again", s => !bar(s).shown);
  expect(tabs(after).open.map((t: any) => t.id)).toEqual(before.open.map((t: any) => t.id));
  expect(tabs(after).active).toBe(before.active);
});

test("About Hush shows the build and the engine in Hush's dialog with one OK, and Escape, Return, OK or a click outside closes it", async () => {
  const about = async () => {
    await openBar();
    await hush.type("about hush");
    await choose("the About Hush row", r => r.kind === "command" && r.title === "About Hush");
    return hush.waitFor("the About dialog", s => !bar(s).shown && s.ask?.title === "Hush Dev" && s.ask.focused);
  };
  const gone = () => hush.waitFor("the About dialog gone", s => !s.ask);

  const s = await about();
  const engine = s.engine.version.replaceAll(".", "\\.");
  expect(s.ask.message).toMatch(new RegExp(`^Version 0\\.1\\.0 \\([0-9a-f]{7,}(\\+dirty)?\\)\\n${engine}$`));
  expect(s.ask.buttons.map((b: any) => [b.title, b.keys, b.role])).toEqual([["OK", "↩", "primary"]]);
  expect(s.ask).toMatchObject({ icon: true, text: null, destructive: false });
  const { frame, iconFrame } = s.ask;
  expect(iconFrame).toMatchObject({ w: 64, h: 64 });
  expect(iconFrame.x).toBeGreaterThan(frame.x);
  expect(iconFrame.y).toBeGreaterThan(frame.y);
  await hush.capture("about");
  await hush.key("escape");
  await gone();

  await about();
  await hush.key("return");
  await gone();

  const third = await about();
  await hush.click(...center(third.ask.buttons[0].frame));
  await gone();

  const last = await about();
  await hush.click(last.ask.frame.x - 40, last.ask.frame.y + 20);
  await gone();
});

test("Cmd+K lists five actions and runs one while a blocked one says why, Shift+Fn+Delete or Ctrl+X on a history row forgets the page and its closed tab, and Fn+Delete alone keeps the row", async () => {
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  const url = fixtures.url("/third");
  const third = (r: any) => r?.kind === "history" && r.target.url === url;
  const closedThird = (r: any) => r?.kind === "command" && r.title === "Third" && r.detail === "Recently Closed";
  await hush.newTab(url);
  // WebKit reports the address before the commit, and only a commit counts as a visit, so the close waits for the load.
  await hush.waitFor("Third in General", s => s.page?.url === url && s.page.title === "Third" && !s.page.loading);
  await hush.key("w", "cmd");
  await hush.waitFor("Third closed", s => !tabs(s).open.some((t: any) => t.url === url));
  const visited = async () => ((await hush.call("debug.history", { space: "general", search: "third" })) as any).rows
    .some((r: any) => r.url === url);
  expect(await visited()).toBe(true);
  await openBar();
  let s = await hush.waitFor("the recent rows", s => bar(s).rows[0]?.kind === "tab" && bar(s).rows.some(closedThird));
  expect(bar(s).rows.find(closedThird)).toMatchObject({ icon: "symbol", symbol: "globe" });
  const sited = bar(s).rows.filter((r: any) => r.kind === "tab" || r.detail === "Recently Closed");
  expect(sited.length).toBe(bar(s).rows.length);
  for (const r of sited) expect(r).toMatchObject({ host: "127.0.0.1", shown: `${r.title}  127.0.0.1` });
  expect(bar(s).rows.some((r: any) => r.target.tab === tabs(s).active)).toBe(false);
  // The bar lists the other tabs most recent first, so the tab the sidebar lists last comes first.
  expect(tabs(s).open.map((t: any) => t.title)).toEqual(["Hello", "Second", "Late title"]);
  expect(bar(s).rows.filter((r: any) => r.kind === "tab").map((r: any) => r.title)).toEqual(["Late title", "Hello", "Second"]);
  expect(bar(s).selected).toBe(0);
  // A row or footer button under the pointer lights a fill, and the pointer leaves the selection where the keys put it.
  await hush.hover(...center(bar(s).footer.actions));
  expect(bar(await hush.state()).footer.hovered).toEqual(["Actions"]);
  await hush.hover(...center(bar(s).rows[1].frame));
  s = await hush.state();
  expect(bar(s).rows.map((r: any) => r.fill)).toEqual(["selected", "hover", ...bar(s).rows.slice(2).map(() => null)]);
  expect(bar(s).footer.hovered).toEqual([]);
  expect(bar(s).selected).toBe(0);
  await hush.capture("command-bar-hover");
  await hush.hover(...center(bar(s).rows[0].frame));
  expect(bar(await hush.state()).rows.map((r: any) => r.fill)).toEqual(["selected", ...bar(s).rows.slice(1).map(() => null)]);
  await hush.key("x", "ctrl");
  await hush.flags();
  s = await hush.waitFor("the remove refused", s => s.toast?.shown && s.toast.text === "Open tabs leave the list when you close them");
  await hush.key("k", "cmd");
  s = await hush.waitFor("the tab row's actions", s => bar(s).actions !== null);
  expect(bar(s).actions.rows[0].title).toBe("Switch to Tab");
  await hush.hover(...center(bar(s).actions.rows[1].frame));
  expect(bar(await hush.state()).actions.rows.map((r: any) => r.fill)).toEqual(["selected", "hover", null, null, null]);
  await hush.hover(bar(s).panel.x + bar(s).panel.w / 2, bar(s).panel.y + bar(s).panel.h + 120);
  await hush.capture("command-bar-recent");
  await hush.key("escape");
  await hush.waitFor("the panel gone and the bar kept", s => bar(s).shown && bar(s).actions === null);
  await hush.type("thir");
  s = await hush.waitFor("the Third history and Recently Closed rows", s => bar(s).rows.some(third) && bar(s).rows.some(closedThird));
  expect(bar(s).rows.find(third).deletable).toBe(true);
  expect(bar(s).rows.find(closedThird).deletable).toBe(true);
  // A history row already shows its URL in the detail, so only the closed tab row adds its site.
  expect(bar(s).rows.find(third)).toMatchObject({ host: "", shown: bar(s).rows.find(third).title });
  expect(bar(s).rows.find(closedThird).host).toBe("127.0.0.1");
  expect(bar(s).rows[0]).toMatchObject({ kind: "search", deletable: false });

  // A muted Mac shows nothing for a beep, so a Ctrl+X on a row it can't remove says why in a toast.
  expect(bar(s).selected).toBe(0);
  const rowCount = bar(s).rows.length;
  await hush.key("x", "ctrl");
  await hush.flags();
  s = await hush.waitFor("the remove refused", s => s.toast?.shown && s.toast.text === "Only history rows can be removed");
  expect(bar(s).rows).toHaveLength(rowCount);
  await hush.key("k", "cmd");
  s = await hush.waitFor("the search row's actions", s => bar(s).actions !== null);
  expect(bar(s).actions.rows.map((r: any) => [r.title, r.blocked])).toEqual([
    ["Search", null], ["Switch to Tab in Its Space", "Only a tab open in another Space switches there"],
    ["Open in Split View", null], ["Copy Link", "This row has no link to copy"],
    ["Remove from History", "Only history rows can be removed"],
  ]);
  await hush.key("down");
  await hush.key("down");
  await hush.key("down");
  await hush.key("return");
  s = await hush.waitFor("the copy refused", s => s.toast?.shown && s.toast.text === "This row has no link to copy");
  expect(bar(s).actions).toMatchObject({ selected: 3 });
  await hush.capture("command-bar-blocked");
  await hush.key("escape");
  await hush.waitFor("the panel gone and the bar kept", s => bar(s).shown && bar(s).actions === null);
  for (let i = 0; i < 8 && !third(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  const at = bar(s).selected;
  expect(third(bar(s).rows[at])).toBe(true);

  await hush.key("forwarddelete");
  s = await hush.state();
  expect(bar(s).rows.some(third)).toBe(true);
  expect(bar(s).text).toBe("thir");

  expect(bar(s).footer).toMatchObject({ primary: "Open" });
  await hush.key("k", "cmd");
  s = await hush.waitFor("the actions panel", s => bar(s).actions !== null);
  expect(bar(s).actions).toMatchObject({ title: "Third", selected: 0 });
  expect(bar(s).actions.rows.map((r: any) => [r.title, r.shortcut, r.blocked])).toEqual([
    ["Open", "↩", null], ["Switch to Tab in Its Space", "⌥↩", "Only a tab open in another Space switches there"],
    ["Open in Split View", "⌘↩", null], ["Copy Link", "⇧⌘C", null], ["Remove from History", "⌃X", null],
  ]);
  await hush.capture("command-bar-actions");
  await hush.key("escape");
  s = await hush.waitFor("the panel gone and the bar kept", s => bar(s).shown && bar(s).actions === null);
  expect(bar(s)).toMatchObject({ text: "thir", selected: at });

  await hush.key("k", "cmd");
  await hush.waitFor("the actions panel", s => bar(s).actions !== null);
  await hush.key("down");
  await hush.key("down");
  await hush.key("down");
  s = await hush.waitFor("Copy Link picked", s => bar(s).actions?.selected === 3);
  expect(bar(s).selected).toBe(at);
  await hush.key("return");
  s = await hush.waitFor("the link copied", s => !bar(s).shown && s.clipboard === url);
  expect(s.toast).toMatchObject({ shown: true, text: "Copied URL" });
  expect(tabs(s).open.some((t: any) => t.url === url)).toBe(false);

  await openBar();
  await hush.type("thir");
  s = await hush.waitFor("the Third history row", s => bar(s).rows.some(third));
  for (let i = 0; i < 8 && !third(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(third(bar(s).rows[bar(s).selected])).toBe(true);
  await hush.key("forwarddelete", "shift");
  s = await hush.waitFor("both Third rows gone", s => !bar(s).rows.some(third) && !bar(s).rows.some(closedThird));
  expect(bar(s).text).toBe("thir");
  expect(bar(s).selected).toBeLessThan(bar(s).rows.length);
  // History deletes in the background, so it can lag the row.
  let gone = false;
  for (let end = performance.now() + 5000; !gone && performance.now() < end; await Bun.sleep(100)) gone = !(await visited());
  expect(gone).toBe(true);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);

  // The bar lists commands with the typed row, so a fresh bar's first rows show whether Third is still a closed tab.
  await openBar();
  await hush.type("thir");
  s = await hush.waitFor("the typed row", s => bar(s).text === "thir" && bar(s).rows[0]?.title === "thir");
  expect(bar(s).rows.some(closedThird)).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);

  // External keyboards keep Fn to themselves, so Ctrl+X removes a row too.
  const compose = fixtures.url("/compose");
  const composeRow = (r: any) => r?.kind === "history" && r.target.url === compose;
  const closedCompose = (r: any) => r?.kind === "command" && r.title === "Compose" && r.detail === "Recently Closed";
  await hush.newTab(compose);
  await hush.waitFor("Compose in General", s => s.page?.url === compose && s.page.title === "Compose" && !s.page.loading);
  await hush.key("w", "cmd");
  await hush.waitFor("Compose closed", s => !tabs(s).open.some((t: any) => t.url === compose));
  await openBar();
  await hush.waitFor("Compose under Recently Closed", s => bar(s).rows.some(closedCompose));
  await hush.type("comp");
  await hush.waitFor("the typed row", s => bar(s).rows[0]?.title === "comp");
  await hush.key("k", "cmd");
  await hush.waitFor("the actions panel", s => bar(s).actions !== null);
  await hush.type("o");
  s = await hush.waitFor("the panel gone and the key typed", s => bar(s).actions === null && bar(s).typed === "compo");
  expect(bar(s).shown).toBe(true);
  s = await hush.waitFor("the Compose rows", s => bar(s).rows.some(composeRow) && bar(s).rows.some(closedCompose));
  for (let i = 0; i < 8 && !composeRow(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(composeRow(bar(s).rows[bar(s).selected])).toBe(true);
  await hush.key("x", "ctrl");
  await hush.flags();
  s = await hush.waitFor("both Compose rows gone", s => !bar(s).rows.some(composeRow) && !bar(s).rows.some(closedCompose));
  expect(bar(s)).toMatchObject({ shown: true, text: "compo" });
  // The empty bar keeps its own closed tab list, so clearing the text must not bring Compose back.
  for (let i = 0; i < 5; i++) await hush.key("delete");
  s = await hush.waitFor("the recent rows", s => bar(s).text === "" && bar(s).rows[0]?.kind === "tab");
  expect(bar(s).rows.some(closedCompose)).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
  await openBar();
  s = await hush.waitFor("the recent rows", s => bar(s).rows[0]?.kind === "tab");
  expect(bar(s).rows.some(closedCompose)).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);

  // WebKit's pages keep an index by place, so one a removal left behind would send the next visit to another page's row.
  const fresh = fixtures.url("/find?after=remove");
  const pages = async () => ((await hush.call("debug.history", { space: "general", search: "" })) as any).rows
    .filter((r: any) => r.url === fresh || r.url === compose || r.title === "Compose").map((r: any) => [r.url, r.title, r.visits]);
  await hush.newTab(fresh);
  await hush.waitFor("Find in General", s => s.page?.url === fresh && s.page.title === "Find" && !s.page.loading);
  expect(await pages()).toEqual([[fresh, "Find", 1]]);
  await hush.open(compose);
  await hush.waitFor("Compose again", s => s.page?.url === compose && s.page.title === "Compose" && !s.page.loading);
  expect(await pages()).toEqual([[compose, "Compose", 1], [fresh, "Find", 1]]);
  await hush.key("w", "cmd");
  await hush.waitFor("Compose closed", s => !tabs(s).open.some((t: any) => t.url === compose));
});

test("a removable row shows an X while selected, and a click on a Recently Closed row's X forgets the page without opening it", async () => {
  const url = fixtures.url("/second");
  const second = (r: any) => r?.kind === "history" && r.target.url === url;
  // The history test closed Second, so it is a closed tab too.
  const closedSecond = (r: any) => r?.kind === "command" && r.title === "Second" && r.detail === "Recently Closed";
  const visited = async () => ((await hush.call("debug.history", { space: "general", search: "second" })) as any).rows
    .some((r: any) => r.url === url);
  expect(await visited()).toBe(true);
  await openBar();
  await hush.type("secon");
  // Second is open as a tab too, so its history row gives way and the debug history shows the page forgotten.
  let s = await hush.waitFor("the Second Recently Closed row", s => bar(s).answered === "secon" && bar(s).rows.some(closedSecond));
  expect(bar(s).rows.some(second)).toBe(false);
  for (let i = 0; i < 8 && !closedSecond(bar(s).rows[bar(s).selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(closedSecond(bar(s).rows[bar(s).selected])).toBe(true);
  expect(bar(s).rows.flatMap((r: any, i: number) => (r.remove ? [i] : []))).toEqual([bar(s).selected]);
  expect(bar(s).footer.primary).toBe("Reopen Tab");
  expect(bar(s).rows[bar(s).selected].removeTip).toBe("Remove from History ⌃X");
  await hush.capture("command-bar-remove");
  const open = tabs(s).open.length;
  await hush.hover(...center(bar(s).rows[bar(s).selected].remove));
  expect((await hush.state()).lit).toEqual(["Remove from History"]);

  await hush.click(...center(bar(s).rows[bar(s).selected].remove));
  s = await hush.waitFor("the closed Second row gone", s => !bar(s).rows.some(closedSecond));
  expect(bar(s)).toMatchObject({ shown: true, inField: true, text: "secon" });
  expect(tabs(s).open).toHaveLength(open);
  let gone = false;
  for (let end = performance.now() + 5000; !gone && performance.now() < end; await Bun.sleep(100)) gone = !(await visited());
  expect(gone).toBe(true);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});

const day = 86_400;
const visit = (url: string, title: string, ago: number, typed = false) =>
  hush.call("debug.visit", { space: "general", url, title, ago, typed });
const titles = (s: any, kinds = ["search", "history"]) => bar(s).rows.filter((r: any) => kinds.includes(r.kind)).map((r: any) => r.title);

// A failed check still closes the bar, so the next test's Cmd+T opens it rather than closing it.
async function inBar<T>(body: () => Promise<T>) {
  await openBar();
  try {
    return await body();
  } finally {
    if (bar(await hush.state()).shown) await hush.key("escape");
    await hush.waitFor("the bar gone", s => !bar(s).shown);
  }
}

const answer = (text: string) => inBar(async () => {
  await hush.type(text);
  return hush.waitFor(`the last answer for ${text}`, s => bar(s).answered === text);
});

test("history rows rank by where each typed word starts, how often the user typed or visited the page and how lately", async () => {
  // Garden was seen later and Soup has more visits, so only the typed count and recency put Greenhouse and Bread first,
  // while Seeds' third visit outweighs Soup's two typed ones, as in Chromium.
  for (let i = 0; i < 2; i++) await visit("https://garden.test/plans", "Garden plans", 59 * day);
  for (let i = 0; i < 2; i++) await visit("https://greenhouse.test/planner", "Greenhouse planner", 60 * day, true);
  for (let i = 0; i < 3; i++) await visit("https://soup.test/recipes", "Soup recipes", 90 * day);
  for (let i = 0; i < 2; i++) await visit("https://bread.test/recipes", "Bread recipes", 3600);
  for (let i = 0; i < 3; i++) await visit("https://seeds.test/tomato", "Tomato seeds", 30 * day);
  for (let i = 0; i < 2; i++) await visit("https://soups.test/tomato", "Tomato soup", 30 * day, true);
  expect(titles(await answer("plan"), ["history"])).toEqual(["Greenhouse planner", "Garden plans"]);
  expect(titles(await answer("lans"), ["history"])).toEqual([]);
  expect(titles(await answer("gard pla"), ["history"])).toEqual(["Garden plans"]);
  expect(titles(await answer("recipes"), ["history"])).toEqual(["Bread recipes", "Soup recipes"]);
  expect(titles(await answer("tomato"), ["history"])).toEqual(["Tomato seeds", "Tomato soup"]);
});

test("a history row shows its address as Chromium formats it, keeping the scheme or www only when the user typed into them", async () => {
  await visit("https://www.kettle.test/whistle?tone=a%20b", "Kettle whistle", 60);
  await visit("http://teapot.test/", "Teapot home", 60);
  const detail = (s: any, title: string) => bar(s).rows.find((r: any) => r.kind === "history" && r.title === title)?.detail;
  expect(detail(await answer("kettle"), "Kettle whistle")).toBe("kettle.test/whistle?tone=a b");
  expect(detail(await answer("www.kett"), "Kettle whistle")).toBe("www.kettle.test/whistle?tone=a b");
  expect(detail(await answer("https://www.kett"), "Kettle whistle")).toBe("https://www.kettle.test/whistle?tone=a b");
  expect(detail(await answer("teapot"), "Teapot home")).toBe("teapot.test");
});

test("search suggestions come from the engine's answer, search Google like the typed row and sit between strong and weak history", async () => {
  fixtures.suggest("weather", ["weather today", "Weather", "weather radar"]);
  for (let i = 0; i < 3; i++) await visit("https://weather.test/", "Weather here", 60);
  await visit("https://archive.test/weather-1990", "Old weather archive", 90 * day);
  const s = await answer("weather");
  expect(titles(s)).toEqual(["weather", "Weather here", "weather today", "weather radar", "Old weather archive"]);
  const rows = bar(s).rows.filter((r: any) => r.kind === "search");
  expect(rows.map((r: any) => r.detail)).toEqual(["Google Search", "", ""]);
  expect(rows[1].target.url).toBe("https://www.google.com/search?q=weather%20today");
  expect(fixtures.suggestAsks()).toContainEqual({ path: "/complete/search", query: "weather", served: true, aborted: false });
});

test("history answers at once and the suggestions follow as the last step", async () => {
  for (let i = 0; i < 3; i++) await visit("https://forecast.test/", "Forecast", 60);
  fixtures.suggest("forecast", ["forecast tomorrow"], 1500);
  await inBar(async () => {
    await hush.type("forecast");
    const first = await hush.waitFor("the history step", s => bar(s).text === "forecast" && titles(s).includes("Forecast"));
    expect(bar(first).answered).not.toBe("forecast");
    expect(titles(first)).toEqual(["forecast", "Forecast"]);
    const last = await hush.waitFor("the suggestion step", s => bar(s).answered === "forecast");
    expect(titles(last)).toEqual(["forecast", "Forecast", "forecast tomorrow"]);
    expect(fixtures.suggestAsks().find(a => a.query === "forecast")).toMatchObject({ served: true });
  });
});

test("an answer for text the user has since changed, emptied or closed never reaches the bar", async () => {
  fixtures.suggest("storm", ["storm chaser"], 1500);
  fixtures.suggest("storm b", ["storm boots"]);
  await inBar(async () => {
    await hush.type("storm");
    await hush.waitFor("the held question", () => fixtures.suggestAsks().some(a => a.query === "storm"));
    await hush.type(" b");
    const s = await hush.waitFor("the newer answer", s => bar(s).answered === "storm b");
    expect(titles(s)).toEqual(["storm b", "storm boots"]);
    await hush.waitFor("the held question over", () => fixtures.suggestAsks().some(a => a.query === "storm" && (a.served || a.aborted)));
    expect(fixtures.suggestAsks().find(a => a.query === "storm")).toMatchObject({ served: false, aborted: true });
    const after = await hush.state();
    expect(bar(after)).toMatchObject({ text: "storm b", answered: "storm b" });
    expect(titles(after)).toEqual(["storm b", "storm boots"]);
  });

  // Emptying the text or closing the bar asks for nothing new, so the held answer still lands and the bar drops it.
  const drops = () => hush.log().split("\n").filter(l => l.includes("command bar dropped a last answer")).length;
  fixtures.suggest("squall", ["squall line"], 1500);
  await inBar(async () => {
    const before = drops();
    await hush.type("squall");
    await hush.waitFor("the held question", () => fixtures.suggestAsks().some(a => a.query === "squall"));
    // One edit to empty text, since each backspace would ask for shorter text and cancel the held question.
    await hush.key("a", "cmd");
    await hush.key("delete");
    await hush.waitFor("the emptied bar", s => bar(s).text === "");
    const s = await hush.waitFor("the held answer landed", s => drops() > before || bar(s).answered === "squall", 5000);
    expect(bar(s)).toMatchObject({ shown: true, text: "", answered: null });
  });
  fixtures.suggest("gale", ["gale warning"], 1500);
  await openBar();
  const before = drops();
  await hush.type("gale");
  await hush.waitFor("the held question", () => fixtures.suggestAsks().some(a => a.query === "gale"));
  await hush.key("t", "cmd");
  await hush.waitFor("the bar closed with its text kept", s => !bar(s).shown);
  const closed = await hush.waitFor("the held answer landed", s => drops() > before || bar(s).answered === "gale", 5000);
  expect(bar(closed)).toMatchObject({ shown: false, answered: null });
  await hush.key("t", "cmd");
  await hush.waitFor("the kept text back", s => bar(s).shown && bar(s).text === "gale");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});

test("a site search asks that site's own suggest server and its suggestions search the site", async () => {
  fixtures.suggest("cats", ["Cats (musical)", "Cat", "cats"]);
  await inBar(async () => {
    await hush.type("wikipedia");
    await hush.waitFor("the Wikipedia row", s => bar(s).rows[1]?.title === "Search Wikipedia");
    await hush.key("tab");
    await hush.waitFor("the Wikipedia pill", s => bar(s).site?.name === "Wikipedia" && bar(s).text === "");
    await hush.type("cats");
    const s = await hush.waitFor("the site's suggestions", s => bar(s).answered === "cats");
    expect(bar(s).rows.map((r: any) => [r.kind, r.title, r.detail, r.target.url])).toEqual([
      ["search", "cats", "Wikipedia Search", "https://en.wikipedia.org/w/index.php?search=cats"],
      ["search", "Cats (musical)", "", "https://en.wikipedia.org/w/index.php?search=Cats+(musical)"],
      ["search", "Cat", "", "https://en.wikipedia.org/w/index.php?search=Cat"],
    ]);
    expect(fixtures.suggestAsks()).toContainEqual({ path: "/w/api.php", query: "cats", served: true, aborted: false });
  });
});

test("a test instance with no suggest server named sends what the user types to no server at all", async () => {
  const asked = fixtures.suggestAsks().length;
  const quiet = await Hush.launch("cb-quiet", { args: ["--hush-url", fixtures.url("/hello")] });
  try {
    await quiet.waitFor("the start tab", s => s.page?.title === "Hello");
    await quiet.key("t", "cmd");
    await quiet.waitFor("the command bar", s => bar(s).shown && bar(s).inField);
    await quiet.type("weather");
    const s = await quiet.waitFor("the last answer", s => bar(s).answered === "weather");
    expect(bar(s).rows.filter((r: any) => r.kind === "search").map((r: any) => r.title)).toEqual(["weather"]);
    expect(fixtures.suggestAsks()).toHaveLength(asked);
  } finally {
    const quit = await quiet.quit();
    expectQuit(quit);
    quiet.dropProfile();
  }
});

// Handoff gives the Dock's page from the user's iPhone to the default browser, which opens it the way it opens a link from another app.
test("a page handed off from another device opens like a link from another app, and an activity with no web page is turned down", async () => {
  const before = await hush.state();
  const campus = tabs(before, "campus").open.length;
  expect(await hush.call("debug.handoff", { url: local("/second?handoff") })).toEqual({ takes: true, handled: true });
  const s = await hush.waitFor("the handed page as a Campus tab", s => s.space === "campus" && tabs(s, "campus").open.length === campus + 1);
  expect(tabs(s, "campus").open.at(-1).url).toBe(local("/second?handoff"));
  expect(s.app.active).toBe(false);
  expect(hush.log()).toContain("handoff: a page came from another device");
  // Only a web page from a browser on the other device comes, so another app's activity and a browsing one with no page stay away.
  expect(await hush.call("debug.handoff", { type: "com.apple.notes.activity", url: local("/third?handoff") })).toEqual({ takes: false, handled: false });
  expect(await hush.call("debug.handoff", {})).toEqual({ takes: true, handled: false });
  expect(hush.log()).toContain("handoff: turned down an activity with no web page");
  await Bun.sleep(300);
  expect(tabs(await hush.state(), "campus").open.length).toBe(campus + 1);
});

test("a menu command counts toward the day's usage, and usage.json keeps it", async () => {
  const before = (await hush.state()).usage["newTab:"] ?? 0;
  await openBar();
  await hush.key("escape");
  await hush.waitFor("the count", s => s.usage["newTab:"] === before + 1);
  const file = join(hush.dir, "usage.json");
  const counted = (saved: any) => Object.values(saved?.days ?? {}).some((day: any) => day["newTab:"] === before + 1);
  let saved: any;
  // The file goes out 5 s after the first count, so this reads it for up to 10 s.
  for (let i = 0; i < 40 && !counted(saved); i++) {
    await Bun.sleep(250);
    saved = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : undefined;
  }
  expect(counted(saved)).toBe(true);
});

// It visits Campus, whose tab would show in the other tests' rows, so it runs after them.
test("the bar, its actions panel and the answer card are frosted in the Space's color, and the picked row lights in it", async () => {
  const mark = (s: any) => s.sidebar.spaces.find((b: any) => b.id === s.space).mark;
  const picked = (list: any) => list.rows[list.selected];
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  await openBar();
  await hush.type("secon");
  let s = await hush.waitFor("rows for secon", s => bar(s).rows.length > 0);
  const general = s.tint;
  expect(bar(s).frost).toMatchObject({ shown: true, material: "popover", blending: "withinWindow", tint: general });
  expect(bar(s).frost.washAlpha).toBeCloseTo(0.7, 2);
  expect(typeof bar(s).frost.solid).toBe("boolean");
  expect(picked(bar(s)).fillColor).toBe(mark(s));
  await hush.capture("bar-frost");
  const light = bar(s).frost.wash;

  // An appearance flip while the bar shows recolors it with no reopen. The run follows the Mac, so it flips to the other one.
  await hush.call("debug.appearance", { name: s.appearance === "dark" ? "light" : "dark" });
  s = await hush.waitFor("the flipped wash", s => bar(s).frost.wash !== light);
  expect(picked(bar(s)).fillColor).toBe(mark(s));
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  await hush.waitFor("the first wash back", s => bar(s).frost.wash === light);

  // Cmd+K's panel shares the look.
  await hush.key("k", "cmd");
  s = await hush.waitFor("the actions panel", s => bar(s).actions !== null);
  expect(bar(s).actions.frost).toMatchObject({ shown: true, tint: general });
  expect(picked(bar(s).actions).fillColor).toBe(mark(s));
  await hush.key("escape");
  await hush.waitFor("the actions panel gone", s => bar(s).actions === null);

  // A Space switch while the bar shows hands the new tint to every panel, and the wash blends over the window's own blend so the bar never jumps ahead of it.
  await hush.call("debug.motion", { clear: true });
  await hush.key("2", "ctrl");
  s = await hush.waitFor("Campus", s => s.space === "campus" && s.tint !== general);
  expect(bar(s).shown).toBe(true);
  expect(bar(s).frost.tint).toBe(s.tint);
  expect(s.motion.filter((m: any) => m.view.endsWith("Wash")).map((m: any) => [m.view, m.kind, m.duration])).toEqual([["barWash", "recolor", 0.3]]);
  expect(picked(bar(s)).fillColor).toBe(mark(s));

  // The blur lives only while a panel shows.
  await hush.key("escape");
  s = await hush.waitFor("the bar closed", s => !bar(s).shown);
  expect(bar(s).frost.shown).toBe(false);

  // The answer card's fades only draw, so they cross-fade with its wash instead of taking the new color ahead of it.
  await hush.key("e", "cmd");
  await hush.waitFor("the answer card", s => s.answerCard.open);
  await hush.call("debug.motion", { clear: true });
  await hush.key("1", "ctrl");
  s = await hush.waitFor("General", s => s.space === "general");
  expect(s.motion.filter((m: any) => m.view.startsWith("card")).map((m: any) => [m.view, m.kind, m.duration, m.count ?? null]))
    .toEqual([["cardWash", "recolor", 0.3, null], ["cardFades", "blend", 0.3, 0]]);
});

test("a new tab from the bar drops into the list the way a background link's row does, while its page shows at once", async () => {
  await hush.call("debug.motion", { clear: true });
  await hush.newTab(fixtures.url("/second"));
  const s = await hush.waitFor("the new tab", s => s.space === "general" && s.page?.url === fixtures.url("/second") && !bar(s).shown);
  expect(s.motion.filter((m: any) => m.view === "openItem")).toEqual([{ view: "openItem", kind: "enter", duration: 0.15, scale: null, reduced: false }]);
});

test("favorites show as a row of tiles above the rows while the field is empty, the arrows reach them, and a tile opens its favorite like a click on it", async () => {
  await hush.key("escape");
  await hush.waitFor("the answer card closed", s => !s.answerCard.open);
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  const none = await openBar();
  expect(bar(none).tiles).toEqual([]);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);

  for (let n = 0; n < 10; n++) {
    await hush.call("sidebar.add", { space: "general", url: fixtures.url(`/second?tile${n}`), title: `Tile ${n}`, where: "favorites" });
  }
  let s = await openBar();
  // A tile is 76 pt wide with 12 pt gaps inside the rows' 12 pt inset, so only as many as fit the panel show.
  const fit = Math.floor((bar(s).panel.w - 24 + 12) / 88);
  expect(fit).toBeLessThan(10);
  const tiles = (s: any) => bar(s).tiles;
  const picked = (s: any) => tiles(s).findIndex((t: any) => t.selected);
  expect(tiles(s)).toHaveLength(fit);
  expect(tiles(s)[0]).toMatchObject({ title: "Tile 0" });
  expect(tiles(s)[0].frame.w).toBe(76);
  expect(tiles(s)[1].frame.x - tiles(s)[0].frame.x).toBe(88);
  expect(tiles(s)[0].frame.x - bar(s).panel.x).toBe(12);
  expect(tiles(s)[0].frame.y).toBeGreaterThanOrEqual(bar(s).field.y + bar(s).field.h);
  expect(picked(s)).toBe(-1);
  await hush.capture("bar-tiles");
  const withTiles = bar(s).panel.h;

  await hush.key("up");
  s = await hush.waitFor("the first tile picked", s => picked(s) === 0);
  await hush.capture("bar-tile-selected");
  await hush.key("left");
  expect(picked(await hush.state())).toBe(0);
  await hush.key("right");
  await hush.key("right");
  s = await hush.waitFor("the third tile picked", s => picked(s) === 2);
  for (let i = 0; i < fit + 2; i++) await hush.key("right");
  s = await hush.waitFor("the last tile picked", s => picked(s) === fit - 1);
  await hush.key("down");
  s = await hush.waitFor("no tile picked", s => picked(s) === -1);
  expect(bar(s).selected).toBe(0);

  // Whitespace keeps the tiles, so a space gives Left a caret to move while a row is selected.
  await hush.type(" ");
  s = await hush.waitFor("the space typed", s => bar(s).text === " " && tiles(s).length === fit);
  expect(bar(s).selection).toEqual([1, 0]);
  await hush.key("left");
  s = await hush.state();
  expect(bar(s).selection).toEqual([0, 0]);
  expect(picked(s)).toBe(-1);
  await hush.key("right");

  // Row actions refuse while a tile is picked, so Cmd+K and Shift+Fn+Delete show the toast and change nothing.
  const shape = (r: any[]) => r.map(x => [x.kind, x.title, x.detail]);
  const rowsBefore = shape(bar(s).rows);
  await hush.key("up");
  s = await hush.waitFor("a tile picked on a space", s => picked(s) === 0);
  await hush.key("k", "cmd");
  s = await hush.waitFor("Cmd+K blocked", s => s.toast?.shown && s.toast.text === "Type to find a row first");
  expect(bar(s)).toMatchObject({ actions: null });
  expect(picked(s)).toBe(0);
  await hush.key("forwarddelete", "shift");
  await hush.flags();
  s = await hush.state();
  expect(shape(bar(s).rows)).toEqual(rowsBefore);
  expect(picked(s)).toBe(0);
  expect(s.toast.text).toBe("Type to find a row first");
  await hush.key("down");
  await hush.waitFor("no tile picked", s => picked(s) === -1);
  await hush.key("delete");
  await hush.waitFor("the field empty", s => bar(s).text === "");

  // The first typed key hides the tiles and the rows search again, and clearing the field brings them back.
  await hush.key("up");
  await hush.waitFor("a tile picked", s => picked(s) === 0);
  await hush.type("n");
  s = await hush.waitFor("the tiles gone", s => bar(s).text === "n" && tiles(s).length === 0);
  expect(bar(s).panel.h).toBeLessThan(withTiles + 1);
  expect(bar(s).rows[0]).toMatchObject({ title: "n" });
  await hush.key("delete");
  s = await hush.waitFor("the tiles back", s => bar(s).text === "" && tiles(s).length === fit);
  expect(picked(s)).toBe(-1);

  await hush.key("up");
  await hush.key("right");
  await hush.waitFor("the second tile picked", s => picked(s) === 1);
  await hush.key("return");
  s = await hush.waitFor("the second favorite shown", s => !bar(s).shown && s.page?.url === fixtures.url("/second?tile1"));
  expect(tiles(s)).toEqual([]);

  await hush.key("t", "cmd");
  s = await hush.waitFor("the tiles", s => bar(s).shown && tiles(s).length === fit);
  await hush.click(...center(tiles(s)[2].frame));
  s = await hush.waitFor("the third favorite shown", s => !bar(s).shown && s.page?.url === fixtures.url("/second?tile2"));

  // The Add Split View bar picks a tab, so it has no tiles. A favorite stays out of Split View, so it opens from an open tab.
  await hush.key("=", "ctrl", "shift");
  s = await hush.waitFor("the favorite refused", s => s.toast.shown && s.toast.text === "Favorites stay out of Split View");
  expect(bar(s).shown).toBe(false);
  const open = s.tabs.general.open[0].id;
  await hush.click(...center(s.sidebar.rows.find((r: any) => r.id === open).frame));
  await hush.waitFor("the open tab shown", s => s.tabs.general.active === open);
  await hush.key("=", "ctrl", "shift");
  await hush.flags();
  s = await hush.waitFor("the split bar", s => bar(s).shown && bar(s).inField && bar(s).placeholder === "Add to Split View");
  expect(tiles(s)).toEqual([]);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);

  await hush.key("t", "cmd");
  await hush.waitFor("the tiles", s => bar(s).shown && tiles(s).length === fit);
  await hush.type("wikipedia");
  await hush.waitFor("the Wikipedia row", s => bar(s).rows[1]?.title === "Search Wikipedia");
  await hush.key("tab");
  s = await hush.waitFor("the Wikipedia pill", s => bar(s).site?.name === "Wikipedia" && bar(s).text === "");
  expect(tiles(s)).toEqual([]);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});
