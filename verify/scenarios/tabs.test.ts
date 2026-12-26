import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, ids, row } from "../lib/sidebar";

// S14 tabs: the sidebar lists the Space's pinned and open tabs beside the page card. Tabs open, show, close, come
// back (Cmd+Shift+T, or Cmd+Z while no text has focus, as after a click on bare sidebar, where a double-click opens a new tab), pin, move by drag, step by keyboard in sidebar or recent order, copy, duplicate, rename, move to another
// Space from the menu or by a drag onto its button, and clear. Cmd+click and Shift+click pick rows that Cmd+W, Cmd+Shift+C and a
// picked row's menu then close, copy, split or move together. A pinned tab keeps its pinned URL, and closing it drops its page and sends it back there. Its row's button is a minus while it has a page and an x once it has none, and the x removes it with a toast whose Undo puts it back. Pinned
// tabs go into folders by drag or menu, and a closed folder hides all but the shown tab. A pin, folder or favorite move from the menu
// glides the rows, while Cmd+Shift+D pins at once. A hidden sidebar comes out over the page at the window's left edge.
// A toolbar over the card holds the sidebar button, the page's buttons, the address and Ask Claude, and it stays when the sidebar hides. A double-click on its row's bare space does what System Settings says a title bar's does.
// A row leaves the site's own name out of its page's title, and a row whose title fades shows the whole title as its tooltip. A Ctrl+Tab row shows its tab's site after the title. A middle-click on a row closes its tab. Only the row or tile under the
// pointer shows the hover tint, and a scroll under a still pointer moves it to the row now there. Showing a tab scrolls the
// list just far enough to show its row clear of the fade the list shows at an edge with rows past it.
// The favorites stay at the list's top while the rows scroll under them, and a Space switch slides the list and leaves them still.
// A row never shows another site's icon, and shows the one Chromium would pick from the page's links as they are now.
const fixtures = serveFixtures();
let hush: Hush;
let hello: string;
let second: string;
let third: string;
// The icon test loads two sites, so every launch maps their names to the fixture server.
const launchArgs = () => ["--hush-url", fixtures.url("/hello"), "--host-resolver-rules=MAP icona.test 127.0.0.1, MAP iconb.test 127.0.0.1, MAP www.example.org 127.0.0.1"];
const on = (host: string, path: string) => fixtures.url(path).replace("127.0.0.1", host);

beforeAll(async () => {
  hush = await Hush.launch("tabs", { args: launchArgs() });
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const general = (s: any) => s.tabs.general;
// AppKit moves the zoom light back with every titlebar layout and Hush puts it on the row a turn later, so a check of the lights waits.
const lit = (s: any) => s.window.lightsMid.every((y: number) => y === 23);
const near = (color: number[] | null | undefined, want: number[]) => !!color && color.every((c, i) => Math.abs(c - want[i]) <= 12);
const settles = async (read: () => Promise<unknown>, want: unknown) => {
  for (let i = 0; i < 100 && !Bun.deepEquals(await read(), want); i++) await Bun.sleep(50);
  expect(await read()).toEqual(want);
};

test("boot shows one tab in the sidebar with the page as a card beside it, under a toolbar", async () => {
  // The tab list takes the title a moment after the page has it, so the wait covers both.
  const s = await hush.waitFor("the start tab", s =>
    s.page?.title === "Hello" && s.sidebar?.rows.length === 1 && general(s).open[0]?.title === "Hello");
  expect(s.sidebar.visible).toBe(true);
  expect(s.sidebar.card.x).toBeGreaterThanOrEqual(s.sidebar.frame.x + s.sidebar.frame.w);
  expect(general(s).open[0]).toMatchObject({ title: "Hello", loaded: true });
  hello = general(s).open[0].id;
  expect(general(s).active).toBe(hello);

  // The toolbar runs over the card from the sidebar's edge, and the sidebar keeps one row for the traffic lights.
  const bar = s.toolbar;
  expect(bar).toMatchObject({ shown: true, frame: { x: 240, y: 0, w: s.window.frame.w - 248, h: 46 }, pillShown: false });
  // The fixture is a local page, so the dev bar sits between the toolbar and the card.
  expect(s.devBar).toMatchObject({ shown: true, frame: { x: 240, y: 46, h: 28 } });
  expect(s.sidebar.card).toMatchObject({ x: 240, y: 80, h: s.window.frame.h - 88 });
  expect(s.sidebar.viewport.y).toBe(42);
  expect(s.window.lights).toBe(true);
  // The traffic lights sit on the buttons' row.
  await hush.waitFor("the lights on the row", lit);
  expect(bar.toggle.frame.y + bar.toggle.frame.h / 2).toBe(23);
  const parts = [bar.toggle.frame, bar.back.frame, bar.forward.frame, bar.reload.frame, bar.pill, bar.ask.frame];
  for (const [i, part] of parts.entries()) {
    expect(part.x).toBeGreaterThanOrEqual(i ? parts[i - 1].x + parts[i - 1].w : bar.frame.x);
    expect(part.y).toBeGreaterThanOrEqual(0);
    expect(part.y + part.h).toBeLessThanOrEqual(46);
  }
  // The buttons, the address and Ask Claude share one 30 pt row, and Ask Claude is an icon the size of Reload.
  for (const part of parts) expect(part).toMatchObject({ y: 8, h: 30 });
  expect(bar.back.frame.x - bar.toggle.frame.x).toBe(34);
  expect(bar.ask).toMatchObject({ frame: { x: s.window.frame.w - 12 - 30, w: 30, h: 30 } });
  // The page's title follows the site in gray and runs to the field's end.
  expect(bar.title.text).toBe("Hello");
  expect(bar.title.frame.x).toBeGreaterThan(bar.field.x + 60);
  expect(bar.title.frame.x + bar.title.frame.w).toBe(bar.field.x + bar.field.w);
  expect(bar.pill.w).toBeGreaterThan(600);
  expect(bar.field.x).toBe(bar.pill.x + 8);
  expect(bar.toggle.label).toBe("Hide Sidebar ⌘S");

  // The address reads as plain text until the pointer is over it.
  await hush.hover(...center(bar.pill));
  await hush.waitFor("the pill filled under the pointer", s => s.toolbar.pillShown);
  await hush.capture("toolbar");
  await hush.hover(...center(s.sidebar.card));
  await hush.waitFor("the pill plain again", s => !s.toolbar.pillShown);

  // The address is in the window's titlebar zone, and a click on it still edits it. The click lands on the title, which
  // gives way to the whole address, all of it selected once the button comes up, and comes back after. Each click holds
  // the button as long as the user's does, and a second click puts the caret, as in Chrome.
  const whole = (s: any) => s.responder.inAddress && s.addressSelection?.[0] === 0 && s.addressSelection?.[1] === s.address.length;
  await hush.click(...center(bar.title.frame), "left", 1, [], 120);
  const editing = await hush.waitFor("the whole address selected after a click", s => whole(s) && s.toolbar.pillShown);
  expect(editing.toolbar.title).toEqual({ text: null, frame: null });
  await hush.click(bar.field.x + 40, bar.field.y + bar.field.h / 2, "left", 1, [], 120);
  await hush.waitFor("the caret after a second click", s => s.responder.inAddress && s.addressSelection?.[0] > 0 && s.addressSelection?.[1] === 0);
  await hush.key("escape");
  await hush.waitFor("the page in focus again", s => s.responder.inPage && !s.toolbar.pillShown && s.toolbar.title.text === "Hello");
  // The text is shorter than the pill, so a click on the pill's bare fill above the text or at its end takes the address too.
  for (const [x, y] of [[bar.field.x + 10, bar.pill.y + 3], [bar.pill.x + bar.pill.w - 8, bar.pill.y + bar.pill.h - 3]]) {
    await hush.click(x, y, "left", 1, [], 120);
    await hush.waitFor(`the whole address selected after a click on the pill at ${x},${y}`, whole);
    await hush.key("escape");
    await hush.waitFor("the page in focus again", s => s.responder.inPage && !s.toolbar.pillShown);
  }

  // A double-click on the toolbar row's bare space acts as the title bar's would, by System Settings' choice, and one on a
  // button, the address or the page leaves the window alone. A test window takes no zoom, so the state says what it would do.
  const read = (key: string) => Bun.spawnSync(["defaults", "read", "-g", key]).stdout.toString().trim();
  const choice = read("AppleActionOnDoubleClick");
  const want = choice === "Minimize" ? "minimize" : choice === "None" ? "none" : choice === "" && read("AppleMiniaturizeOnDoubleClick") === "1" ? "minimize" : "zoom";
  const taken = async () => (await hush.state()).window.titleActions.count;
  const bare = [[bar.reload.frame.x + bar.reload.frame.w + 2, 23], [s.sidebar.frame.x + 150, 20], [bar.pill.x + bar.pill.w + 2, 4]];
  for (const [i, [x, y]] of bare.entries()) {
    await hush.click(x, y, "left", 2);
    expect((await hush.state()).window.titleActions).toEqual({ count: i + 1, last: want });
  }
  await hush.click(...center(bar.reload.frame), "left", 2);
  await hush.click(...center(s.sidebar.card), "left", 2);
  expect(await taken()).toBe(bare.length);
  await hush.click(bar.field.x + 10, bar.pill.y + 3, "left", 2);
  expect(await taken()).toBe(bare.length);
  await hush.key("escape");
  await hush.waitFor("the page in focus again", s => s.responder.inPage && !s.toolbar.pillShown);

  // AppKit sizes the titlebar again when the window's size changes, and the lights stay on the row.
  const size = s.window.frame;
  await hush.call("debug.windowSize", { width: size.w - 160, height: size.h - 80 });
  const smaller = await hush.waitFor("a smaller window", s => s.window.frame.w === size.w - 160);
  await hush.waitFor("the lights on the row of a smaller window", lit);
  expect(smaller.toolbar.ask.frame.x + smaller.toolbar.ask.frame.w).toBe(size.w - 160 - 12);
  // At the window's narrowest the address keeps its floor, and Ask Claude stays an icon at the row's end.
  await hush.call("debug.windowSize", { width: 640, height: size.h });
  const narrow = await hush.waitFor("the narrowest window", s => s.window.frame.w === 640 && s.toolbar.frame.w === 392);
  expect(narrow.toolbar.ask).toMatchObject({ frame: { x: 640 - 12 - 30, y: 8, w: 30, h: 30 } });
  expect(narrow.toolbar.pill.w).toBeGreaterThanOrEqual(160);
  await hush.waitFor("the lights on the row of the narrowest window", lit);
  await hush.call("debug.windowSize", { width: size.w, height: size.h });
  await hush.waitFor("the window's first size", s => s.window.frame.w === size.w && s.toolbar.frame.w === bar.frame.w && lit(s));
});

test("an address after Cmd+T opens a tab after the open tabs with the New Tab row under it, and a double-click on bare sidebar opens the command bar too", async () => {
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("a second tab", s =>
    s.page?.title === "Second" && general(s).open.length === 2 && general(s).open[1].title === "Second");
  expect(general(s).open.map((t: any) => t.title)).toEqual(["Hello", "Second"]);
  second = general(s).open[1].id;
  expect(general(s).active).toBe(second);
  expect(s.responder.inPage).toBe(true);

  // The New Tab row sits one row under the newest tab, which is the last open row.
  expect(row(s, second).frame.y).toBeGreaterThan(row(s, hello).frame.y);
  expect(s.sidebar.newTab).toMatchObject({ y: row(s, second).frame.y + 40, h: row(s, second).frame.h });
  const bottom = Math.max(...s.sidebar.rows.map((r: any) => r.frame.y + r.frame.h));
  await hush.click(s.sidebar.frame.x + s.sidebar.frame.w / 2, bottom + 80, "left", 2);
  s = await hush.waitFor("the command bar for a new tab", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.key("escape");
  s = await hush.waitFor("the command bar closed", s => !s.commandBar.shown);
  expect(general(s).open.map((t: any) => t.id)).toEqual([hello, second]);
  expect(general(s).active).toBe(second);
});

test("clicking a row shows that tab", async () => {
  await hush.click(...center(row(await hush.state(), hello).frame));
  const s = await hush.waitFor("Hello shown", s => s.page?.title === "Hello" && general(s).active === hello);
  expect(s.address).toBe(new URL(fixtures.url("/hello")).host);
  expect(s.responder.inPage).toBe(true);
});

test("a target=_blank link adds a tab after the open tabs and shows it", async () => {
  await hush.open(fixtures.url("/popup"));
  await hush.waitFor("Popup", s => s.page?.title === "Popup");
  const opener = await hush.waitForPage("the popup", p => p.url() === fixtures.url("/popup"));
  await opener.click("#third");
  const s = await hush.waitFor("the link's tab", s => s.page?.title === "Third" && general(s).open.length === 3);
  third = general(s).open[2].id;
  expect(general(s).open[2]).toMatchObject({ url: fixtures.url("/third"), loaded: true });
  expect(general(s).active).toBe(third);
});

test("a title and icon that land after the load reach the sidebar, and the back button works", async () => {
  await hush.open(fixtures.url("/late"));
  const s = await hush.waitFor("the late title", s => general(s).open[2].title === "Late title");
  expect(s.window.title).toBe("Late title");
  await hush.waitFor("the tab's icon", s => general(s).open[2].icon === true);
  expect(s.toolbar.back.enabled).toBe(true);
  await hush.click(...center(s.toolbar.back.frame));
  await hush.waitFor("back on Third", s => s.page?.title === "Third");
});

test("Cmd+W shows the tab used last whatever sits beside it, Cmd+Shift+T brings the closed one back with its history, and a close from Cmd+W or the row's X folds the row away while the rows under it glide up", async () => {
  const shifts = (s: any) => s.motion.filter((m: any) => m.kind === "glide");
  const closes = (s: any) => s.motion.filter((m: any) => m.view === "closeShift" || m.view === "closeRow")
    .map((m: any) => [m.view, m.kind, m.duration, m.reduced, m.count ?? null]);
  const folded = [["closeShift", "glide", 0.15, false, null], ["closeRow", "collapse", 0.15, false, 1]];
  let s = await hush.state();
  expect(ids(general(s).open)).toEqual([hello, second, third]);
  // Hello sits two rows above Third and was shown just before it, so the close goes there, past Second.
  await hush.click(...center(row(s, hello).frame));
  const bottom = (await hush.waitFor("the far tab shown", s => general(s).active === hello && !s.page?.loading)).page.title;
  await hush.click(...center(row(s, third).frame));
  await hush.waitFor("Third shown", s => general(s).active === third && s.page?.title === "Third");
  await hush.call("debug.motion", { clear: true });
  await hush.key("w", "cmd");
  s = await hush.waitFor("the tab used last", s => general(s).open.length === 2 && s.page?.title === bottom);
  expect(general(s).active).toBe(hello);
  expect(s.commandBar.shown).toBe(false);
  expect(s.counts.pages).toBe(2);
  expect(closes(s)).toEqual(folded);
  await hush.waitFor("the folded row gone", s => s.sidebar.leaving === 0);
  await hush.call("debug.motion", { clear: true });
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the tab back", s => general(s).open.length === 3 && s.page?.title === "Third");
  expect(ids(general(s).open)).toEqual([hello, second, third]);
  expect(general(s).active).toBe(third);
  expect(s.toolbar.forward.enabled).toBe(true);
  expect(s.counts.pages).toBe(3);
  expect(shifts(s)).toEqual([]);

  const place = row(s, third).frame;
  expect(row(s, third)).toMatchObject({ closeSymbol: "xmark", closeTip: null });
  await hush.call("debug.motion", { clear: true, reduced: true });
  await hush.click(...center(row(s, third).close));
  s = await hush.waitFor("third closed by its X", s => !ids(general(s).open).includes(third));
  // The frames land at once and only the layers move, so the New Tab row under Third already holds its place.
  expect(s.sidebar.newTab.y).toBe(place.y);
  // Reduce Motion keeps only a short fade of the closed row.
  expect(closes(s)).toEqual([["closeShift", "glide", null, true, null], ["closeRow", "collapse", 0.1, true, 1]]);
  await hush.waitFor("the faded row gone", s => s.sidebar.leaving === 0);
  await hush.call("debug.motion", { reduced: false });
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the tab back again", s => general(s).open.length === 3 && s.page?.title === "Third");
  expect(ids(general(s).open)).toEqual([hello, second, third]);
  // A reopened row's view sits over the rows made before it, so its fold must not keep the hover from the row gliding up under the pointer.
  await hush.hover(...center(row(s, second).close));
  s = await hush.waitFor("second's X shown", s => row(s, second).closeShown);
  await hush.click(...center(row(s, second).close));
  await hush.waitFor("second closed by its X", s => !ids(general(s).open).includes(second));
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("second back", s => ids(general(s).open).join() === [hello, second, third].join() && !s.page?.loading);
  await hush.hover(...center(row(s, second).close));
  s = await hush.waitFor("second's X shown again", s => row(s, second).closeShown);
  await hush.click(...center(row(s, second).close));
  s = await hush.waitFor("third lit under the pointer", s => !ids(general(s).open).includes(second) && s.sidebar.hovering.join() === "Third");
  expect(row(s, third).closeShown).toBe(true);
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("second back again", s => ids(general(s).open).join() === [hello, second, third].join() && !s.page?.loading);
  // The checks below close Third and expect Second, so Second becomes the tab used before it.
  await hush.click(...center(row(s, second).frame));
  await hush.waitFor("Second shown", s => general(s).active === second && s.page?.title === "Second");
  await hush.click(...center(row(s, third).frame));
  await hush.waitFor("Third shown again", s => general(s).active === third && s.page?.title === "Third");
});

test("Cmd+Z brings a closed tab back while no text has focus, a page's field or its own Cmd+Z handler keeps the key, and a click on bare sidebar takes focus off the page", async () => {
  await hush.key("w", "cmd");
  let s = await hush.waitFor("the tab below", s => general(s).open.length === 2 && s.page?.title === "Second" && s.responder.inPage);
  await hush.key("z", "cmd");
  s = await hush.waitFor("Third back", s => general(s).open.length === 3 && general(s).active === third && s.page?.title === "Third");

  await hush.key("w", "cmd");
  s = await hush.waitFor("Second again", s => general(s).open.length === 2 && s.page?.title === "Second" && s.responder.inPage);
  const page = await hush.waitForPage("Second", p => p.url() === fixtures.url("/second"));
  await page.evaluate(() => {
    const w = window as any;
    w.zs = 0;
    document.body.insertAdjacentHTML("beforeend", '<input id="undo">');
    addEventListener("keydown", e => { if (e.metaKey && e.key === "z") { w.zs++; if (w.keepZ) e.preventDefault(); } });
  });
  const seen = () => page.evaluate(() => ({ zs: (window as any).zs, value: (document.querySelector("#undo") as HTMLInputElement).value }));
  await page.focus("#undo");
  await hush.type("abc");
  await settles(seen, { zs: 0, value: "abc" });
  await hush.key("z", "cmd");
  await settles(seen, { zs: 1, value: "" });
  // A reopen would land a moment after the key, so give it that moment before checking it didn't happen.
  await Bun.sleep(400);
  expect(ids(general(await hush.state()).open)).not.toContain(third);

  await page.evaluate(() => { (window as any).keepZ = true; (document.activeElement as HTMLElement).blur(); });
  await hush.key("z", "cmd");
  await settles(seen, { zs: 2, value: "" });
  await Bun.sleep(400);
  expect(ids(general(await hush.state()).open)).not.toContain(third);

  // A click on bare sidebar takes focus off the page, so Cmd+Z reopens past the field's typing and the page's own handler.
  await page.focus("#undo");
  await hush.type("abc");
  await settles(seen, { zs: 2, value: "abc" });
  s = await hush.state();
  const bottom = Math.max(...s.sidebar.rows.map((r: any) => r.frame.y + r.frame.h));
  await hush.click(s.sidebar.frame.x + s.sidebar.frame.w / 2, bottom + 80);
  s = await hush.waitFor("focus off the page", s => !s.responder.inPage);
  // The page's own changes must leave that focus alone.
  for (const title of ["Second retitled", "Second"]) {
    await page.evaluate(t => { document.title = t; }, title);
    s = await hush.waitFor(`the title ${title}`, s => s.page?.title === title);
  }
  expect(s.responder.inPage).toBe(false);
  await hush.key("z", "cmd");
  s = await hush.waitFor("Third back again", s => general(s).active === third && s.page?.title === "Third");
  expect(ids(general(s).open)).toEqual([hello, second, third]);
  expect(await seen()).toEqual({ zs: 2, value: "abc" });
});

test("Cmd+A reaches the page first, so a page's own handler keeps it, a page without one still selects all, and the address field selects its address", async () => {
  let s = await hush.waitFor("Third in the page", s => s.page?.title === "Third" && s.responder.inPage);
  const page = await hush.waitForPage("Third", p => p.url() === fixtures.url("/third"));
  // Google Docs draws its own text and selects it in its own Cmd+A handler, so the page has to see the key before Edit > Select All.
  await page.evaluate(() => {
    const w = window as any;
    w.as = 0;
    w.keepA = true;
    addEventListener("keydown", e => { if (e.metaKey && e.key === "a") { w.as++; if (w.keepA) e.preventDefault(); } });
    getSelection()!.removeAllRanges();
  });
  const seen = () => page.evaluate(() => ({ as: (window as any).as, selected: getSelection()!.toString().trim() }));
  await hush.key("a", "cmd");
  await settles(seen, { as: 1, selected: "" });
  // Select All would land a moment after the key, so give it that moment before checking it didn't happen.
  await Bun.sleep(400);
  expect(await seen()).toEqual({ as: 1, selected: "" });

  await page.evaluate(() => { (window as any).keepA = false; });
  await hush.key("a", "cmd");
  await settles(seen, { as: 2, selected: "third page" });

  await hush.key("l", "cmd");
  s = await hush.waitFor("the whole address to edit", s => s.responder.inAddress && s.address === fixtures.url("/third"));
  await hush.key("right");
  await hush.waitFor("the caret at the end", s => s.addressSelection?.[0] === s.address.length && s.addressSelection?.[1] === 0);
  await hush.key("a", "cmd");
  await hush.waitFor("the whole address selected", s => s.addressSelection?.[0] === 0 && s.addressSelection?.[1] === s.address.length);
  expect((await seen()).as).toBe(2);
  await hush.key("escape");
  await hush.waitFor("the page again", s => s.responder.inPage);
});

test("Shift+Cmd+D pins the tab at once, and closing a pinned tab only drops its page", async () => {
  await hush.call("debug.motion", { clear: true });
  await hush.key("d", "cmd", "shift");
  let s = await hush.waitFor("one pinned tab", s => general(s).pinned.length === 1);
  expect(s.motion.filter((m: any) => m.view === "moveShift")).toEqual([]);
  expect(ids(general(s).pinned)).toEqual([third]);
  expect(ids(general(s).open)).toEqual([hello, second]);
  expect(general(s).active).toBe(third);

  await hush.key("w", "cmd");
  s = await hush.waitFor("the pinned tab unloaded", s => general(s).pinned[0]?.loaded === false && s.page?.title === "Second");
  expect(general(s).active).toBe(second);
  expect(s.counts.pages).toBe(2);

  await hush.click(...center(row(s, third).frame));
  s = await hush.waitFor("the pinned tab loaded again", s => general(s).active === third && s.page?.title === "Third");
  expect(general(s).pinned[0].loaded).toBe(true);
});

test("a drag reorders the open tabs, a drag onto the divider pins, and the dropped row settles into its place", async () => {
  const motion = (s: any, view: string) => s.motion.filter((m: any) => m.view === view);
  await hush.call("debug.motion", { clear: true });
  let s = await hush.state();
  const from = center(row(s, second).frame);
  // A drop on the first open row's top stays among the open tabs, since only the divider above it pins.
  await hush.drag(from, [from[0], row(s, hello).frame.y + 6]);
  s = await hush.waitFor("Second on top", s => general(s).open[0]?.id === second);
  expect(ids(general(s).open)).toEqual([second, hello]);
  expect(ids(general(s).pinned)).toEqual([third]);
  expect(row(s, second).frame.y).toBeLessThan(row(s, hello).frame.y);
  expect(motion(s, "dropSettle")).toEqual([{ view: "dropSettle", kind: "glide", duration: 0.15, scale: null, reduced: false }]);
  expect(motion(s, "dropGap").length).toBeGreaterThan(0);
  expect(motion(s, "dropGap").every((m: any) => m.kind === "move" && m.duration === 0.12 && !m.reduced)).toBe(true);

  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.drag(center(row(s, hello).frame), [from[0], center(s.sidebar.clear)[1]]);
  s = await hush.waitFor("Hello pinned", s => general(s).pinned.length === 2);
  expect(ids(general(s).pinned)).toEqual([third, hello]);
  expect(ids(general(s).open)).toEqual([second]);
  expect(motion(s, "dropSettle")).toEqual([{ view: "dropSettle", kind: "glide", duration: null, scale: null, reduced: true }]);
  expect(motion(s, "dropGap").length).toBeGreaterThan(0);
  expect(motion(s, "dropGap").every((m: any) => m.duration === null && m.reduced)).toBe(true);
  await hush.call("debug.motion", { reduced: false });
  // The rows settle where the list says once the drop animation is over.
  await Bun.sleep(300);
  s = await hush.state();
  expect(row(s, hello).frame.y).toBeLessThan(s.sidebar.clear.y);
  expect(row(s, second).frame.y).toBeGreaterThan(s.sidebar.clear.y);
  expect(s.sidebar.newTab.y).toBe(row(s, second).frame.y + 40);
});

test("Cmd+Opt+Down and Up walk the sidebar order and wrap, Cmd+Shift+] and [ walk it too, and Cmd+1 and Cmd+9 jump", async () => {
  await hush.key("1", "cmd");
  await hush.waitFor("the first tab", s => general(s).active === third && s.page?.title === "Third");
  await hush.key("down", "cmd", "opt");
  await hush.waitFor("the next tab", s => general(s).active === hello);
  await hush.key("9", "cmd");
  await hush.waitFor("the last tab", s => general(s).active === second && s.page?.title === "Second");
  await hush.key("down", "cmd", "opt");
  await hush.waitFor("wrapped to the first", s => general(s).active === third);
  await hush.key("up", "cmd", "opt");
  await hush.waitFor("wrapped back to the last", s => general(s).active === second);
  await hush.key("up", "cmd", "opt");
  await hush.waitFor("one up", s => general(s).active === hello);
  await hush.key("]", "cmd", "shift");
  await hush.waitFor("Cmd+Shift+] to the next", s => general(s).active === second);
  await hush.key("[", "cmd", "shift");
  await hush.waitFor("Cmd+Shift+[ back", s => general(s).active === hello);
});

// The walk above showed third, second and then hello last, so recency differs from the sidebar's third, hello, second.
test("Ctrl+Tab goes back to the last tab, and holding Ctrl walks the recent tabs until it comes up", async () => {
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("the last tab", s => general(s).active === second && s.switcher === null);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("back again", s => general(s).active === hello && s.switcher === null);
  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  // Every tab here showed this launch, so the engine has a picture of each, and the shown tab's is drawn fresh.
  // A page stops observing once its picture is in, since an observer on a shown page holds memory in the GPU process.
  let s = await hush.waitFor("the strip with its pictures", s => s.switcher?.shown && s.switcher.pictures.every(Boolean) && s.thumbnailAsks === 0);
  const titleOf = (id: string) => [...general(s).pinned, ...general(s).open].find((t: any) => t.id === id).title;
  expect(s.switcher).toMatchObject({ ids: [hello, second, third], selected: 2, titles: [hello, second, third].map(titleOf) });
  expect(s.switcher).toMatchObject({ pictures: [true, true, true], hosts: [null, null, null], folders: [null, null, null] });
  expect(general(s).active).toBe(hello);
  const card = s.sidebar.card;
  const strip = s.switcher.frame;
  expect(Math.abs(strip.x + strip.w / 2 - (card.x + card.w / 2))).toBeLessThan(1);
  // The tiles sit side by side, most recent first, each a 3:2 picture over its title.
  expect(s.switcher.rows.map((r: any) => [r.x - strip.x, r.y - strip.y, r.w, r.h])).toEqual([[12, 12, 164, 142], [176, 12, 164, 142], [340, 12, 164, 142]]);
  expect(s.switcher.thumbs.map((t: any, i: number) => [t.x - s.switcher.rows[i].x, t.y - s.switcher.rows[i].y, t.w, t.h]))
    .toEqual([[10, 10, 144, 96], [10, 10, 144, 96], [10, 10, 144, 96]]);
  expect([strip.w, strip.h]).toEqual([516, 166]);
  await hush.capture("switcher");
  await hush.flags();
  s = await hush.waitFor("the third tab", s => general(s).active === third && s.page?.title === "Third" && s.switcher === null);
  await hush.key("tab", "ctrl", "shift");
  s = await hush.waitFor("the list from the end", s => s.switcher?.shown);
  expect(s.switcher).toMatchObject({ ids: [third, hello, second], selected: 2 });
  await hush.key("tab", "ctrl", "shift");
  await hush.waitFor("one up", s => s.switcher?.selected === 1);
  // Ctrl+` steps back like Ctrl+Shift+Tab, the way Cmd+` does in the macOS app switcher.
  await hush.key("`", "ctrl");
  await hush.waitFor("one more up with Ctrl+`", s => s.switcher?.selected === 0);
  await hush.key("tab", "ctrl");
  await hush.waitFor("one down again", s => s.switcher?.selected === 1);
  await hush.flags("ctrl");
  expect((await hush.state()).switcher.selected).toBe(1);
  await hush.flags();
  await hush.waitFor("the tab one up", s => general(s).active === hello && s.switcher === null);
});

test("Escape backs out of the switcher, and a click on a row shows that tab before Ctrl comes up", async () => {
  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  let s = await hush.waitFor("the list", s => s.switcher?.shown);
  await hush.key("escape", "ctrl");
  s = await hush.waitFor("the list gone", s => s.switcher === null);
  await hush.flags();
  await Bun.sleep(300);
  expect(general(await hush.state()).active).toBe(hello);

  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  s = await hush.waitFor("the list again", s => s.switcher?.shown && s.switcher.rows.length === 3);
  expect(s.switcher.selected).toBe(2);
  const middle = s.switcher.ids[1];
  await hush.click(...center(s.switcher.rows[1]), "left", 1, ["ctrl"]);
  await hush.waitFor("the clicked tab", s => s.switcher === null && general(s).active === middle);
  await hush.flags();
  await Bun.sleep(300);
  expect(general(await hush.state()).active).toBe(middle);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("back on Hello", s => general(s).active === hello && s.switcher === null);
});

test("a Space button switches the sidebar to that Space's tabs and name", async () => {
  let s = await hush.state();
  expect(s.sidebar.spaceTitle.text).toBe("General");
  expect(s.sidebar.spaceTitle.frame.y + s.sidebar.spaceTitle.frame.h).toBeLessThanOrEqual(s.sidebar.rows[0].frame.y);
  await hush.capture("tabs");
  const campus = s.sidebar.spaces.find((b: any) => b.id === "campus");
  await hush.click(...center(campus.frame));
  s = await hush.waitFor("Campus's one tab", s => s.space === "campus" && s.page?.title === "Hello" && s.sidebar.rows.length === 1);
  expect(s.sidebar.spaceTitle.text).toBe("Campus");
  await hush.click(...center(s.sidebar.spaces.find((b: any) => b.id === "general").frame));
  s = await hush.waitFor("General's tabs", s => s.space === "general" && s.sidebar.rows.length === 3);
  expect(general(s).active).toBe(hello);
  expect(s.sidebar.spaceTitle.text).toBe("General");
});

test("Cmd+S hides the sidebar so the card fills the window under the toolbar, Cmd+L leaves it hidden, and the toolbar's button shows it again", async () => {
  // The sidebar leaves by its left edge while the card's edge and the toolbar's buttons follow it, so the clock is held half-way through the hide.
  const docks = (s: any) => s.motion.filter((m: any) => m.view === "sidebarDock")
    .map((m: any) => [m.kind, Math.round(m.duration * 1000) / 1000, Math.round((m.offset ?? -1) * 1000) / 1000, m.reduced]);
  await hush.call("debug.motion", { clear: true, freeze: true });
  await hush.key("s", "cmd");
  await hush.call("debug.motion", { advance: 0.075 });
  let s = await hush.state();
  expect(s.sidebar.dock).toBeCloseTo(0.2287, 3);
  expect(s.sidebar).toMatchObject({ visible: false, peek: false, frame: { x: -185, w: 240 } });
  expect(s.sidebar.card.x).toBe(61);
  expect(s.sidebar.card.x + s.sidebar.card.w).toBe(s.window.frame.w - 8);
  expect(s.toolbar.frame.x).toBe(61);
  expect(s.toolbar.toggle.frame.x).toBe(119);
  await hush.capture("sidebar-leaving");
  // A second press turns it around from where it shows and takes its share of the time.
  await hush.key("s", "cmd");
  s = await hush.state();
  expect(s.sidebar.visible).toBe(true);
  expect(docks(s)).toEqual([["hide", 0.15, 1, false], ["show", 0.154, 0.229, false]]);
  // Every other control call lands a move, so only debug.motion's answer shows that the move ends with no call to land it.
  let moved = await hush.call("debug.motion", { freeze: false });
  expect(moved.sidebarDock).toBeCloseTo(0.2287, 3);
  await Bun.sleep(500);
  moved = await hush.call("debug.motion", { reduced: false });
  expect(moved.sidebarDock).toBeNull();
  expect(moved.dockSteps[0]).toBeGreaterThanOrEqual(2);
  s = await hush.waitFor("the sidebar back in place", s => s.sidebar.dock === null && s.sidebar.card.x === 240 && s.sidebar.frame.x === 0);
  expect(s.toolbar.toggle.frame.x).toBe(246);
  // Reduce Motion lands the hide at once and only fades the sidebar back in.
  await hush.call("debug.motion", { reduced: true, clear: true, freeze: true });
  await hush.key("s", "cmd");
  s = await hush.state();
  expect(s.sidebar).toMatchObject({ visible: false, dock: null, card: { x: 8 } });
  await hush.key("s", "cmd");
  s = await hush.state();
  expect(s.sidebar).toMatchObject({ visible: true, dock: null, card: { x: 240 }, frame: { x: 0, w: 240 } });
  expect(s.motion.filter((m: any) => m.view === "sidebarDock")).toEqual([{ view: "sidebarDock", kind: "enter", duration: 0.1, scale: null, reduced: true }]);
  await hush.call("debug.motion", { reduced: false, freeze: false });

  await hush.key("s", "cmd");
  s = await hush.waitFor("no sidebar", s => !s.sidebar.visible && s.sidebar.card.x === 8);
  expect(s.sidebar.card.w).toBe(s.window.frame.w - 16);
  expect(s.responder.inPage).toBe(true);
  // The toolbar now starts at the window's edge, so its buttons start past the traffic lights.
  expect(s.toolbar).toMatchObject({ shown: true, frame: { x: 8, y: 0, w: s.window.frame.w - 16, h: 46 } });
  expect(s.window.lights).toBe(true);
  await hush.waitFor("the lights on the row with no sidebar", lit);
  expect(s.toolbar.toggle).toMatchObject({ frame: { x: 82 }, label: "Show Sidebar ⌘S" });
  await hush.capture("no-sidebar");

  await hush.key("l", "cmd");
  s = await hush.waitFor("the address in focus", s => s.responder.inAddress && s.toolbar.pillShown);
  expect(s.sidebar).toMatchObject({ visible: false, peek: false });
  await hush.capture("no-sidebar-address");
  await hush.key("escape");
  s = await hush.waitFor("the page in focus again", s => s.responder.inPage && !s.toolbar.pillShown);

  await hush.click(...center(s.toolbar.toggle.frame));
  s = await hush.waitFor("the sidebar back", s => s.sidebar.visible && s.sidebar.card.x === 240);
  expect(s.toolbar).toMatchObject({ frame: { x: 240 }, toggle: { frame: { x: 246 }, label: "Hide Sidebar ⌘S" } });
});

test("a hidden sidebar slides out over the page at the left edge, takes clicks, slides back over the page, wears the window's light or dark fill, and Cmd+S docks it", async () => {
  await hush.key("s", "cmd");
  let s = await hush.waitFor("no sidebar", s => !s.sidebar.visible && !s.sidebar.peek && s.sidebar.card.x === 8);
  const card = s.sidebar.card;
  const [, middle] = center(card);
  await hush.call("debug.motion", { clear: true });
  await hush.hover(2, middle);
  s = await hush.waitFor("the sidebar out", s => s.sidebar.peek && s.sidebar.frame.x === 0 && s.sidebar.frame.w === 240);
  expect(s.sidebar.card).toEqual(card);
  // The frame lands at once and only the layer slides, and leaving is quicker than coming out.
  const slides = (s: any) => s.motion.filter((m: any) => m.view === "sidebar").map((m: any) => [m.kind, m.duration, m.reduced]);
  expect(slides(s)).toEqual([["slideIn", 0.2, false]]);
  await hush.capture("sidebar-peek");

  const other = s.sidebar.rows.find((r: any) => r.id !== hello);
  await hush.click(...center(other.frame));
  s = await hush.waitFor("the other tab shown", s => general(s).active === other.id);
  await hush.click(...center(row(s, hello).frame));
  s = await hush.waitFor("Hello shown again, still out", s => general(s).active === hello && s.sidebar.peek);

  await hush.hover(...center(card));
  await hush.waitFor("the sidebar gone over the page", s => !s.sidebar.peek && s.sidebar.card.x === 8);
  s = await hush.waitFor("the slide back done", s => !s.sidebar.sliding);
  expect(slides(s)).toEqual([["slideIn", 0.2, false], ["slideOut", 0.15, false]]);

  // Reduce Motion fades it in place instead.
  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.hover(2, middle);
  s = await hush.waitFor("out again", s => s.sidebar.peek);
  expect(slides(s)).toEqual([["slideIn", 0.1, true]]);
  await hush.hover(...center(card));
  await hush.waitFor("gone again", s => !s.sidebar.peek && !s.sidebar.sliding);
  await hush.call("debug.motion", { reduced: false });

  // The sidebar picks its fill as it comes out, and one of these two is never the Mac's own appearance. A change while it is out shows too.
  const bright = (s: any) => [1, 3, 5].reduce((sum, i) => sum + parseInt(s.sidebar.peekFill.slice(i, i + 2), 16), 0) / 765 > 0.5;
  const was = s.appearance;
  for (const [first, then] of [["light", "dark"], ["dark", "light"]]) {
    await hush.call("debug.appearance", { name: first });
    await hush.hover(2, middle);
    s = await hush.waitFor(`out in ${first}`, s => s.sidebar.peek && !s.sidebar.sliding);
    expect(bright(s)).toBe(first === "light");
    await hush.capture(`sidebar-peek-${first}`);
    await hush.call("debug.appearance", { name: then });
    await hush.waitFor(`the fill follows the change to ${then}`, s => bright(s) === (then === "light"));
    await hush.hover(...center(card));
    await hush.waitFor(`gone in ${then}`, s => !s.sidebar.peek && !s.sidebar.sliding);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: was } : {});

  // Docking mid-slide drops the slide, so the docked sidebar shows in place at once.
  await hush.hover(2, middle);
  await hush.waitFor("out a third time", s => s.sidebar.peek);
  await hush.key("s", "cmd");
  s = await hush.waitFor("docked", s => s.sidebar.visible && !s.sidebar.peek && s.sidebar.card.x === 240 && s.sidebar.frame.x === 0);
  expect(s.sidebar.sliding).toBe(false);
});

test("the row menu copies a tab's link, it or Cmd+D duplicates a tab under it with its history, a pinned tab's copy lands after the open tabs, and the menu closes the tabs below", async () => {
  let s = await hush.state();
  const pinned = await hush.menu(...center(row(s, hello).frame), "Copy Link");
  expect(pinned.items).toEqual(["Copy Link", "Duplicate Tab", "Rename Tab", "Move to Space", "", "Unpin Tab", "Add to Favorites", "New Folder", "Close Tab", "", "Mute Tab", "", "Lend to Claude", "",
    "Reset Site Permissions"]);
  s = await hush.waitFor("the link copied", s => s.clipboard === fixtures.url("/popup") && s.toast.shown);
  expect(s.toast.text).toBe("Copied URL");

  await hush.menu(...center(row(s, hello).frame), "Duplicate Tab");
  s = await hush.waitFor("the pinned tab's copy after the open tabs", s => general(s).open.length === 2 && s.page?.title === "Popup" && !s.page.loading);
  const copy = general(s).open[1].id;
  expect(ids(general(s).open)).toEqual([second, copy]);
  expect(general(s).active).toBe(copy);
  expect(s.page.canGoBack).toBe(true);
  await hush.key("[", "cmd");
  s = await hush.waitFor("the copy back on Hello", s => s.page?.title === "Hello" && general(s).active === copy);
  expect(general(s).pinned[1]).toMatchObject({ id: hello, title: "Popup" });

  await hush.click(...center(row(s, second).frame));
  s = await hush.waitFor("Second shown", s => general(s).active === second && s.page?.title === "Second");
  await hush.key("d", "cmd");
  s = await hush.waitFor("Second's copy under it", s => general(s).open.length === 3 && s.page?.title === "Second");
  const below = general(s).open[1].id;
  expect(ids(general(s).open)).toEqual([second, below, copy]);
  expect(general(s).active).toBe(below);
  await hush.capture("duplicated");

  const pages = s.counts.pages;
  const menu = await hush.menu(...center(row(s, second).frame), "Close Tabs Below");
  expect(menu.items).toContain("Close Tabs Below");
  s = await hush.waitFor("only Second left open", s => general(s).open.length === 1 && general(s).active === second && !s.page?.loading);
  expect(ids(general(s).open)).toEqual([second]);
  expect(s.counts.pages).toBe(pages - 2);
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the nearest back first", s => general(s).open.length === 2 && general(s).active === below);
  expect(ids(general(s).open)).toEqual([second, below]);
  await hush.click(...center(row(s, second).frame));
  await hush.waitFor("Second shown for the move", s => general(s).active === second && s.page?.title === "Second");
});

test("Move to Space sends a hidden tab off with a toast, and moving the shown tab takes the window with it", async () => {
  let s = await hush.state();
  const pages = (s: any) => s.spaces.find((p: any) => p.id === "general").pages;
  const before = pages(s);
  const engine = s.counts.pages;
  const moved = await hush.menu(...center(row(s, third).frame), "Move to Space > Office");
  expect(moved.items).toEqual(["Campus", "Office", "Personal"]);
  s = await hush.waitFor("Third gone to Office", s => general(s).pinned.length === 1 && s.toast.text === "Moved to Office");
  expect(s.toast.action).toBe("Always for 127.0.0.1");
  expect(s.toast.button).not.toBeNull();
  expect(ids(general(s).pinned)).toEqual([hello]);
  expect(general(s).active).toBe(second);
  expect(pages(s)).toBe(before - 1);
  expect(s.counts.pages).toBe(engine - 1);

  await hush.menu(...center(row(s, second).frame), "Move to Space > Campus");
  s = await hush.waitFor("Second shown in Campus", s => s.space === "campus" && s.page?.title === "Second" && !s.page.loading);
  expect(s.toast).toMatchObject({ shown: true, text: "Moved to Campus", action: "Always for 127.0.0.1" });
  expect(s.tabs.campus.open.at(-1)).toMatchObject({ id: second, url: fixtures.url("/second") });
  expect(s.tabs.campus.open.length).toBe(2);
  expect(s.tabs.campus.active).toBe(second);
  expect(general(s).open.map((t: any) => t.title)).toEqual(["Second"]);
  expect(general(s).active).toBe(general(s).open[0].id);
  expect(pages(s)).toBe(before - 2);

  await hush.click(...center(s.sidebar.spaces.find((b: any) => b.id === "office").frame));
  s = await hush.waitFor("Third in Office", s => s.space === "office" && s.page?.title === "Third" && !s.page.loading);
  expect(ids(s.tabs.office.pinned)).toEqual([third]);
  expect(s.tabs.office.open).toEqual([]);
  await hush.capture("moved");
});

test("Rename Tab or a double-click names a tab past its page's title until the name is cleared, Escape keeps the old name, and a name too long for the row fades at its end", async () => {
  let s = await hush.state();
  const tab = (s: any) => s.tabs.office.pinned[0];
  const rename = async () => {
    await hush.menu(...center(row(s, third).frame), "Rename Tab");
    s = await hush.waitFor("the rename field", s => row(s, third).renaming);
  };
  await hush.open(fixtures.url("/retitle"));
  s = await hush.waitFor("the first title", s => tab(s).title === "Before" && !s.page.loading);
  await rename();
  await hush.type("Taxes");
  s = await hush.waitFor("a title that lands mid-edit", s => tab(s).title === "After");
  expect(row(s, third)).toMatchObject({ renaming: true, ring: false, title: "Taxes" });
  await hush.capture("renaming");
  await hush.key("return");
  s = await hush.waitFor("the named tab", s => tab(s).name === "Taxes" && !row(s, third).renaming && s.responder.inPage);
  expect(row(s, third).title).toBe("Taxes");

  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("Second in the named tab", s => tab(s).title === "Second" && !s.page.loading);
  expect(tab(s).name).toBe("Taxes");
  expect(row(s, third).title).toBe("Taxes");
  await hush.capture("named");

  await rename();
  await hush.type("Nope");
  await hush.key("escape");
  s = await hush.waitFor("the edit dropped", s => !row(s, third).renaming && s.responder.inPage);
  expect(tab(s).name).toBe("Taxes");
  expect(row(s, third).title).toBe("Taxes");

  await rename();
  await hush.type("Bills");
  await hush.key("l", "cmd");
  s = await hush.waitFor("the name kept as focus left", s => tab(s).name === "Bills" && s.responder.inAddress);
  expect(row(s, third).renaming).toBe(false);

  await rename();
  await hush.type("Rent");
  const bare = s.sidebar.newTab;
  await hush.click(bare.x + bare.w / 2, (bare.y + bare.h + s.sidebar.spaces[0].frame.y) / 2);
  s = await hush.waitFor("the name kept by a click outside", s => tab(s).name === "Rent" && !row(s, third).renaming && !s.responder.inPage);
  expect(row(s, third).fades).toBe(false);

  const long = "A tab name long enough to fade out before the end of its sidebar row";
  await rename();
  await hush.type(long);
  expect(row(await hush.state(), third)).toMatchObject({ renaming: true, fades: false });
  await hush.key("return");
  s = await hush.waitFor("the long name", s => tab(s).name === long && !row(s, third).renaming);
  expect(row(s, third)).toMatchObject({ title: long, fades: true, tip: long });
  await hush.capture("long-name");

  await rename();
  await hush.key("delete");
  await hush.key("return");
  s = await hush.waitFor("the page's title back", s => !tab(s).name && row(s, third).title === "Second");
  expect(row(s, third)).toMatchObject({ fades: false, tip: null });

  await hush.click(...center(row(s, third).frame), "left", 2);
  s = await hush.waitFor("the field from a double-click", s => row(s, third).renaming);
  await hush.key("escape");
  s = await hush.waitFor("the double-click's edit dropped", s => !row(s, third).renaming && s.responder.inPage);
  expect(row(s, third).title).toBe("Second");

  // The row's icon shows the site, so its title leaves out the site's name, and Return on that name sets none.
  const whole = "Grades · sam@example.com · Localhost";
  await hush.open(fixtures.url("/tidy").replace("127.0.0.1", "localhost"));
  s = await hush.waitFor("the tidied row", s => tab(s).title === whole && row(s, third).title === "Grades");
  expect(row(s, third).tip).toBe(whole);
  await rename();
  expect(row(s, third).title).toBe("Grades");
  await hush.key("return");
  s = await hush.waitFor("the rename ended", s => !row(s, third).renaming && s.responder.inPage);
  expect(tab(s).name).toBeFalsy();
  expect(row(s, third)).toMatchObject({ title: "Grades", tip: whole });
  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("Second again", s => row(s, third).title === "Second" && !s.page.loading);
  expect(row(s, third).tip).toBeNull();
});

test("Clear sweeps the open tabs out and shows the pinned tab above it, its toast's Undo brings them all back, and after Cmd+Shift+K, Cmd+Shift+T brings them back top first", async () => {
  let s = await hush.state();
  expect(s.sidebar.clear).toBeNull();
  const pages = (s: any) => s.spaces.find((p: any) => p.id === "general").pages;
  await hush.click(...center(s.sidebar.spaces.find((b: any) => b.id === "general").frame));
  s = await hush.waitFor("General back", s => s.space === "general" && !s.page?.loading);
  const copy = general(s).open[0].id;
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("a second open tab shown", s => general(s).open.length === 2 && s.page?.title === "Second");
  const newest = general(s).open[1].id;
  expect(s.sidebar.clear.y).toBeGreaterThan(row(s, hello).frame.y + row(s, hello).frame.h);
  expect(s.sidebar.clear.y + s.sidebar.clear.h).toBeLessThan(row(s, copy).frame.y);
  expect(s.sidebar.newTab.y).toBe(row(s, newest).frame.y + 40);
  await hush.hover(...center(s.sidebar.clear));
  expect((await hush.state()).lit).toEqual(["Clear"]);
  await hush.capture("clear");
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);

  const engine = s.counts.pages;
  const before = pages(s);
  const shown = general(s).active;
  const motion = (s: any, view: string) => s.motion.filter((m: any) => m.view === view);
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.sidebar.clear));
  s = await hush.waitFor("only the pinned tab", s => general(s).open.length === 0 && general(s).active === hello && !s.page?.loading);
  expect(s.page.title).toBe(general(s).pinned[0].title);
  expect(pages(s)).toBe(1);
  expect(s.counts.pages).toBe(engine - (before - 1));
  expect(s.sidebar.clear).toBeNull();
  expect(motion(s, "clear")).toEqual([{ view: "clear", kind: "sweep", duration: 0.18, scale: null, reduced: false, offset: -12, count: 2 }]);
  expect(motion(s, "clearShift")).toHaveLength(1);
  await hush.waitFor("the swept rows gone", s => s.sidebar.leaving === 0);
  expect(s.toast).toMatchObject({ shown: true, text: "Closed 2 tabs", action: "Undo" });
  await hush.capture("clear-undo");
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("both back by Undo", s => general(s).open.length === 2 && general(s).active === shown && !s.toast.shown);
  expect(ids(general(s).open)).toEqual([copy, newest]);

  await hush.call("debug.motion", { clear: true });
  await hush.key("k", "cmd", "shift");
  s = await hush.waitFor("cleared by the key", s => general(s).open.length === 0 && general(s).active === hello);
  expect(motion(s, "clear")).toEqual([]);
  expect(s.sidebar.leaving).toBe(0);
  expect(s.toast).toMatchObject({ shown: true, text: "Closed 2 tabs", action: "Undo" });
  const undo = s.toast.button;
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the top tab back first", s => general(s).open.length === 1 && general(s).active === copy);
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("both back again", s => general(s).open.length === 2 && general(s).active === newest);
  expect(s.toast.shown).toBe(true);
  await hush.click(...center(undo));
  s = await hush.waitFor("the toast gone with nothing left to bring back", s => !s.toast.shown);
  expect(ids(general(s).open)).toEqual([copy, newest]);
});

test("Cmd+click and Shift+click pick rows while the shown tab stays, and Cmd+Shift+C, the row menu and Cmd+W copy, split, move or close them together", async () => {
  let s = await hush.state();
  const [top, copy] = ids(general(s).open);
  await hush.newTab(fixtures.url("/third"));
  s = await hush.waitFor("a third open tab shown", s => general(s).open.length === 3 && s.page?.title === "Third" && !s.page.loading);
  const fresh = general(s).active;
  const picked = (s: any) => s.sidebar.rows.filter((r: any) => r.picked).map((r: any) => r.id);

  await hush.click(...center(row(s, copy).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the copy picked", s => picked(s).length === 1);
  expect(picked(s)).toEqual([copy]);
  expect(general(s).active).toBe(fresh);
  expect(s.sidebar.selection).toEqual([copy, fresh]);
  // A Shift+click counts from the last Cmd+click and crosses the divider.
  await hush.click(...center(row(s, hello).frame), "left", 1, ["shift"]);
  s = await hush.waitFor("a range up to the pinned tab", s => picked(s).length === 3);
  expect(picked(s)).toEqual([hello, top, copy]);
  expect(s.sidebar.selection).toEqual([hello, top, copy, fresh]);
  await hush.click(...center(row(s, hello).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the pinned tab back out", s => picked(s).length === 2);
  expect(s.sidebar.selection).toEqual([top, copy, fresh]);
  expect(general(s).active).toBe(fresh);
  await hush.capture("picked");

  await hush.key("c", "cmd", "shift");
  s = await hush.waitFor("three links copied", s => s.toast?.shown && s.toast.text === "Copied 3 links");
  expect(s.clipboard).toBe(general(s).open.map((t: any) => t.url).join("\n"));
  expect(picked(s)).toEqual([top, copy]);
  const group = await hush.menu(...center(row(s, top).frame), "Copy 3 Links");
  expect(group.items).toEqual(["Ask Claude About 3 Tabs", "Copy 3 Links", "Open in Split View", "New Folder with 3 Tabs", "Move 3 Tabs to Space", "", "Close 3 Tabs"]);

  const closes = (s: any) => s.motion.filter((m: any) => m.view === "closeShift" || m.view === "closeRow").map((m: any) => [m.view, m.kind, m.count ?? null]);
  await hush.call("debug.motion", { clear: true });
  await hush.key("w", "cmd");
  s = await hush.waitFor("the three closed at once", s => general(s).open.length === 0 && general(s).active === hello && !s.page?.loading);
  expect(s.toast).toMatchObject({ shown: true, text: "Closed 3 tabs", action: "Undo" });
  expect(s.sidebar.selection).toEqual([]);
  expect(closes(s)).toEqual([["closeShift", "glide", null], ["closeRow", "collapse", 3]]);
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("all three back by Undo", s => general(s).open.length === 3 && general(s).active === fresh && !s.toast.shown);
  expect(ids(general(s).open)).toEqual([top, copy, fresh]);

  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the top tab picked", s => picked(s).length === 1);
  await hush.click(...center(row(s, copy).frame));
  s = await hush.waitFor("a plain click shows its tab and drops the pick", s => general(s).active === copy && picked(s).length === 0);
  expect(s.sidebar.selection).toEqual([]);
  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the top tab picked again", s => picked(s).length === 1);
  const single = await hush.menu(...center(row(s, fresh).frame), "Copy Link");
  expect(single.items).toContain("Duplicate Tab");
  s = await hush.waitFor("the other row's menu drops the pick", s => picked(s).length === 0);

  await hush.click(...center(row(s, fresh).frame), "middle");
  s = await hush.waitFor("back to two open tabs", s => general(s).open.length === 2);
  expect(ids(general(s).open)).toEqual([top, copy]);

  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the top tab picked for a split", s => picked(s).length === 1);
  await hush.menu(...center(row(s, top).frame), "Open in Split View");
  s = await hush.waitFor("the picked tabs in one split", s => (s.panes ?? []).length === 2);
  expect(general(s).splits).toEqual([[top, copy]]);
  expect(general(s).active).toBe(copy);
  expect(s.sidebar.selection).toEqual([]);
  await hush.menu(...center(row(s, top).frame), "Separate All Tabs");
  s = await hush.waitFor("the split ended", s => general(s).splits.length === 0 && s.panes.length === 1);

  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the top tab picked to move", s => picked(s).length === 1);
  await hush.menu(...center(row(s, top).frame), "Move 2 Tabs to Space > Campus");
  s = await hush.waitFor("both shown in Campus", s => s.space === "campus" && s.tabs.campus.active === copy && s.page?.title && !s.page.loading);
  expect(s.toast).toMatchObject({ shown: true, text: "Moved 2 tabs to Campus" });
  expect(s.toast.action).toBeFalsy();
  expect(ids(s.tabs.campus.open).slice(-2)).toEqual([top, copy]);
  expect(general(s).open).toEqual([]);
  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the top tab picked in Campus", s => picked(s).length === 1);
  await hush.menu(...center(row(s, top).frame), "Move 2 Tabs to Space > General");
  s = await hush.waitFor("both back in General", s => s.space === "general" && general(s).active === copy && s.page?.title && !s.page.loading);
  expect(ids(general(s).open)).toEqual([top, copy]);
  expect(ids(s.tabs.campus.open)).not.toContain(top);

  // A pinned and two open tabs go into one folder that takes the pinned tab's place, in sidebar order, and its name field opens.
  await hush.click(...center(row(s, hello).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the pinned tab picked", s => picked(s).includes(hello));
  await hush.click(...center(row(s, top).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("three picked", s => s.sidebar.selection.length === 3);
  expect(s.sidebar.selection).toEqual([hello, top, copy]);
  await hush.menu(...center(row(s, top).frame), "New Folder with 3 Tabs");
  s = await hush.waitFor("the folder's name field", s => s.sidebar.folders[0]?.renaming && general(s).folders[0]?.items.length === 3);
  expect(general(s).folders[0]).toMatchObject({ parent: null, collapsed: false, items: [hello, top, copy] });
  expect(s.sidebar.folders[0].ring).toBe(false);
  expect(general(s).open).toEqual([]);
  expect(s.sidebar.selection).toEqual([]);
  expect(s.sidebar.folders[0]).toMatchObject({ title: "New Folder", depth: 0, open: true });
  await hush.capture("folder-from-picked");
  await hush.type("Mixed");
  await hush.key("return");
  s = await hush.waitFor("Mixed named", s => general(s).folders[0]?.name === "Mixed" && !s.sidebar.folders[0].renaming);
  // The next scenario starts from open tabs and a pinned hello, so the two open ones come back out.
  for (const id of [top, copy]) {
    await hush.menu(...center(row(s, id).frame), "Unpin Tab");
    s = await hush.waitFor("the tab open again", s => ids(general(s).open).includes(id));
  }
  expect(general(s).folders[0].items).toEqual([hello]);
});

test("a pinned tab goes back to its pinned URL from the menu, its icon and slash or Cmd+W, and Update Pinned URL moves it", async () => {
  let s = await hush.state();
  const pin = (s: any) => general(s).pinned[0];
  const home = pin(s).home;
  expect(home).toBe(pin(s).url);
  await hush.click(...center(row(s, hello).frame));
  s = await hush.waitFor("the pinned tab shown", s => general(s).active === hello && s.page?.url === home && !s.page.loading);
  const homeTitle = s.page.title;

  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("the pinned tab away", s => pin(s).url === fixtures.url("/second") && !s.page.loading && row(s, hello).home !== null);
  expect(pin(s).home).toBe(home);
  expect(row(s, hello).slash).toBe(true);
  const slash = row(s, hello).slashFrame;
  expect(row(s, hello).home.x + row(s, hello).home.w).toBeGreaterThanOrEqual(slash.x + slash.w);
  await hush.hover(...center(slash));
  s = await hush.state();
  expect(s.lit).toEqual(["Back to Pinned URL"]);
  await hush.capture("pinned-away");
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  const menu = await hush.menu(...center(row(s, hello).frame), "Back to Pinned URL");
  expect(menu.items).toContain("Update Pinned URL");
  expect(menu.items).toContain("Close Tab");
  expect(menu.items).not.toContain("Remove Tab");
  s = await hush.waitFor("back on the pinned URL", s => pin(s).url === home && s.page?.title === homeTitle && !s.page.loading && row(s, hello).home === null);
  expect(row(s, hello).slash).toBe(false);
  expect(row(s, hello).slashFrame).toBeNull();

  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("away for a click on the slash", s => pin(s).url === fixtures.url("/second") && !s.page.loading && row(s, hello).slashFrame !== null);
  await hush.click(...center(row(s, hello).slashFrame));
  s = await hush.waitFor("home from the slash", s => pin(s).url === home && s.page?.title === homeTitle && !s.page.loading && row(s, hello).home === null);

  await hush.open(fixtures.url("/third"));
  s = await hush.waitFor("away again", s => pin(s).url === fixtures.url("/third") && !s.page.loading);
  await hush.key("w", "cmd");
  s = await hush.waitFor("home and unloaded", s => !pin(s).loaded && pin(s).url === home && general(s).active !== hello);
  expect(pin(s).title).toBe(homeTitle);
  await hush.click(...center(row(s, hello).frame));
  s = await hush.waitFor("the pinned URL loaded", s => general(s).active === hello && s.page?.url === home && !s.page.loading);

  await hush.open(fixtures.url("/third"));
  s = await hush.waitFor("on Third", s => pin(s).url === fixtures.url("/third") && !s.page.loading);
  await hush.menu(...center(row(s, hello).frame), "Update Pinned URL");
  s = await hush.waitFor("Third pinned", s => pin(s).home === fixtures.url("/third"));

  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("away from Third", s => pin(s).url === fixtures.url("/second") && !s.page.loading);
  await hush.click(...center(row(s, general(s).open[0].id).frame));
  s = await hush.waitFor("another tab shown", s => general(s).active !== hello && !s.page?.loading);
  const engine = s.counts.pages;
  await hush.menu(...center(row(s, hello).frame), "Back to Pinned URL");
  s = await hush.waitFor("the hidden tab home", s => !pin(s).loaded && pin(s).url === fixtures.url("/third"));
  expect(pin(s).title).toBe("Third");
  expect(s.counts.pages).toBe(engine - 1);
  const atHome = await hush.menu(...center(row(s, hello).frame), "Copy Link");
  expect(atHome.items).not.toContain("Back to Pinned URL");
  expect(atHome.items).not.toContain("Update Pinned URL");

  await hush.click(...center(row(s, hello).frame));
  s = await hush.waitFor("the pinned tab on Third", s => general(s).active === hello && s.page?.url === fixtures.url("/third") && !s.page.loading);
  await hush.open(fixtures.url("/second"));
  s = await hush.waitFor("away from Third again", s => pin(s).url === fixtures.url("/second") && !s.page.loading && row(s, hello).home !== null);
  await hush.click(...center(row(s, general(s).open[0].id).frame));
  s = await hush.waitFor("the open tab shown again", s => general(s).active !== hello && !s.page?.loading);
  await hush.click(...center(row(s, hello).home!));
  s = await hush.waitFor("shown at its pinned URL", s => general(s).active === hello && s.page?.url === fixtures.url("/third") && !s.page.loading && row(s, hello).home === null);
  expect(row(s, hello).slash).toBe(false);
});

test("a lifted tab wears the window's light or dark fill, and dragged onto another Space's button it lights the button up and moves there on release", async () => {
  await hush.newTab(fixtures.url("/third"));
  let s = await hush.waitFor("Third open in General", s => s.space === "general" && s.page?.title === "Third" && !s.page.loading);
  const tab = general(s).active;
  const over = center(s.sidebar.spaces.find((b: any) => b.id === "campus").frame);
  // A lifted row takes the sidebar's color as its own fill, and one of these two is never the Mac's own appearance.
  const from = center(row(s, tab).frame);
  const was = s.appearance;
  for (const name of ["light", "dark"]) {
    await hush.call("debug.appearance", { name });
    await hush.drag(from, [from[0] + 60, from[1]], { release: false });
    const lift: string = row(await hush.state(), tab).lift;
    expect([1, 3, 5].reduce((sum, i) => sum + parseInt(lift.slice(i, i + 2), 16), 0) / 765 > 0.5).toBe(name === "light");
    await hush.drag([from[0] + 60, from[1]], from, { press: false });
    s = await hush.waitFor("the row set down where it was", s => row(s, tab).lift === null && general(s).open.at(-1).id === tab);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: was } : {});
  await hush.drag(from, over, { release: false });
  s = await hush.state();
  expect(s.sidebar.spaces.filter((b: any) => b.drop).map((b: any) => b.id)).toEqual(["campus"]);
  expect(general(s).open.at(-1).id).toBe(tab);
  await hush.capture("space-drop");

  await hush.drag(over, [over[0] + 2, over[1]], { press: false });
  s = await hush.waitFor("Third shown in Campus", s => s.space === "campus" && s.tabs.campus.active === tab && s.page?.title === "Third");
  expect(ids(general(s).open)).not.toContain(tab);
  expect(s.sidebar.spaces.some((b: any) => b.drop)).toBe(false);
});

test("History > Recently Closed brings back a chosen closed tab with its history, and Cmd+T finds it with its icon", async () => {
  const campus = (s: any) => s.tabs.campus;
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("Second open in Campus", s => s.space === "campus" && s.page?.title === "Second" && !s.page.loading);
  const chosen = campus(s).active;
  await hush.open(fixtures.url("/late"));
  // The data: icon's fill is a % escape, so it draws red only when the href is read the way the page wrote it.
  s = await hush.waitFor("the late title and its red icon", s => campus(s).open.at(-1).title === "Late title" && near(campus(s).open.at(-1).iconColor, [238, 51, 51]) && s.toolbar.back.enabled);

  // AppKit fills History on Cmd keys but not on clicks, so the bar must fill it itself and Cmd+V's refill must keep its items.
  await hush.click(...center(row(s, chosen).close));
  s = await hush.waitFor("the tab below shown", s => !ids(campus(s).open).includes(chosen) && campus(s).active);
  // A mouse's Back button does nothing on a row, and its middle button closes the tab the way the X does.
  const other = campus(s).active;
  await hush.click(...center(row(s, other).frame), "back");
  await Bun.sleep(300);
  expect(ids(campus(await hush.state()).open)).toContain(other);
  await hush.click(...center(row(s, other).frame), "middle");
  s = await hush.waitFor("both closed", s => !ids(campus(s).open).includes(other));
  await hush.call("debug.clipboard", { text: "late" });
  await hush.click(...center(s.sidebar.newTab));
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.key("v", "cmd");
  s = await hush.waitFor("the closed tab's row", s => s.commandBar.text === "late" && s.commandBar.rows.length > 1);
  expect(s.commandBar.rows[1]).toMatchObject({ kind: "command", title: "Late title", detail: "Recently Closed", icon: "favicon" });
  expect(s.commandBar.rows.filter((r: any) => r.detail === "Recently Closed").length).toBe(1);
  await hush.capture("command-bar-closed-icon");
  await hush.key("down");
  await hush.key("return");
  s = await hush.waitFor("the chosen tab back", s => !s.commandBar.shown && campus(s).active === chosen && s.page?.title === "Late title");
  expect(campus(s).open.at(-1).id).toBe(chosen);
  s = await hush.waitFor("its history back", s => s.toolbar.back.enabled);

  await hush.key("t", "cmd", "shift");
  await hush.waitFor("the other tab back", s => campus(s).active === other && ids(campus(s).open).includes(chosen));
});

test("New Folder opens its name field, a dragged pinned tab drops inside, a closed folder hides it, Move to Folder pins the shown tab there, the menu's moves and opening or closing a folder glide the rows, and only a double-click on its name renames it", async () => {
  const campus = (s: any) => s.tabs.campus;
  const folderMotion = (s: any) => s.motion.filter((m: any) => m.view.startsWith("folder"));
  const moveMotion = (s: any) => s.motion.filter((m: any) => m.view.startsWith("move"));
  const glided = { view: "moveShift", kind: "glide", duration: 0.2, scale: null, reduced: false };
  // An open top folder's card starts 2 pt above its row and ends 4 pt under the last row inside, 4 pt out on each side.
  const card = (folder: any, last: any) => ({ x: folder.x - 2, y: folder.y - 2, w: folder.w + 4, h: last.y + last.h + 2 - (folder.y - 2) });
  let s = await hush.state();
  expect(s.sidebar.cards).toEqual([]);
  const b = campus(s).active;
  const a = ids(campus(s).open).findLast((id: string) => id !== b);
  await hush.call("debug.motion", { clear: true });
  await hush.menu(...center(row(s, a).frame), "Pin Tab");
  s = await hush.waitFor("a pinned", s => ids(campus(s).pinned).includes(a));
  expect(moveMotion(s)).toEqual([glided]);

  await hush.menu(...center(row(s, a).frame), "New Folder");
  s = await hush.waitFor("the folder's name field", s => s.sidebar.folders[0]?.renaming);
  expect(s.sidebar.folders[0]).toMatchObject({ title: "New Folder", depth: 0, open: true });
  await hush.type("Work");
  await hush.key("return");
  s = await hush.waitFor("Work named", s => campus(s).folders[0]?.name === "Work" && !s.sidebar.folders[0].renaming && s.responder.inPage);
  expect(campus(s).folders[0]).toMatchObject({ parent: null, collapsed: false, items: [] });
  expect(s.sidebar.folders[0].frame.y).toBeGreaterThan(row(s, a).frame.y);
  // An open folder with nothing in it still sits in a card, and its chevron points down right after its name.
  const empty = s.sidebar.folders[0];
  expect(s.sidebar.cards).toEqual([{ folder: campus(s).folders[0].id, color: null, frame: card(empty.frame, empty.frame), view: true, viewFrame: card(empty.frame, empty.frame) }]);
  expect(empty.chevron).toBe("down");
  expect(empty.chevronFrame.x).toBeGreaterThanOrEqual(empty.nameFrame.x + empty.nameFrame.w);
  expect(empty.chevronFrame.x).toBeLessThan(empty.nameFrame.x + empty.nameFrame.w + 8);

  // Without the dragged row the folder rises into its slot, so the row's own spot is the folder's middle.
  const from = center(row(s, a).frame);
  const over: [number, number] = [from[0] + 10, from[1]];
  await hush.drag(from, over, { release: false });
  s = await hush.waitFor("the folder lit", s => s.sidebar.folders[0].target);
  await hush.capture("folder-drop");
  await hush.drag(over, [over[0] + 2, over[1]], { press: false });
  s = await hush.waitFor("a in Work", s => campus(s).folders[0].items[0] === a && !s.sidebar.folders[0].target);
  await Bun.sleep(300);
  s = await hush.state();
  const folder = s.sidebar.folders[0].frame;
  expect(row(s, a).frame).toMatchObject({ x: folder.x + 14, y: folder.y + folder.h + 4, w: folder.w - 14 });
  // The card grows to hold the tab, and the divider under the pinned tabs keeps clear of it.
  expect(s.sidebar.cards.map((c: any) => c.frame)).toEqual([card(folder, row(s, a).frame)]);
  expect(s.sidebar.cards[0].viewFrame).toEqual(s.sidebar.cards[0].frame);
  expect(s.sidebar.newTab.y).toBeGreaterThan(s.sidebar.cards[0].frame.y + s.sidebar.cards[0].frame.h);

  // Only the shown tab's row is raised.
  expect(campus(s).active).toBe(a);
  expect(s.sidebar.rows.filter((r: any) => r.raised).map((r: any) => r.id)).toEqual([a]);
  await hush.click(...center(row(s, b).frame));
  s = await hush.waitFor("b shown", s => campus(s).active === b);
  expect(s.sidebar.rows.filter((r: any) => r.raised).map((r: any) => r.id)).toEqual([b]);
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(folder));
  s = await hush.waitFor("Work closed", s => campus(s).folders[0].collapsed && !s.sidebar.rows.some((r: any) => r.id === a));
  expect(s.sidebar.folders[0].open).toBe(false);
  expect(folderMotion(s)).toEqual([{ view: "folderShift", kind: "glide", duration: 0.15, scale: null, reduced: false }]);
  // A closed folder has no card, its chevron points right, and its row stays where it was.
  expect(s.sidebar.cards).toEqual([]);
  expect(s.sidebar.cardViews).toBe(0);
  expect(s.sidebar.folders[0].chevron).toBe("right");
  expect(s.sidebar.folders[0].frame).toEqual(folder);

  await hush.call("debug.motion", { clear: true });
  await hush.menu(...center(row(s, b).frame), "Move to Folder > Work");
  s = await hush.waitFor("b in Work", s => campus(s).folders[0].items.length === 2);
  expect(moveMotion(s)).toEqual([glided]);
  expect(campus(s).folders[0].items).toEqual([a, b]);
  expect(ids(campus(s).open)).not.toContain(b);
  const moved = campus(s).pinned.find((t: any) => t.id === b);
  expect(moved.home).toBe(moved.url);
  expect(row(s, b).frame.x).toBe(s.sidebar.folders[0].frame.x + 14);
  expect(s.sidebar.rows.some((r: any) => r.id === a)).toBe(false);
  // A closed folder that still shows its shown tab gets no card.
  expect(s.sidebar.cards).toEqual([]);
  await hush.capture("folder-closed");

  const shut = s.sidebar.folders[0];
  expect(shut.nameFrame.x + shut.nameFrame.w).toBeLessThan(shut.frame.x + shut.frame.w - 40);
  const past = { x: shut.frame.x + shut.frame.w - 20, y: shut.frame.y + shut.frame.h / 2 };
  const shifts = (s: any) => folderMotion(s).filter((m: any) => m.view === "folderShift").length;
  await hush.call("debug.motion", { clear: true });
  // Sent in one call, the second click can land before the first glide draws a frame and then has no row to glide, so each click gets its own call.
  await hush.call("debug.click", past);
  s = await hush.waitFor("the first click past the name opens Work", s => !campus(s).folders[0].collapsed && shifts(s) === 1);
  await hush.call("debug.click", { ...past, count: 2, from: 2 });
  s = await hush.waitFor("the second click of a double-click past the name closes Work", s => campus(s).folders[0].collapsed && shifts(s) === 2);
  expect(s.sidebar.folders[0].renaming).toBe(false);
  await hush.click(...center(shut.nameFrame), "left", 2);
  s = await hush.waitFor("the folder's field from a double-click on its name", s => s.sidebar.folders[0].renaming);
  expect(campus(s).folders[0].collapsed).toBe(true);
  await hush.type("Docs");
  await hush.key("return");
  s = await hush.waitFor("Docs named", s => campus(s).folders[0].name === "Docs" && s.sidebar.folders[0].title === "Docs");

  // b is the shown tab, so it stayed in view while Docs was closed and glides under a instead of fading in.
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.sidebar.folders[0].frame));
  s = await hush.waitFor("Docs open", s => !campus(s).folders[0].collapsed && s.sidebar.rows.some((r: any) => r.id === a));
  const docs = s.sidebar.folders[0].frame;
  expect(row(s, a).frame.y).toBe(docs.y + docs.h + 4);
  expect(row(s, a).frame.h).toBe(36);
  expect(row(s, b).frame.y).toBe(row(s, a).frame.y + row(s, a).frame.h + 4);
  // The card fades in with the folder's tabs while the rows under it glide down.
  expect(folderMotion(s)).toEqual([
    { view: "folderItem", kind: "enter", duration: 0.15, scale: null, reduced: false },
    { view: "folderCard", kind: "enter", duration: 0.15, scale: null, reduced: false },
    { view: "folderShift", kind: "glide", duration: 0.2, scale: null, reduced: false },
  ]);
  expect(s.sidebar.cards.map((c: any) => c.frame)).toEqual([card(docs, row(s, b).frame)]);
  expect(s.sidebar.folders[0].chevron).toBe("down");
  await hush.capture("folder-open");

  // The card pushes the divider down 6 pt, so a drop 3 pt short of the divider's end still pins, after the folder and outside its card.
  const c = ids(campus(s).open).at(-1);
  await hush.drag(center(row(s, c).frame), [center(row(s, c).frame)[0], center(s.sidebar.clear)[1] + 6]);
  s = await hush.waitFor("c pinned after Docs", s => ids(campus(s).pinned).at(-1) === c);
  expect(campus(s).folders[0].items).toEqual([a, b]);
  await Bun.sleep(300);
  s = await hush.state();
  const held1 = s.sidebar.cards[0].frame;
  expect(held1).toEqual(card(s.sidebar.folders[0].frame, row(s, b).frame));
  expect(row(s, c).frame).toMatchObject({ x: s.sidebar.folders[0].frame.x, y: held1.y + held1.h + 6 });
  await hush.menu(...center(row(s, c).frame), "Unpin Tab");
  s = await hush.waitFor("c open again", s => ids(campus(s).open)[0] === c);
  // The drag showed c, so b goes back on the card for the steps below.
  await hush.click(...center(row(s, b).frame));
  s = await hush.waitFor("b shown again", s => campus(s).active === b && s.page !== null && !s.page.loading);

  // A pinned tab stays when its page closes, so its button is a minus while it has a page and an x once it has none.
  const held = (s: any) => campus(s).pinned.find((t: any) => t.id === a);
  const long = "A pinned tab with a name far too long to fit in one toast at the bottom of the page card, however wide the window is. ".repeat(2).trim();
  await hush.menu(...center(row(s, a).frame), "Rename Tab");
  await hush.waitFor("a's name field", s => row(s, a).renaming);
  await hush.type(long);
  await hush.key("return");
  await hush.waitFor("a named", s => held(s).name === long && !row(s, a).renaming);
  await hush.hover(...center(row(s, a).frame));
  s = await hush.waitFor("a's minus", s => row(s, a).closeShown);
  expect(held(s).loaded).toBe(true);
  expect(row(s, a)).toMatchObject({ closeSymbol: "minus", closeTip: "Close Tab" });
  expect(row(s, b).closeSymbol).toBe("minus");
  const button = row(s, a).close;
  await hush.capture("pinned-minus");
  await hush.click(...center(button));
  s = await hush.waitFor("a closed and still pinned", s => !held(s).loaded && row(s, a).closeSymbol === "xmark");
  expect(row(s, a)).toMatchObject({ closeTip: "Remove Tab", close: button, closeShown: true });
  // A double-click on the minus lands its second click on the x, and neither that click nor a middle click removes the tab.
  await hush.call("debug.click", { x: center(button)[0], y: center(button)[1], count: 2, from: 2 });
  await hush.click(...center(row(s, a).frame), "middle");
  await Bun.sleep(300);
  s = await hush.state();
  expect(campus(s).folders[0].items).toEqual([a, b]);
  expect(s.toast.text.startsWith("Removed")).toBe(false);
  await hush.capture("pinned-x");

  await hush.click(...center(button));
  s = await hush.waitFor("a removed by its x", s => !ids(campus(s).pinned).includes(a) && s.toast.shown);
  expect(campus(s).folders[0].items).toEqual([b]);
  expect(campus(s).active).toBe(b);
  expect(s.toast).toMatchObject({ text: `Removed ${long}`, action: "Undo" });
  expect(s.toast.frame.x).toBeGreaterThanOrEqual(s.sidebar.card.x + 16);
  expect(s.toast.frame.x + s.toast.frame.w).toBeLessThanOrEqual(s.sidebar.card.x + s.sidebar.card.w - 16);
  expect(s.toast.button.x + s.toast.button.w).toBeLessThanOrEqual(s.toast.frame.x + s.toast.frame.w);
  expect(s.toast.frame.w).toBe(s.sidebar.card.w - 32);
  expect(s.toast.icon).toBe("minus.circle");
  expect(s.toast.frame.y).toBe(s.sidebar.card.y + 12);
  await hush.capture("pinned-removed");
  // The find bar opens at the top right, where this wide toast is, so the toast steps under it at once and stays there.
  await hush.key("f", "cmd");
  s = await hush.waitFor("the toast under the find bar", s => s.find.shown && s.toast.frame.y === s.find.frame.y + s.find.frame.h + 8);
  await hush.capture("pinned-removed-find");
  await hush.key("escape");
  const under = s.toast.frame.y;
  s = await hush.waitFor("the find bar closed", s => !s.find.shown);
  expect(s.toast).toMatchObject({ shown: true, action: "Undo" });
  expect(s.toast.frame.y).toBe(under);
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("a back in its folder", s => campus(s).folders[0].items.join() === [a, b].join() && !s.toast.shown);
  expect(held(s)).toMatchObject({ name: long, loaded: false });
  expect(campus(s).active).toBe(b);
  expect(row(s, a).closeSymbol).toBe("xmark");

  // The menu removes it too, and Cmd+Shift+T puts it back in its folder and shows it.
  const gone = await hush.menu(...center(row(s, a).frame), "Remove Tab");
  expect(gone.items).not.toContain("Close Tab");
  await hush.waitFor("a removed from its menu", s => !ids(campus(s).pinned).includes(a));
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("a back and shown", s => campus(s).active === a && campus(s).folders[0].items.join() === [a, b].join() && s.page !== null && !s.page.loading);
  expect(row(s, a).closeSymbol).toBe("minus");
  await hush.menu(...center(row(s, a).frame), "Rename Tab");
  await hush.waitFor("a's name field again", s => row(s, a).renaming);
  await hush.key("delete");
  await hush.key("return");
  await hush.waitFor("a's own title back", s => !held(s).name && !row(s, a).renaming);
  await hush.click(...center(row(s, b).frame));
  s = await hush.waitFor("b shown again", s => campus(s).active === b && s.page !== null && !s.page.loading);

  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.click(...center(docs));
  s = await hush.waitFor("Docs closed again", s => campus(s).folders[0].collapsed && !s.sidebar.rows.some((r: any) => r.id === a));
  expect(folderMotion(s)).toEqual([{ view: "folderShift", kind: "glide", duration: null, scale: null, reduced: true }]);
  await hush.call("debug.motion", { reduced: false });

  // A folder moves to another Space whole, and the window follows because the shown tab is inside.
  const menu = await hush.menu(...center(s.sidebar.folders[0].frame), "New Subfolder");
  const folderItems = ["Color", "Change Icon…", "", "New Tab in Folder", "New Subfolder", "", "Rename Folder", "Chat With Folder", "Copy All Links", "Move to Space", "", "Separate Tabs", "Delete Folder"];
  expect(menu.items).toEqual(folderItems);
  expect(menu.dim).toEqual([]);
  await hush.waitFor("the subfolder's name field", s => s.sidebar.folders[1]?.renaming);
  await hush.type("Sub");
  await hush.key("return");
  s = await hush.waitFor("Sub named", s => campus(s).folders[1]?.name === "Sub" && !s.sidebar.folders[1].renaming && s.responder.inPage);
  const [work, sub] = campus(s).folders.map((f: any) => f.id);
  // A subfolder shares its top folder's card, which grew to hold it over the glide's 0.2 s.
  expect(s.sidebar.cards.map((c: any) => [c.folder, c.frame])).toEqual([[work, card(s.sidebar.folders[0].frame, s.sidebar.folders[1].frame)]]);
  expect(s.sidebar.folders.map((f: any) => f.chevron)).toEqual(["down", "down"]);
  const whole = [{ id: work, name: "Docs", collapsed: false, parent: null, items: [a, b, sub] },
    { id: sub, name: "Sub", collapsed: false, parent: work, items: [] }];
  expect(campus(s).folders).toEqual(whole);

  // A folder's menu colors it from the Space palette: its icon draws in the color and its card takes it.
  // A subfolder has no card, so only its icon shows its color.
  const palette = ["Blue", "Purple", "Pink", "Red", "Orange", "Yellow", "Green", "Teal", "Gray", "Black"];
  const looks = (s: any) => s.sidebar.folders.map((f: any) => [f.color, f.icon]);
  expect(looks(s)).toEqual([[null, null], [null, null]]);
  expect(s.sidebar.cards.map((c: any) => c.color)).toEqual([null]);
  expect(await hush.menu(...center(s.sidebar.folders[0].frame), "Color > Teal")).toEqual({ items: palette, checked: [] });
  s = await hush.waitFor("Docs in teal", s => s.sidebar.folders[0].color === "Teal" && s.sidebar.cards[0].color === "Teal");
  await hush.menu(...center(s.sidebar.folders[1].frame), "Color > Red");
  s = await hush.waitFor("Sub in red", s => s.sidebar.folders[1].color === "Red");
  expect(looks(s)).toEqual([["Teal", null], ["Red", null]]);
  expect(s.sidebar.cards.map((c: any) => c.color)).toEqual(["Teal"]);
  expect(campus(s).folders).toEqual(whole);
  const swatches = await hush.menuShot(...center(s.sidebar.folders[0].frame), "Color", "folder-colors");
  expect(swatches.swatches.map((w: any) => [w.name, w.picked])).toEqual(palette.map(name => [name, name === "Teal"]));
  // Remove Color shows only for a folder that has one, and a second pick colors the folder again.
  const colored = await hush.menu(...center(s.sidebar.folders[1].frame), "Remove Color");
  expect(colored.items).toEqual(["Color", "Remove Color", ...folderItems.slice(1)]);
  s = await hush.waitFor("Sub plain again", s => s.sidebar.folders[1].color === null);
  expect((await hush.menu(...center(s.sidebar.folders[1].frame), "Color > Red")).checked).toEqual([]);
  s = await hush.waitFor("Sub in red again", s => s.sidebar.folders[1].color === "Red");

  // Change Icon… asks in the dialog a Space's icon uses, and one of Hush's icons draws in its filled form.
  const askIcon = async () => {
    await hush.menu(...center((await hush.state()).sidebar.folders[0].frame), "Change Icon…");
    return hush.waitFor("the folder's icon dialog", s => s.ask?.title === "Icon for Docs" && s.ask.focused);
  };
  let asked = await askIcon();
  expect(asked.ask.message).toEndWith("an empty field brings back the folder icon.");
  expect(asked.ask).toMatchObject({ text: "", destructive: false });
  expect(asked.ask.icons).toMatchObject({ picked: null, highlighted: null });
  await hush.click(...center(asked.ask.icons.tiles.find((t: any) => t.id === "book").frame));
  s = await hush.waitFor("Docs with a book", s => !s.ask && s.sidebar.folders[0].icon === "book.fill");
  expect(looks(s)).toEqual([["Teal", "book.fill"], ["Red", null]]);
  // An emoji keeps its own colors, and the folder keeps its color for its card.
  asked = await askIcon();
  expect(asked.ask).toMatchObject({ text: "book" });
  expect(asked.ask.icons.picked).toBe("book");
  await hush.type("📚");
  await hush.key("return");
  s = await hush.waitFor("Docs with an emoji", s => !s.ask && s.sidebar.folders[0].icon === "📚");
  expect(s.sidebar.cards.map((c: any) => c.color)).toEqual(["Teal"]);
  await hush.capture("folder-emoji");
  // Use Folder Icon shows only for a folder with an icon, and an empty field in the dialog does the same.
  const iconed = await hush.menu(...center(s.sidebar.folders[0].frame), "Use Folder Icon");
  expect(iconed.items).toEqual(["Color", "Remove Color", "Change Icon…", "Use Folder Icon", ...folderItems.slice(2)]);
  s = await hush.waitFor("the plain folder icon", s => s.sidebar.folders[0].icon === null);
  asked = await askIcon();
  await hush.type("Book");
  await hush.key("return");
  s = await hush.waitFor("the book again", s => !s.ask && s.sidebar.folders[0].icon === "book.fill");
  for (const look of ["dark", "light"]) {
    await hush.call("debug.appearance", { name: look });
    await hush.capture(`folder-color-${look}`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  expect(campus(s).folders).toEqual(whole);

  const sent = await hush.menu(...center(s.sidebar.folders[0].frame), "Move to Space > Office");
  expect(sent.items).toEqual(["General", "Office", "Personal"]);
  s = await hush.waitFor("Docs shown in Office", s => s.space === "office" && s.tabs.office.active === b && s.page !== null && !s.page.loading);
  expect(s.toast).toMatchObject({ shown: true, text: "Moved Docs to Office" });
  expect(s.tabs.office.folders).toEqual(whole);
  // The folder's color and icon go to the other Space with it.
  expect(looks(s)).toEqual([["Teal", "book.fill"], ["Red", null]]);
  expect(s.sidebar.cards.map((c: any) => c.color)).toEqual(["Teal"]);
  expect(ids(s.tabs.office.pinned).slice(-2)).toEqual([a, b]);
  expect(campus(s).folders).toEqual([]);
  expect(ids(campus(s).pinned)).not.toContain(a);
  expect(ids(campus(s).open)).toContain(campus(s).active);
  expect(s.sidebar.folders.map((f: any) => f.title)).toEqual(["Docs", "Sub"]);
  await hush.capture("folder-moved");

  // A folder dragged onto a Space's button moves the same way.
  const lifted = center(s.sidebar.folders[0].frame);
  const home = center(s.sidebar.spaces.find((x: any) => x.id === "campus").frame);
  await hush.drag(lifted, home, { release: false });
  s = await hush.waitFor("Campus's button lit for the folder", s => s.sidebar.spaces.filter((x: any) => x.drop).map((x: any) => x.id).join() === "campus");
  await hush.drag(home, [home[0] + 2, home[1]], { press: false });
  s = await hush.waitFor("Docs back in Campus", s => s.space === "campus" && campus(s).active === b && s.page !== null && !s.page.loading);
  expect(campus(s).folders).toEqual(whole);
  expect(s.tabs.office.folders).toEqual([]);
  expect(ids(s.tabs.office.pinned)).not.toContain(b);
  expect(s.sidebar.spaces.some((x: any) => x.drop)).toBe(false);

  // A folder with no tab dims what needs one, and a dim item does nothing.
  const emptyMenu = await hush.menu(...center(s.sidebar.folders[1].frame), "Separate Tabs");
  expect(emptyMenu.items).toEqual(["Color", "Remove Color", ...folderItems.slice(1)]);
  expect(emptyMenu.dim).toEqual(["Chat With Folder", "Copy All Links", "Separate Tabs"]);
  await hush.menu(...center(s.sidebar.folders[1].frame), "Copy All Links");
  // Copy All Links takes the subfolders' tabs too, in list order.
  await hush.menu(...center(s.sidebar.folders[0].frame), "Copy All Links");
  s = await hush.waitFor("the folder's links copied", s => s.toast.shown && s.toast.text === "Copied 2 links");
  expect(s.clipboard).toBe([a, b].map(id => campus(s).pinned.find((t: any) => t.id === id).url).join("\n"));
  expect(campus(s).folders).toEqual(whole);

  // New Tab in Folder's bar lists pages only, and Return pins the page at the folder's end on the address its first load ends on.
  await hush.menu(...center(s.sidebar.folders[1].frame), "New Tab in Folder");
  s = await hush.waitFor("the folder's bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.placeholder === "New Tab in Sub");
  expect(s.commandBar.rows).toEqual([]);
  await hush.capture("folder-bar");
  const hop = fixtures.url("/redirect?to=/find");
  await hush.type(fixtures.url("/third"));
  s = await hush.waitFor("the bar's answer", s => s.commandBar.answered === fixtures.url("/third"));
  expect(s.commandBar.rows.map((r: any) => r.kind).filter((k: string) => !["url", "search", "history"].includes(k))).toEqual([]);
  await hush.key("return", "cmd");
  s = await hush.waitFor("the split refused", s => s.toast.shown && s.toast.text === "This bar opens a tab in a folder");
  expect(s.commandBar.shown).toBe(true);
  expect(campus(s).splits).toEqual([]);
  // Cmd+T closes the folder's bar and keeps none of its text, so the next Cmd+T opens the plain bar empty.
  await hush.key("t", "cmd");
  await hush.waitFor("the folder's bar closed", s => !s.commandBar.shown);
  await hush.key("t", "cmd");
  s = await hush.waitFor("the plain bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.rows.length > 0);
  expect(s.commandBar).toMatchObject({ text: "", placeholder: "Search or enter address" });
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar.shown);
  await hush.menu(...center(s.sidebar.folders[1].frame), "New Tab in Folder");
  await hush.waitFor("the folder's bar again", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.placeholder === "New Tab in Sub" && s.commandBar.text === "");
  await hush.type(hop);
  await hush.waitFor("the typed hop", s => s.commandBar.rows[0]?.target.url === hop);
  await hush.key("return");
  s = await hush.waitFor("Find pinned in Sub", s => !s.commandBar.shown && s.page?.title === "Find" && !s.page.loading
    && campus(s).pinned.find((t: any) => t.id === campus(s).active)?.home === fixtures.url("/find"));
  const found = campus(s).active;
  const filled = [{ ...whole[0] }, { ...whole[1], items: [found] }];
  expect(campus(s).folders).toEqual(filled);
  s = await hush.waitFor("no slash on the pinned row", s => !row(s, found).slash);

  // Separate Tabs takes the folder away and leaves its tab where the folder was, and Undo wraps it again.
  await hush.call("debug.motion", { clear: true });
  await hush.menu(...center(s.sidebar.folders[1].frame), "Separate Tabs");
  s = await hush.waitFor("Sub separated", s => campus(s).folders.length === 1 && s.toast.shown && s.toast.text === "Separated 1 tab from Sub");
  expect(campus(s).folders).toEqual([{ ...whole[0], items: [a, b, found] }]);
  expect(campus(s).active).toBe(found);
  expect(s.toast.icon).toBe("arrow.right.circle");
  expect(moveMotion(s)).toEqual([glided]);
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("Sub gathered", s => campus(s).folders.length === 2 && !s.toast.shown);
  expect(campus(s).folders).toEqual(filled);
  expect(looks(s)).toEqual([["Teal", "book.fill"], ["Red", null]]);

  // Delete Folder closes what the folder holds, the tab used last shows, and the closed tab joins Recently Closed.
  const closedFind = (s: any) => s.commandBar.rows.filter((r: any) => r.detail === "Recently Closed" && r.title === "Find").length;
  await hush.menu(...center(s.sidebar.folders[1].frame), "Delete Folder");
  s = await hush.waitFor("Sub deleted", s => campus(s).folders.length === 1 && campus(s).active === b && s.page !== null && !s.page.loading
    && s.toast.shown && s.toast.text === "Deleted Sub and 1 tab");
  expect(campus(s).folders).toEqual([{ ...whole[0], items: [a, b] }]);
  expect(ids(campus(s).pinned)).not.toContain(found);
  expect(s.toast.icon).toBe("minus.circle");
  const undoDelete = s.toast.button;
  await hush.key("t", "cmd");
  s = await hush.waitFor("the closed tab's row", s => s.commandBar.shown && closedFind(s) === 1);
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar.shown);
  // Undo brings the folder back whole with the shown tab shown again, and its tab leaves Recently Closed.
  await hush.click(...center(undoDelete));
  s = await hush.waitFor("Sub back", s => campus(s).folders.length === 2 && campus(s).active === found && s.page?.title === "Find" && !s.page.loading);
  expect(campus(s).folders).toEqual(filled);
  expect(campus(s).pinned.find((t: any) => t.id === found)).toMatchObject({ url: fixtures.url("/find"), home: fixtures.url("/find") });
  expect(looks(s)).toEqual([["Teal", "book.fill"], ["Red", null]]);
  await hush.key("t", "cmd");
  s = await hush.waitFor("the plain bar again", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.rows.length > 0);
  expect(closedFind(s)).toBe(0);
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar.shown);
  await hush.menu(...center(s.sidebar.folders[1].frame), "Delete Folder");
  s = await hush.waitFor("Sub gone", s => campus(s).folders.length === 1 && campus(s).active === b && s.page !== null && !s.page.loading);
  await hush.capture("folder-deleted");
  await hush.click(...center(s.sidebar.folders[0].frame));
  await hush.waitFor("Docs closed once more", s => campus(s).folders[0].collapsed);

  // A tab in a folder wears the folder's name on its tile, another Space's tab wears that Space's name,
  // and a tab with no page shows its icon and site where the others show a picture.
  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  s = await hush.waitFor("the strip", s => s.switcher?.shown && s.switcher.pictures.filter(Boolean).length === 4 && s.thumbnailAsks === 0);
  expect(s.switcher.ids.slice(0, 2)).toEqual([b, a]);
  expect(campus(s).pinned.find((t: any) => t.id === a).loaded).toBe(false);
  expect(s.switcher).toMatchObject({ folders: ["Docs", "Docs", null, null, null], spaces: [null, null, null, "General", "General"],
    hosts: [null, "127.0.0.1", null, null, null], pictures: [true, false, true, true, true] });
  expect(s.switcher.frame.w).toBe(844);
  await hush.capture("switcher-folder");
  // One of these two is never the Mac's own appearance, and the strip takes the window's.
  const wore = s.appearance;
  await hush.call("debug.appearance", { name: wore === "dark" ? "light" : "dark" });
  await hush.capture("switcher-folder-other");
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: wore } : {});
  await hush.key("escape", "ctrl");
  await hush.waitFor("the strip gone", s => s.switcher === null);
  await hush.flags();

  // The window's narrowest has no room for five full tiles, so they shrink together and the strip stays inside the window.
  const full = s.window.frame;
  await hush.call("debug.windowSize", { width: 640, height: full.h });
  await hush.waitFor("the narrowest window", s => s.window.frame.w === 640);
  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  // A picture can land after the strip shows, and the one tile with no pill shows its host until then.
  s = await hush.waitFor("the narrow strip", s => s.switcher?.shown && s.switcher.pictures.filter(Boolean).length === 4 && s.thumbnailAsks === 0);
  expect(s.switcher.frame).toMatchObject({ x: 20, w: 604 });
  expect(s.switcher.rows.map((r: any) => r.w)).toEqual([116, 116, 116, 116, 116]);
  expect(s.switcher.thumbs.map((t: any) => [t.w, t.h])).toEqual([[96, 64], [96, 64], [96, 64], [96, 64], [96, 64]]);
  // Under its pill the shrunk plain tile has room for the icon alone.
  expect(s.switcher.hosts).toEqual([null, null, null, null, null]);
  await hush.capture("switcher-narrow");
  await hush.key("escape", "ctrl");
  await hush.waitFor("the narrow strip gone", s => s.switcher === null);
  await hush.flags();
  await hush.call("debug.windowSize", { width: full.w, height: full.h });
  await hush.waitFor("the window's first size", s => s.window.frame.w === full.w);
});

test("Add to Favorites turns a tab into a tile above the Space's name that shows it, Cmd+W drops only its page, Remove from Favorites pins it first, and each move glides the rows while the new tile or row fades in", async () => {
  const campus = (s: any) => s.tabs.campus;
  const moveMotion = (s: any) => s.motion.filter((m: any) => m.view.startsWith("move"));
  const moved = (reduced: boolean) => [
    { view: "moveItem", kind: "enter", duration: reduced ? 0.1 : 0.15, scale: null, reduced },
    { view: "moveShift", kind: "glide", duration: reduced ? null : 0.2, scale: null, reduced },
  ];
  await hush.newTab(fixtures.url("/third?fav"));
  let s = await hush.waitFor("the fav tab shown", s => campus(s).open.some((t: any) => t.id === campus(s).active && t.url.endsWith("?fav") && t.title === "Third"));
  const f = campus(s).active;
  await hush.call("debug.motion", { clear: true });
  await hush.menu(...center(row(s, f).frame), "Add to Favorites");
  s = await hush.waitFor("f a tile", s => ids(campus(s).favorites).includes(f) && s.sidebar.favorites.length === 1);
  expect(moveMotion(s)).toEqual(moved(false));
  expect(s.sidebar.rows.some((r: any) => r.id === f)).toBe(false);
  expect(ids(campus(s).pinned)).not.toContain(f);
  expect(ids(campus(s).open)).not.toContain(f);
  expect(campus(s).favorites[0].home).toBe(campus(s).favorites[0].url);
  const tile = s.sidebar.favorites[0];
  expect(tile).toMatchObject({ id: f, title: "Third", active: true });
  expect(tile.frame.y + tile.frame.h).toBeLessThanOrEqual(s.sidebar.spaceTitle.frame.y);
  await hush.capture("favorite");
  // The shown tab inside the closed folder from the last test hides once it isn't shown, so step to a row that stays.
  const before = s.sidebar.rows.find((r: any) => r.id !== f && campus(s).open.some((t: any) => t.id === r.id))?.id ?? s.sidebar.rows[0].id;

  await hush.click(...center(row(s, before).frame));
  s = await hush.waitFor("the old tab shown", s => campus(s).active === before && !s.sidebar.favorites[0].active);
  await hush.click(...center(tile.frame));
  s = await hush.waitFor("the tile shows f", s => campus(s).active === f && s.sidebar.favorites[0].active);
  await hush.click(...center(row(s, before).frame));
  await hush.waitFor("the old tab again", s => campus(s).active === before);
  await hush.key("1", "cmd");
  s = await hush.waitFor("Cmd+1 shows the favorite", s => campus(s).active === f);

  await hush.key("w", "cmd");
  s = await hush.waitFor("f's page dropped", s => campus(s).favorites[0]?.loaded === false);
  expect(ids(campus(s).favorites)).toEqual([f]);
  expect(s.sidebar.favorites.length).toBe(1);

  await hush.call("debug.motion", { clear: true });
  await hush.menu(...center(s.sidebar.favorites[0].frame), "Remove from Favorites");
  s = await hush.waitFor("f pinned first", s => campus(s).favorites.length === 0 && campus(s).pinned[0]?.id === f);
  expect(moveMotion(s)).toEqual(moved(false));
  const items = await hush.menu(...center(row(s, f).frame), "Add to Favorites");
  expect(items.items).toContain("Unpin Tab");
  s = await hush.waitFor("f a tile again", s => ids(campus(s).favorites).includes(f));
  // A move during the last move's glide starts where the rows are drawn, which can be their end, so it waits the glide out.
  await Bun.sleep(300);
  await hush.call("debug.motion", { reduced: true, clear: true });
  const menu = await hush.menu(...center(s.sidebar.favorites[0].frame), "Remove from Favorites");
  expect(menu.items).not.toContain("Rename Tab");
  expect(menu.items).not.toContain("Unpin Tab");
  expect(menu.items).not.toContain("Open in Split View");
  s = await hush.waitFor("f pinned first again", s => campus(s).favorites.length === 0 && campus(s).pinned[0]?.id === f);
  await hush.call("debug.motion", { reduced: false });
  expect(moveMotion(s)).toEqual(moved(true));
  expect(s.sidebar.favorites).toEqual([]);
  expect(row(s, f)).toBeTruthy();
  expect(row(s, f).frame.y).toBeGreaterThan(s.sidebar.spaceTitle.frame.y);
});

test("a favorite's tile shows in every Space and opens in place on its own Space's profile, a row or Cmd+W gives the card back, the tiles keep one order across Spaces, Move to Space keeps a tile's place, a link out of it opens in its own Space, and Remove from Favorites pins it back home", async () => {
  const campus = (s: any) => s.tabs.campus;
  const space = (s: any, id: string) => center(s.sidebar.spaces.find((b: any) => b.id === id).frame);
  const tiles = (s: any) => s.sidebar.favorites.map((t: any) => [t.id, t.home]);
  const count = (s: any) => general(s).pinned.length + general(s).open.length;
  let s = await hush.state();
  const f = campus(s).pinned[0].id;
  await hush.menu(...center(row(s, f).frame), "Add to Favorites");
  s = await hush.waitFor("f a tile in Campus", s => ids(campus(s).favorites).join() === f && s.sidebar.favorites.length === 1);
  expect(tiles(s)).toEqual([[f, "campus"]]);

  // The favorites belong to the window, so a Space switch leaves them out of the leaving list's picture and holds them still while the lists slide.
  const heldTile = s.sidebar.favorites[0].frame;
  const picture = await hush.call("debug.picture", { path: join(hush.dir, "favorites-picture.png") });
  expect(picture.height).toBe(s.sidebar.viewport.h - s.sidebar.band.frame.h);
  await hush.call("debug.motion", { clear: true });
  await hush.click(...space(s, "general"));
  s = await hush.waitFor("General with Campus's tile", s => s.space === "general" && s.sidebar.spaceTitle.text === "General" && s.sidebar.favorites.length === 1 && !s.page?.loading);
  expect(s.motion.filter((m: any) => m.view === "spaceList").map((m: any) => [m.kind, m.offset / s.sidebar.viewport.w])).toEqual([["page", -1], ["hold", 1]]);
  // The sidebar's color blend cross-fades its strips, and a tile inside one would dip with it, so none holds a view.
  expect(s.motion.filter((m: any) => m.view === "backdrop").map((m: any) => [m.kind, m.duration, m.count])).toEqual([["blend", 0.3, 0]]);
  expect([...new Set(s.motion.map((m: any) => m.view))].sort()).toEqual(["backdrop", "spaceList", "tint"]);
  expect(s.sidebar.favorites[0].frame).toEqual(heldTile);
  expect(s.sidebar.favorites[0]).toMatchObject({ id: f, home: "campus", title: "Third", active: false });
  expect(s.guest).toBeNull();
  const own = general(s).active;
  const rows = ids(s.sidebar.rows);
  const tint = s.tint;
  expect(s.panes.map((p: any) => p.tab)).toEqual([own]);

  await hush.click(...center(s.sidebar.favorites[0].frame));
  s = await hush.waitFor("the favorite shown in General", s => s.guest?.tab === f && s.page?.url === fixtures.url("/third?fav") && !s.page.loading);
  expect(s.guest).toEqual({ space: "campus", tab: f });
  expect(s.space).toBe("general");
  expect(s.tint).toBe(tint);
  expect(s.sidebar.spaceTitle.text).toBe("General");
  expect(s.sidebar.favorites[0].active).toBe(true);
  expect(s.sidebar.rows.filter((r: any) => r.active)).toEqual([]);
  expect(ids(s.sidebar.rows)).toEqual(rows);
  expect(general(s).active).toBe(own);
  expect(s.panes.map((p: any) => p.tab)).toEqual([f]);
  expect(campus(s).favorites[0].loaded).toBe(true);
  await hush.capture("favorite-in-another-space");

  await hush.click(...center(row(s, own).frame));
  s = await hush.waitFor("General's own tab back", s => s.guest === null && s.panes[0]?.tab === own && !s.sidebar.favorites[0].active);
  expect(row(s, own).active).toBe(true);
  await hush.key("1", "cmd");
  s = await hush.waitFor("Cmd+1 shows the tile", s => s.guest?.tab === f && s.sidebar.favorites[0].active);
  await hush.key("tab", "ctrl");
  await hush.key("tab", "ctrl");
  s = await hush.waitFor("the list", s => s.switcher?.shown);
  expect(s.switcher.ids.slice(0, 2)).toEqual([f, own]);
  expect(s.switcher.spaces.slice(0, 2)).toEqual([null, null]);
  await hush.key("escape", "ctrl");
  await hush.waitFor("the list gone", s => s.switcher === null);
  await hush.flags();

  const before = count(s);
  await hush.key("w", "cmd");
  s = await hush.waitFor("the favorite's page dropped", s => s.guest === null && campus(s).favorites[0].loaded === false && s.panes[0]?.tab === own && !s.sidebar.favorites[0].active);
  expect(count(s)).toBe(before);
  expect(general(s).active).toBe(own);
  expect(tiles(s)).toEqual([[f, "campus"]]);

  await hush.newTab(fixtures.url("/popup?h"));
  s = await hush.waitFor("h shown", s => general(s).open.some((t: any) => t.id === general(s).active && t.url.endsWith("?h") && t.title === "Popup"));
  const h = general(s).active;
  await hush.menu(...center(row(s, h).frame), "Add to Favorites");
  s = await hush.waitFor("h after f", s => s.sidebar.favorites.length === 2);
  expect(tiles(s)).toEqual([[f, "campus"], [h, "general"]]);
  // A move during the last move's glide starts where the tiles are drawn, so it waits the glide out.
  await Bun.sleep(300);
  s = await hush.state();
  const [ft, ht] = s.sidebar.favorites.map((t: any) => t.frame);
  await hush.drag(center(ht), center(ft), { release: false });
  await hush.waitFor("the slot where f was", s => s.sidebar.favoriteSlot?.x === ft.x);
  await hush.drag(center(ft), [center(ft)[0] + 1, center(ft)[1]], { press: false });
  s = await hush.waitFor("h before f", s => ids(s.sidebar.favorites).join() === [h, f].join());
  expect(ids(general(s).favorites)).toEqual([h]);
  expect(ids(campus(s).favorites)).toEqual([f]);

  const sent = await hush.menu(...center(s.sidebar.favorites[0].frame), "Move to Space > Campus");
  expect(sent.items).toEqual(["Campus", "Office", "Personal"]);
  s = await hush.waitFor("h a Campus favorite", s => ids(campus(s).favorites).join() === [h, f].join() && s.toast.text === "Moved to Campus");
  expect(tiles(s)).toEqual([[h, "campus"], [f, "campus"]]);
  expect(general(s).favorites).toEqual([]);
  expect(s.space).toBe("general");
  expect(s.guest).toBeNull();

  const kept = await hush.menu(...center(s.sidebar.favorites[1].frame), "Remove from Favorites");
  expect(kept.items).toContain("Move to Space");
  s = await hush.waitFor("f pinned back in Campus", s => campus(s).pinned[0]?.id === f && s.toast.text === "Pinned in Campus");
  expect(s.toast.action).toBe("Show");
  expect(tiles(s)).toEqual([[h, "campus"]]);
  expect(s.space).toBe("general");
  expect(ids(s.sidebar.rows)).not.toContain(f);

  await hush.click(...center(s.sidebar.favorites[0].frame));
  await hush.waitFor("h shown in General", s => s.guest?.tab === h && s.space === "general" && s.page?.title === "Popup" && !s.page.loading);
  const opener = await hush.waitForPage("the favorite's page", p => p.url() === fixtures.url("/popup?h"));
  await opener.click("#third");
  s = await hush.waitFor("the link's tab in Campus", s => s.space === "campus" && s.guest === null && s.page?.title === "Third" && campus(s).active === campus(s).open.at(-1).id);
  expect(campus(s).open.at(-1).url).toBe(fixtures.url("/third"));
  expect(count(s)).toBe(before);
  expect(s.sidebar.favorites[0]).toMatchObject({ id: h, active: false });

  // New Space starts from the shown Space, so Shared runs on Campus's profile and keeps a link from Campus's favorite.
  await hush.menu(...space(s, "campus"), "New Space…");
  await hush.waitFor("the New Space ask", s => s.ask?.title === "New Space" && s.ask.focused);
  await hush.type("Shared");
  await hush.key("return");
  s = await hush.waitFor("Shared's start tab", s => s.space === "shared" && !s.ask && s.page?.url === fixtures.url("/hello") && !s.page.loading);
  const campusTabs = campus(s).open.length;
  const sharedTabs = s.tabs.shared.open.length;
  await hush.click(...center(s.sidebar.favorites[0].frame));
  await hush.waitFor("h shown in Shared", s => s.guest?.tab === h && s.space === "shared" && s.page?.title === "Popup" && !s.page.loading);
  await opener.click("#third");
  s = await hush.waitFor("the link's tab in Shared", s => s.space === "shared" && s.guest === null && s.page?.title === "Third" && s.tabs.shared.active === s.tabs.shared.open.at(-1)?.id);
  expect(s.tabs.shared.open.length).toBe(sharedTabs + 1);
  expect(s.tabs.shared.open.at(-1).url).toBe(fixtures.url("/third"));
  expect(campus(s).open.length).toBe(campusTabs);
  expect(s.sidebar.favorites[0]).toMatchObject({ id: h, active: false });

  // Its Peek grows into a tab of the same Space.
  await hush.click(...center(s.sidebar.favorites[0].frame));
  s = await hush.waitFor("h back in Shared", s => s.guest?.tab === h && s.page?.title === "Popup" && !s.page.loading);
  const link = await opener.evaluate(() => { const r = document.querySelector("#third")!.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; });
  await hush.click(s.sidebar.card.x + link[0], s.sidebar.card.y + link[1], "left", 1, ["shift"]);
  s = await hush.waitFor("the favorite's Peek", s => s.peek?.title === "Third" && !s.peek.loading);
  expect(s.space).toBe("shared");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.peek.expand));
  s = await hush.waitFor("the Peek a tab in Shared", s => s.peek === null && s.guest === null && s.page?.title === "Third" && s.tabs.shared.open.length === sharedTabs + 2);
  expect(s.space).toBe("shared");
  expect(s.tabs.shared.active).toBe(s.tabs.shared.open.find((t: any) => t.id === s.panes[0].tab)?.id);
  expect(s.motion.filter((m: any) => m.view === "peekExpand").length).toBe(1);
  expect(campus(s).open.length).toBe(campusTabs);

  await hush.menu(...space(s, "shared"), "Delete Space…");
  await hush.waitFor("the Delete Shared ask", s => s.ask?.title === "Delete Shared?" && s.ask.focused);
  await hush.key("delete", "cmd");
  await hush.waitFor("Shared gone", s => !s.ask && !s.sidebar.spaces.some((b: any) => b.id === "shared"));
  await hush.click(...space(await hush.state(), "campus"));
  s = await hush.waitFor("Campus back", s => s.space === "campus" && !s.page?.loading);

  await hush.menu(...center(s.sidebar.favorites[0].frame), "Remove from Favorites");
  s = await hush.waitFor("no tiles left", s => campus(s).favorites.length === 0 && campus(s).pinned[0]?.id === h);
  expect(s.sidebar.favorites).toEqual([]);
  // The next test's drags start a moment later, so the row's glide into the list ends first.
  await Bun.sleep(300);
});

test("a row dragged over the Space's name opens a slot and becomes a favorite, rows and tiles drop among the tiles, a tile over the page drops nowhere, and a tile leaves for the open tabs or another Space", async () => {
  const campus = (s: any) => s.tabs.campus;
  let s = await hush.state();
  expect(campus(s).favorites).toEqual([]);
  const f = campus(s).pinned[0].id;
  const from = center(row(s, f).frame);
  const name: [number, number] = [from[0], center(s.sidebar.spaceTitle.frame)[1]];
  await hush.drag(from, name, { release: false });
  s = await hush.waitFor("the slot open", s => s.sidebar.favoriteSlot !== null);
  expect(s.sidebar.favoriteSlot.h).toBe(44);
  expect(s.sidebar.spaceTitle.frame.y).toBeGreaterThan(s.sidebar.favoriteSlot.y + 44);
  await hush.capture("favorite-slot");
  await hush.drag(name, [name[0], name[1] + 1], { press: false });
  s = await hush.waitFor("f the first favorite", s => ids(campus(s).favorites).join() === f && s.sidebar.favoriteSlot === null);

  await hush.newTab(fixtures.url("/second?g"));
  s = await hush.waitFor("g shown", s => campus(s).open.some((t: any) => t.id === campus(s).active && t.url.endsWith("?g") && t.title === "Second"));
  const g = campus(s).active;
  const lone = s.sidebar.favorites[0].frame;
  const right: [number, number] = [lone.x + lone.w - 10, lone.y + lone.h / 2];
  await hush.drag(center(row(s, g).frame), right, { release: false });
  s = await hush.waitFor("a slot right of f", s => s.sidebar.favoriteSlot?.x > s.sidebar.favorites[0].frame.x);
  await hush.drag(right, [right[0], right[1] + 1], { press: false });
  s = await hush.waitFor("g after f", s => ids(campus(s).favorites).join() === [f, g].join());
  expect(ids(campus(s).open)).not.toContain(g);
  const [ft, gt] = s.sidebar.favorites.map((t: any) => t.frame);
  expect(gt.y).toBe(ft.y);

  await hush.drag(center(gt), center(ft), { release: false });
  s = await hush.waitFor("the slot where f was", s => s.sidebar.favoriteSlot?.x === ft.x);
  expect(s.sidebar.favorites.find((t: any) => t.id === f).frame.x).toBe(gt.x);
  await hush.drag(center(ft), [center(ft)[0] + 1, center(ft)[1]], { press: false });
  s = await hush.waitFor("g before f", s => ids(campus(s).favorites).join() === [g, f].join());

  const tile = s.sidebar.favorites.find((t: any) => t.id === f).frame;
  const page: [number, number] = [s.sidebar.card.x + 200, s.sidebar.card.y + 200];
  await hush.drag(center(tile), page, { release: false });
  s = await hush.state();
  expect(s.splitDrop).toBeNull();
  expect(s.sidebar.favoriteSlot).toBeNull();
  await hush.drag(page, [page[0] + 2, page[1]], { press: false });
  s = await hush.waitFor("f back in its spot", s => s.sidebar.favorites.find((t: any) => t.id === f)?.frame.x === tile.x);
  expect(ids(campus(s).favorites)).toEqual([g, f]);
  expect(campus(s).active).toBe(g);

  const top = row(s, campus(s).open[0].id).frame;
  const open: [number, number] = [center(top)[0], top.y + 4];
  await hush.drag(center(tile), open, { release: false });
  await hush.drag(open, [open[0], open[1] + 1], { press: false });
  s = await hush.waitFor("f the first open tab", s => campus(s).open[0]?.id === f);
  expect(ids(campus(s).favorites)).toEqual([g]);
  expect(campus(s).open[0].home).toBeNull();

  const office = center(s.sidebar.spaces.find((b: any) => b.id === "office").frame);
  await hush.drag(center(s.sidebar.favorites[0].frame), office, { release: false });
  s = await hush.state();
  expect(s.sidebar.spaces.filter((b: any) => b.drop).map((b: any) => b.id)).toEqual(["office"]);
  await hush.drag(office, [office[0] + 2, office[1]], { press: false });
  s = await hush.waitFor("g gone to Office", s => campus(s).favorites.length === 0 && s.toast.text === "Moved to Office");
  // A favorite stays one in its new Space, so its tile stays in the window.
  expect(ids(s.tabs.office.favorites)).toEqual([g]);
  expect(s.sidebar.favorites.map((t: any) => [t.id, t.home])).toEqual([[g, "office"]]);
  expect(s.space).toBe("campus");

  // Always gives the fixture host to Office, so this stays the file's last step.
  expect(s.toast.action).toBe("Always for 127.0.0.1");
  await hush.capture("move-offer");
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("the site given to Office", s => s.toast.text === "Links to 127.0.0.1 open in Office");
  expect(s.toast.action).toBeNull();
  const saved = JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
  expect(saved.filter((p: any) => (p.sites ?? []).includes("127.0.0.1")).map((p: any) => p.id)).toEqual(["office"]);
  await hush.newTab(fixtures.url("/third"));
  s = await hush.waitFor("Third opened in Office", s => s.space === "office" && s.page?.url === fixtures.url("/third"));
  expect(s.tabs.office.active).toBe(s.tabs.office.open.at(-1).id);
});

test("only the row or tile under the pointer lights up, a press shows until release or a drag starts, and a scroll under a still pointer moves the light to the row now under it while the list fades at each edge with rows past it, and a bare icon button or a Space button lights a fill under the pointer", async () => {
  const dir = hush.dir;
  const quit = await hush.quit();
  expectQuit(quit);
  // Saved tabs load only when shown, so 30 rows in a short window make the list scroll for nothing.
  const file = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  const space = file.spaces[file.active];
  const rows = Array.from({ length: 30 }, (_, i) => ({ id: `row-${i}`, title: `Row ${i}`, url: `about:blank#${i}` }));
  const tile = { id: "tile", title: "Tile", url: "about:blank#tile" };
  // The quit saved the color and icon Docs got from its menu, and a folder that carries them shows both after the launch.
  const docs = file.spaces.campus.folders.find((n: any) => n.name === "Docs");
  expect(docs).toMatchObject({ color: "#34A8B5", icon: "book" });
  // Kept goes after the pinned tabs, so the first pinned row stays right under the Space's name.
  const kept = { ...docs, id: "kept", name: "Kept", collapsed: false, items: [] };
  writeFileSync(join(dir, "tabs.json"), JSON.stringify({ ...file, window: { ...file.window, height: 500 },
    spaces: { ...file.spaces, [file.active]: { ...space, open: [...space.open, ...rows], pinned: [tile, ...space.pinned], favorites: [tile.id],
      folders: [...(space.folders ?? space.pinned.map((t: any) => t.id)), kept] } } }));
  hush = await Hush.launch("tabs", { dir, args: launchArgs() });
  let s = await hush.waitFor("the seeded rows", s => s.window.frame.h === 500 && s.sidebar.rows.some((r: any) => r.title === "Row 29"));
  expect(s.sidebar.folders.filter((f: any) => f.title === "Kept").map((f: any) => [f.color, f.icon])).toEqual([["Teal", "book.fill"]]);
  expect(s.sidebar.cards.find((c: any) => c.folder === "kept").color).toBe("Teal");
  // Rows run past the bottom edge only, so only the bottom fade shows.
  expect(s.sidebar.fade).toEqual({ top: 0, bottom: 1 });
  expect(s.sidebar.hovering).toEqual([]);
  const bottom = Math.min(...s.sidebar.spaces.map((b: any) => b.frame.y)) - 8;
  const seen = s.sidebar.rows.filter((r: any) => r.title.startsWith("Row ") && r.frame.y + r.frame.h <= bottom);
  expect(seen.length).toBeGreaterThanOrEqual(2);
  const [a, b] = seen.slice(-2);
  await hush.hover(...center(a.frame));
  await settles(async () => (await hush.state()).sidebar.hovering, [a.title]);
  await hush.hover(...center(b.frame));
  await settles(async () => (await hush.state()).sidebar.hovering, [b.title]);
  await hush.hover(...center(s.sidebar.favorites[0].frame));
  await settles(async () => (await hush.state()).sidebar.hovering, ["Tile"]);
  // The tiles sit in a band at the list's top, which paints over the rows only once they scroll under it.
  const band = s.sidebar.band.frame;
  const tileFrame = s.sidebar.favorites[0].frame;
  expect(s.sidebar.band.covering).toBe(false);
  expect(band.y).toBe(s.sidebar.viewport.y);
  const fav = center(tileFrame);
  await hush.drag(fav, fav, { release: false });
  expect((await hush.state()).sidebar.pressed).toEqual(["Tile"]);
  await hush.drag(fav, fav, { press: false });
  expect((await hush.state()).sidebar.pressed).toEqual([]);
  // A row runs on under the Space bar, and the pointer over the bar there lights no row.
  const bar = s.sidebar.spaces[0].frame;
  const overlap = (r: any) => [Math.max(r.frame.y, bar.y), Math.min(r.frame.y + r.frame.h, bar.y + bar.h)];
  const covered = s.sidebar.rows.find((r: any) => overlap(r)[1] - overlap(r)[0] >= 4);
  expect(covered).toBeDefined();
  await hush.hover(center(b.frame)[0], (overlap(covered)[0] + overlap(covered)[1]) / 2);
  await settles(async () => (await hush.state()).sidebar.hovering, []);

  const point = center(b.frame);
  await hush.hover(...point);
  // Two row steps, so the pointer ends on a row's middle and never in the gap between two.
  await hush.scrollSidebar(80);
  s = await hush.waitFor("the list scrolled", s => row(s, b.id).frame.y < b.frame.y);
  expect(s.sidebar.fade).toEqual({ top: 1, bottom: 1 });
  // The favorites hold still while the rows scroll under them, and the top fade starts at the band's lower edge.
  expect(s.sidebar.favorites[0].frame).toEqual(tileFrame);
  expect(s.sidebar.band).toEqual({ frame: band, covering: true });
  expect(s.sidebar.fadeTop.y).toBe(band.y + band.h);
  // The favorites don't scroll, so the scrollbar starts below them, and it sits over the fades so neither cuts it.
  expect(s.sidebar.scroller).toEqual({ top: band.h, overFades: true });
  const under = s.sidebar.rows.find((r: any) => r.frame.y <= point[1] && point[1] < r.frame.y + r.frame.h);
  expect(under.title).not.toBe(b.title);
  await settles(async () => (await hush.state()).sidebar.hovering, [under.title]);
  await hush.capture("hover-after-scroll");

  // A row under the band takes no pointer, so the tile over it lights alone and the band's bare strip lights nothing and shows no tab.
  const clear = s.sidebar.rows.find((r: any) => r.id !== under.id && r.title.startsWith("Row ") && r.frame.y > band.y + band.h + 40 && r.frame.y + r.frame.h < bottom - 40);
  await hush.click(...center(clear.frame));
  s = await hush.waitFor("a row in view shown", s => s.tabs[s.space].active === clear.id && !s.sidebar.favorites[0].active);
  const scrolled = s.sidebar.rows.map((r: any) => r.frame);
  const beneath = s.sidebar.rows.find((r: any) => r.frame.y <= fav[1] && fav[1] < r.frame.y + r.frame.h);
  expect(beneath).toBeDefined();
  // The earlier press loaded the tile's page, so the tile now carries the page's title.
  await hush.hover(...fav);
  await settles(async () => (await hush.state()).sidebar.hovering, [s.sidebar.favorites[0].title]);
  const strip = [band.y + band.h - 6, band.y + band.h];
  const hidden = s.sidebar.rows.find((r: any) => Math.min(r.frame.y + r.frame.h, strip[1]) - Math.max(r.frame.y, strip[0]) >= 2);
  const bare: [number, number] = [fav[0], (Math.max(hidden.frame.y, strip[0]) + Math.min(hidden.frame.y + hidden.frame.h, strip[1])) / 2];
  await hush.hover(...bare);
  await settles(async () => (await hush.state()).sidebar.hovering, []);
  await hush.click(...bare);
  s = await hush.state();
  expect(s.tabs[s.space].active).toBe(clear.id);
  expect(row(s, clear.id).active).toBe(true);
  expect(s.sidebar.favorites[0].active).toBe(false);
  // A press on the bare strip picks up nothing, so a drag from it leaves the row under it where it is.
  await hush.drag(bare, [bare[0], bare[1] + 90]);
  s = await hush.state();
  expect(s.sidebar.rows.map((r: any) => r.frame)).toEqual(scrolled);
  // A tile works while the list is scrolled, and showing it leaves the rows where they are.
  await hush.click(...fav);
  s = await hush.waitFor("the tile shown while scrolled", s => s.sidebar.favorites[0].active);
  expect(s.sidebar.rows.map((r: any) => r.frame)).toEqual(scrolled);
  expect(s.sidebar.favorites[0].frame).toEqual(tileFrame);
  await hush.hover(...point);

  // Closing a row with its X slides the next row under the still pointer, so that row lights and shows its own X for the next click.
  const x = center(under.close);
  await hush.hover(...x);
  await hush.click(...x);
  s = await hush.waitFor("the row closed", s => !s.sidebar.rows.some((r: any) => r.title === under.title));
  const next = s.sidebar.rows.find((r: any) => r.frame.y <= x[1] && x[1] < r.frame.y + r.frame.h);
  expect(next.title).toStartWith("Row ");
  await settles(async () => (await hush.state()).sidebar.hovering, [next.title]);

  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  await settles(async () => (await hush.state()).sidebar.hovering, []);

  // A row or tile acts on release, so the press shows at once and lets go on release or once a drag starts.
  // A row by an edge scrolls clear of the fade once shown, so the press goes to one mid-list that stays put.
  expect(s.sidebar.pressed).toEqual([]);
  const view = s.sidebar.viewport;
  const mid = s.sidebar.rows.find((r: any) => r.title.startsWith("Row ") && r.frame.y > view.y + 60 && r.frame.y + r.frame.h < view.y + view.h - 60);
  const at = center(mid.frame);
  await hush.drag(at, at, { release: false });
  expect((await hush.state()).sidebar.pressed).toEqual([mid.title]);
  await hush.capture("row-pressed");
  await hush.drag(at, at, { press: false });
  s = await hush.state();
  expect(s.sidebar.pressed).toEqual([]);
  expect(s.tabs[s.space].active).toBe(mid.id);
  expect(row(s, mid.id).frame).toEqual(mid.frame);
  const order = s.sidebar.rows.map((r: any) => r.id);
  const held = center(row(s, mid.id).frame);
  const below: [number, number] = [held[0], held[1] + 10];
  await hush.drag(held, held, { release: false });
  await hush.drag(held, below, { press: false, release: false });
  expect((await hush.state()).sidebar.pressed).toEqual([]);
  await hush.drag(below, held, { press: false });
  s = await hush.state();
  expect(s.sidebar.pressed).toEqual([]);
  expect(s.sidebar.rows.map((r: any) => r.id)).toEqual(order);

  // A bare icon button or a Space button lights a fill under the pointer, and a disabled button stays dark.
  s = await hush.waitFor("the shown page loaded", s => s.toolbar.reload.label === "Reload ⌘R");
  expect(s.lit).toEqual([]);
  expect(s.toolbar.forward.enabled).toBe(false);
  await hush.hover(...center(s.toolbar.reload.frame));
  expect((await hush.state()).lit).toEqual(["Reload"]);
  await hush.capture("button-lit");
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);
  await hush.hover(...center(s.toolbar.forward.frame));
  expect((await hush.state()).lit).toEqual([]);
  const other = s.sidebar.spaces.find((b: any) => b.id !== s.space);
  await hush.hover(...center(other.frame));
  expect((await hush.state()).lit).toEqual([other.name]);
  await hush.capture("space-lit");
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);
});

// The test above left 30 rows in a 500 pt window, so most rows sit below the fold.
test("showing a tab scrolls the list just far enough to show its row clear of the edge fade, a row already in view leaves the list still, and drags onto, along and off the favorites work while rows are scrolled under them", async () => {
  const active = (s: any) => s.tabs[s.space].active;
  // The favorites cover the list's top, so a row counts as in view only below them.
  const top = (s: any) => s.sidebar.band.frame.y + s.sidebar.band.frame.h;
  const inView = (s: any, f: any) => f.y >= top(s) && f.y + f.h <= s.sidebar.viewport.y + s.sidebar.viewport.h;
  await hush.scrollSidebar(0);
  let s = await hush.state();
  const last = s.sidebar.rows.at(-1);
  expect(last.title).toBe("Row 29");
  expect(inView(s, last.frame)).toBe(false);
  await hush.key("9", "cmd");
  s = await hush.waitFor("Row 29 shown in view", s => active(s) === last.id && inView(s, row(s, last.id).frame));
  // New Tab under the last row ends the list, so the scroll goes to the list's end and leaves no fade over either.
  expect(s.sidebar.newTab.y + s.sidebar.newTab.h).toBeLessThanOrEqual(s.sidebar.viewport.y + s.sidebar.viewport.h);
  const shown = row(s, last.id).frame;
  expect(s.sidebar.fade).toEqual({ top: 1, bottom: 0 });

  const above = s.sidebar.rows.at(-2);
  await hush.key("up", "cmd", "opt");
  s = await hush.waitFor("the row above shown", s => active(s) === above.id);
  expect(row(s, last.id).frame).toEqual(shown);

  // A favorite's tile is always in view, so showing it leaves the list still.
  const end = s.sidebar.rows.map((r: any) => r.frame);
  await hush.key("1", "cmd");
  s = await hush.waitFor("the favorite shown", s => s.sidebar.favorites[0].active);
  expect(s.sidebar.rows.map((r: any) => r.frame)).toEqual(end);
  await hush.capture("favorite-shown-while-scrolled");
  // The first row sits right under the Space's name, so showing it scrolls on to the list's start and leaves the name whole.
  await hush.key("2", "cmd");
  s = await hush.waitFor("the first row shown in view", s => !s.sidebar.favorites[0].active && s.sidebar.rows.some((r: any) => r.id === active(s) && inView(s, r.frame)));
  expect(s.sidebar.fade).toEqual({ top: 0, bottom: 1 });
  await hush.capture("shown-tab-in-view");

  // A row under the favorites scrolls down only as far as clearing them and the top fade takes.
  await hush.scrollSidebar(200);
  s = await hush.state();
  const clearIndex = s.sidebar.rows.findIndex((r: any) => r.frame.y >= top(s) + 12);
  const covered = s.sidebar.rows[clearIndex - 1];
  const below = s.sidebar.rows[clearIndex];
  expect(covered.frame.y).toBeLessThan(top(s) + 12);
  await hush.click(...center(below.frame));
  await hush.waitFor("the row below the favorites shown", s => active(s) === below.id);
  await hush.key("up", "cmd", "opt");
  s = await hush.waitFor("the covered row shown", s => active(s) === covered.id && inView(s, row(s, covered.id).frame));
  expect(row(s, covered.id).frame.y - top(s)).toBeCloseTo(12, 0);
  await hush.capture("row-clear-of-favorites");
  await hush.scrollSidebar(0);
  s = await hush.state();

  // A row just below the fold scrolls in only as far as clearing the bottom fade takes.
  const tabRows = s.sidebar.rows.filter((r: any) => r.title.startsWith("Row "));
  const lastIn = tabRows.filter((r: any) => inView(s, r.frame)).at(-1);
  const next = tabRows[tabRows.indexOf(lastIn) + 1];
  await hush.click(...center(lastIn.frame));
  await hush.waitFor("the last row in view shown", s => active(s) === lastIn.id);
  await hush.key("down", "cmd", "opt");
  s = await hush.waitFor("the next row shown", s => active(s) === next.id && inView(s, row(s, next.id).frame));
  const clear = row(s, next.id).frame;
  expect(s.sidebar.viewport.y + s.sidebar.viewport.h - (clear.y + clear.h)).toBeCloseTo(12, 0);

  // The favorites stay put over a scrolled list, so a row dropped on them lands among the tiles and not on a row hidden under them.
  const open = (s: any) => ids(s.tabs[s.space].open);
  const favs = (s: any) => ids(s.tabs[s.space].favorites);
  const view = s.sidebar.viewport;
  const midRow = (s: any) => s.sidebar.rows.find((r: any) => open(s).includes(r.id) && !r.active
    && r.frame.y > top(s) + 40 && r.frame.y + r.frame.h < view.y + view.h - 60);
  await hush.scrollSidebar(200);
  s = await hush.state();
  expect(s.sidebar.band.covering).toBe(true);
  const kept = s.sidebar.favorites[0];
  const picked = midRow(s);
  const right: [number, number] = [kept.frame.x + kept.frame.w - 10, kept.frame.y + kept.frame.h / 2];
  await hush.drag(center(picked.frame), right, { release: false });
  s = await hush.waitFor("a slot right of the tile while scrolled", s => s.sidebar.favoriteSlot?.x > kept.frame.x);
  expect(s.sidebar.favoriteSlot.y).toBe(kept.frame.y);
  await hush.capture("favorite-slot-while-scrolled");
  await hush.drag(right, [right[0], right[1] + 1], { press: false });
  s = await hush.waitFor("the row a favorite", s => favs(s).join() === [kept.id, picked.id].join() && s.sidebar.favoriteSlot === null);
  expect(open(s)).not.toContain(picked.id);
  expect(s.sidebar.favorites.map((t: any) => t.frame.y)).toEqual([kept.frame.y, kept.frame.y]);
  // A dropped tab is the shown one, as after any drop.
  expect(s.sidebar.favorites.map((t: any) => t.active)).toEqual([false, true]);
  expect(s.sidebar.band.covering).toBe(true);

  // A tile dragged along the tiles swaps places while the rows stay scrolled.
  const scrolledRows = s.sidebar.rows.map((r: any) => r.frame);
  const [kt, pt] = s.sidebar.favorites.map((t: any) => t.frame);
  await hush.drag(center(pt), center(kt), { release: false });
  s = await hush.waitFor("the slot where the first tile was", s => s.sidebar.favoriteSlot?.x === kt.x);
  await hush.drag(center(kt), [center(kt)[0] + 1, center(kt)[1]], { press: false });
  s = await hush.waitFor("the tiles swapped", s => favs(s).join() === [picked.id, kept.id].join() && s.sidebar.favoriteSlot === null);
  expect(s.sidebar.rows.map((r: any) => r.frame)).toEqual(scrolledRows);

  // A tile dragged off the tiles lands above the row under the pointer, and the list stays where it was scrolled.
  const under = midRow(s);
  const drop: [number, number] = [center(under.frame)[0], under.frame.y + 4];
  await hush.drag(center(s.sidebar.favorites.find((t: any) => t.id === picked.id).frame), drop, { release: false });
  await hush.drag(drop, [drop[0], drop[1] + 1], { press: false });
  s = await hush.waitFor("the tile back among the open tabs", s => open(s).includes(picked.id));
  expect(open(s).indexOf(picked.id)).toBe(open(s).indexOf(under.id) - 1);
  expect(favs(s)).toEqual([kept.id]);
  expect(row(s, picked.id).frame.y).toBe(under.frame.y);
  expect(s.sidebar.favorites[0].frame).toEqual(kept.frame);
  await hush.capture("tile-dropped-while-scrolled");

  // A link's background tab lands after the 30 rows, out of sight, so the list stays where it is and a toast offers the tab.
  await hush.scrollSidebar(0);
  await hush.open(fixtures.url("/popup"));
  s = await hush.waitFor("Popup in the shown tab", s => s.page?.title === "Popup" && !s.page.loading);
  const opener = await hush.waitForPage("the popup page", p => p.url() === fixtures.url("/popup"));
  const still = s.sidebar.rows.map((r: any) => r.frame);
  await opener.click("#open", { modifiers: ["Meta"] });
  s = await hush.waitFor("a toast for the tab out of sight", s => s.toast.shown && s.toast.text === "Opened in a new tab" && s.sidebar.rows.length === still.length + 1);
  expect(s.toast.action).toBe("Show");
  expect(s.page.title).toBe("Popup");
  const behind = s.sidebar.rows.at(-1);
  expect(open(s).at(-1)).toBe(behind.id);
  expect(inView(s, behind.frame)).toBe(false);
  expect(s.sidebar.rows.slice(0, -1).map((r: any) => r.frame)).toEqual(still);
  // Show scrolls to the list's end, where the tab sits with New Tab under it.
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("the new tab shown at the list's end", s => active(s) === behind.id && s.page?.title === "Second" && s.sidebar.fade.bottom === 0 && !s.toast.shown);
  expect(inView(s, row(s, behind.id).frame)).toBe(true);
  expect(s.sidebar.newTab.y).toBe(row(s, behind.id).frame.y + 40);
  expect(s.sidebar.newTab.y + s.sidebar.newTab.h).toBeLessThanOrEqual(s.sidebar.viewport.y + s.sidebar.viewport.h);
  await hush.capture("new-tab-at-the-end");
});

test("a Space with 300 pinned tabs makes views only for the rows near the visible part, a scroll or a reveal makes the rows it brings into view, and closing a folder glides rows in from past the edge", async () => {
  const folder = (await hush.call("sidebar.add", { space: "campus", folder_name: "Big", index: 0 })).item;
  for (let i = 0; i < 30; i++) await hush.call("sidebar.add", { space: "campus", url: fixtures.url(`/hello?in=${i}`), title: `Inside ${i}`, folder });
  for (let i = 0; i < 270; i++) await hush.call("sidebar.add", { space: "campus", url: fixtures.url(`/hello?many=${i}`), title: `Many ${i}` });
  await hush.key("2", "ctrl");
  let s = await hush.waitFor("Campus's long list", s => s.space === "campus" && s.sidebar.pictures === 0 && s.sidebar.laidOut > 300);
  const view = (s: any) => s.sidebar.viewport;
  // A row keeps its view until it is 12 rows past the visible part, and the shown tab keeps its view wherever it sits.
  const bound = (s: any) => Math.ceil(view(s).h / 40) + 2 * 12 + 2;
  const near = (s: any, r: any) => r.frame.y + r.frame.h >= view(s).y - 12 * 40 && r.frame.y <= view(s).y + view(s).h + 12 * 40;
  const viewed = (s: any) => s.sidebar.rows.filter((r: any) => r.view);
  // A row's title becomes its page's once the tab shows, so rows are found by their tab's address.
  const at = (s: any, path: string) => s.sidebar.rows.find((r: any) => r.id === s.tabs.campus.pinned.find((t: any) => t.url === fixtures.url(path))?.id);
  expect(s.sidebar.rows.length + s.sidebar.folders.length).toBe(s.sidebar.laidOut);
  expect(s.sidebar.realized).toBeLessThanOrEqual(bound(s));
  expect(viewed(s).filter((r: any) => !r.active && !near(s, r))).toEqual([]);

  // Cmd+9 shows the last row, far below the fold, so the list scrolls to it and the row gets its view there.
  if (s.tabs.campus.active === s.sidebar.rows.at(-1).id) {
    await hush.key("up", "cmd", "opt");
    s = await hush.waitFor("the row above the last shown", s => s.tabs.campus.active !== s.sidebar.rows.at(-1).id);
  }
  await hush.scrollSidebar(0);
  s = await hush.state();
  const last = s.sidebar.rows.at(-1);
  expect(last.view).toBe(false);
  await hush.key("9", "cmd");
  s = await hush.waitFor("the last row shown", s => s.tabs.campus.active === last.id && row(s, last.id).view);
  const revealed = row(s, last.id);
  expect(revealed.frame.y + revealed.frame.h).toBeLessThanOrEqual(view(s).y + view(s).h);
  expect(s.sidebar.realized).toBeLessThanOrEqual(bound(s));
  expect(s.sidebar.folders[0].view).toBe(false);

  // A scroll back to the top makes the first rows, and the rows past the keep zone go.
  const scrolled = await hush.scrollSidebar(0);
  s = await hush.state();
  expect(scrolled.viewed).toEqual(expect.arrayContaining([s.sidebar.folders[0].id, at(s, "/hello?in=0").id]));
  expect(s.sidebar.folders[0]).toMatchObject({ title: "Big", view: true, open: true });
  expect(at(s, "/hello?in=0").view).toBe(true);
  expect(viewed(s).filter((r: any) => !r.active && !near(s, r))).toEqual([]);
  expect(s.sidebar.realized).toBeLessThanOrEqual(bound(s));
  await hush.capture("long-list-top");

  // Closing the folder pulls rows up from past the bottom edge, so they get views where they were and glide in with the rest.
  const before = new Set(viewed(s).map((r: any) => r.id));
  const big = s.sidebar.folders[0].frame;
  await hush.call("debug.motion", { clear: true, freeze: true });
  await hush.click(big.x + big.w - 12, big.y + big.h / 2);
  s = await hush.waitFor("the folder closed", s => s.sidebar.folders[0].open === false);
  const came = viewed(s).filter((r: any) => !before.has(r.id) && r.frame.y < view(s).y + view(s).h);
  expect(came.length).toBeGreaterThan(5);
  expect(came.filter((r: any) => !r.glides).map((r: any) => r.title)).toEqual([]);
  expect(s.motion.filter((m: any) => m.view.startsWith("folder"))).toEqual([{ view: "folderShift", kind: "glide", duration: 0.15, scale: null, reduced: false }]);
  await hush.call("debug.motion", { freeze: false });
  s = await hush.waitFor("the glide's rows let go", s => at(s, "/hello?in=0") === undefined && viewed(s).every((r: any) => r.active || near(s, r)));
  expect(s.sidebar.realized).toBeLessThanOrEqual(bound(s));

  // Opening it again pushes those rows past the edge while its tabs fade in, and the pushed rows go once the glide ends.
  await hush.call("debug.motion", { clear: true });
  await hush.click(big.x + big.w - 12, big.y + big.h / 2);
  s = await hush.waitFor("the folder open with its pushed rows let go", s => s.sidebar.folders[0].open && at(s, "/hello?in=0")?.view
    && viewed(s).every((r: any) => r.active || near(s, r)));
  // Each tab the folder shows again fades in on its own entry, its card fades in once, and the rows below it share one glide.
  expect([...new Set(s.motion.filter((m: any) => m.view.startsWith("folder")).map((m: any) => m.view))].sort()).toEqual(["folderCard", "folderItem", "folderShift"]);
  expect(s.motion.filter((m: any) => m.view === "folderCard").length).toBe(1);
  // The card runs the folder's whole length, and its view is one layer however many rows it holds.
  expect(s.sidebar.cards).toHaveLength(1);
  expect(s.sidebar.cards[0]).toMatchObject({ view: true });
  expect(s.sidebar.cards[0].frame.h).toBeGreaterThan(view(s).h);
  expect(s.sidebar.realized).toBeLessThanOrEqual(bound(s));
});

// A held lookup settles a turn or more after its release, and other tabs look icons up meanwhile, so a check reads the row only once
// its own address's released lookups have.
async function releaseLookups(url: string): Promise<{ landed: number, dropped: number }> {
  let held = await hush.call("debug.iconLookups", { url });
  for (const end = Date.now() + 5000; held.waiting === 0 && Date.now() < end; held = await hush.call("debug.iconLookups", { url })) await Bun.sleep(50);
  if (held.waiting === 0) throw new Error(`no icon lookup for ${url} waited to be released`);
  expect((await hush.call("debug.iconLookups", { url: `${url}#other` })).waiting).toBe(0);
  await hush.call("debug.iconLookups", { hold: false });
  for (const end = Date.now() + 5000; Date.now() < end; await Bun.sleep(50)) {
    const now = await hush.call("debug.iconLookups", { url });
    if (now.landed + now.dropped >= held.landed + held.dropped + held.waiting) return { landed: now.landed - held.landed, dropped: now.dropped - held.dropped };
  }
  throw new Error("timed out waiting for the released icon lookups to settle");
}

test("a row never shows another site's icon, keeps the icon a page fetched when it moves its address, follows a swapped icon link, shows the icon Chromium picks and shows none once a pick finds nothing", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;

  // B's icon would land at once, so the fixture holds it while the row is read.
  fixtures.holdIcons();
  await hush.open(on("iconb.test", "/icons-b"));
  s = await hush.waitFor("site B shown with its icon held", s => s.page?.title === "Icons B" && fixtures.iconsHeld() > 0);
  expect(at(s, id).iconColor).toBeNull();
  fixtures.releaseIcons();
  await hush.waitFor("site B's blue icon", s => near(at(s, id)?.iconColor, [0, 0, 255]));
  expect([...new Set(fixtures.userAgents("/icon/0000ff.svg"))]).toEqual([fixtures.userAgents("/icons-b")[0]]);

  // A replaceState is no new document, so the pick in flight must still land.
  fixtures.holdIcons();
  await hush.open(on("icona.test", "/icons-replace"));
  await hush.waitFor("the replace page's icon held", s => s.page?.title === "Icons replace" && fixtures.iconsHeld() > 0);
  const page = await hush.waitForPage("the replace page", p => p.url().includes("/icons-replace"));
  await page.evaluate(() => history.replaceState(null, "", "/icons-replace?moved"));
  await hush.waitFor("the moved address", s => at(s, id).url.endsWith("/icons-replace?moved"));
  fixtures.releaseIcons();
  await hush.waitFor("the replace page's green icon", s => near(at(s, id)?.iconColor, [0, 255, 0]));

  // The page swaps its icon link once the test answers its held request, and the row follows it.
  const asked = fixtures.held();
  await hush.open(on("iconb.test", "/icons-swap"));
  await hush.waitFor("the first cyan icon", s => s.page?.title === "Icons swap" && near(at(s, id)?.iconColor, [0, 255, 255]) && fixtures.held() > asked);
  fixtures.release();
  await hush.waitFor("the swapped magenta icon", s => near(at(s, id)?.iconColor, [255, 0, 255]));

  // Chromium scores 32x32 first for a 16 pt row at 1x and 2x, and stops once nothing left could score higher.
  await hush.open(on("icona.test", "/icons-sizes"));
  await hush.waitFor("the 32x32 teal icon", s => s.page?.title === "Icons sizes" && near(at(s, id)?.iconColor, [0, 128, 128]));
  expect(["808000", "800080", "ffa500"].map(c => fixtures.userAgents(`/icon/${c}.svg`).length)).toEqual([0, 0, 0]);

  // A lookup that answers after the tab moved to another site never lands that site's icon on the row.
  await hush.key("w", "cmd");
  await hush.waitFor("the teal tab closed", s => !s.tabs[space].open.some((t: any) => t.id === id));
  await hush.call("debug.iconLookups", { hold: true });
  await hush.key("t", "cmd", "shift");
  await hush.waitFor("the teal tab back with its icon", s => s.tabs[space].active === id && s.page?.title === "Icons sizes" && near(at(s, id)?.iconColor, [0, 128, 128]));
  fixtures.holdIcons();
  await hush.open(on("iconb.test", "/icons-navy"));
  await hush.waitFor("the navy page with its icon held", s => at(s, id)?.url.includes("/icons-navy") && s.page?.title === "Icons navy" && fixtures.iconsHeld() > 0);
  expect(await releaseLookups(on("icona.test", "/icons-sizes"))).toMatchObject({ landed: 0 });
  for (let read = 0; read < 3; read++) expect(at(await hush.state(), id).iconColor).toBeNull();
  fixtures.releaseIcons();
  await hush.waitFor("the navy icon", s => near(at(s, id)?.iconColor, [0, 0, 128]));

  // Another port of the same host keeps the row's icon until its pick ends, then shows none since the page names none and /favicon.ico is missing.
  await hush.open(fixtures.url("/icons-a"));
  await hush.waitFor("the red icon on the first port", s => s.page?.title === "Icons A" && near(at(s, id)?.iconColor, [255, 0, 0]));
  await hush.open(fixtures.otherUrl("/plain"));
  s = await hush.waitFor("no icon once the plain page's pick ends", s => s.page?.title === "Plain" && fixtures.otherAsks("/favicon.ico") === 1 && at(s, id)?.iconPicked && at(s, id).iconColor === null);
  const plain = await hush.waitForPage("the plain page", p => p.url().endsWith("/plain"));
  await plain.evaluate(() => document.title = "Plain later");
  s = await hush.waitFor("the later title", s => s.page?.title === "Plain later");
  expect(at(s, id).iconColor).toBeNull();

  // Chromium skips an icon that answered 404 until a reload past the cache asks for it again.
  await hush.open(fixtures.otherUrl("/plain?again"));
  await hush.waitFor("the second plain page's pick ended", s => s.page?.title === "Plain?again" && at(s, id)?.iconPicked);
  expect(fixtures.otherAsks("/favicon.ico")).toBe(1);
  await hush.key("r", "cmd", "shift");
  s = await hush.waitFor("the reload's pick ended", s => fixtures.otherAsks("/favicon.ico") === 2 && at(s, id)?.iconPicked);
  expect(at(s, id).iconColor).toBeNull();
});

// WebKit fetches icons through a session of its own, so the host map has to reach it or a mapped real domain's icon goes to the network.
test("a page on a mapped real domain fetches its icon from the fixture server", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  const page = on("www.example.org", "/mapped-icon");
  await hush.newTab(page);
  const s = await hush.waitFor("the mapped page's green icon", s => s.page?.title === "Mapped icon" && near(at(s, s.tabs[space].active)?.iconColor, [46, 139, 87]));
  expect(fixtures.hosts("/icon/2e8b57.svg")).toContain(new URL(page).host);
  const id = s.tabs[space].active;
  await hush.key("w", "cmd");
  await hush.waitFor("the mapped page's tab closed", s => !s.tabs[space].open.some((t: any) => t.id === id));
});

test("a saved lookup that answers once the same-site page's pick ended with no icon never lands", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  // A Space whose sites hold the fixture's address would take a new tab, so the tab opens on a mapped name and moves there.
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  await hush.open(fixtures.url("/icons-a"));
  s = await hush.waitFor("the red icon on the fixture's address", s => at(s, id)?.url === fixtures.url("/icons-a") && at(s, id).iconPicked && near(at(s, id).iconColor, [255, 0, 0]));
  await hush.key("w", "cmd");
  await hush.waitFor("the red tab closed", s => !s.tabs[space].open.some((t: any) => t.id === id));
  await hush.call("debug.iconLookups", { hold: true });
  await hush.key("t", "cmd", "shift");
  await hush.waitFor("the red tab back with its icon", s => s.tabs[space].active === id && s.page?.title === "Icons A" && near(at(s, id)?.iconColor, [255, 0, 0]));
  await hush.open(fixtures.otherUrl("/plain?late"));
  await hush.waitFor("the plain page's pick ended with no icon", s => s.page?.title === "Plain?late" && at(s, id)?.iconPicked && at(s, id).iconColor === null);
  expect(await releaseLookups(fixtures.url("/icons-a"))).toMatchObject({ landed: 0 });
  expect(at(await hush.state(), id).iconColor).toBeNull();
});

test("a saved lookup that answers once the tab moved to a page that isn't http never lands, since that page's pick ends with no icon", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  // A Space whose sites hold the fixture's address would take a new tab, so the tab opens on a mapped name and moves there.
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  await hush.open(fixtures.url("/icons-a"));
  s = await hush.waitFor("the red icon on the fixture's address", s => at(s, id)?.url === fixtures.url("/icons-a") && at(s, id).iconPicked && near(at(s, id).iconColor, [255, 0, 0]));
  await hush.key("w", "cmd");
  await hush.waitFor("the red tab closed", s => !s.tabs[space].open.some((t: any) => t.id === id));
  await hush.call("debug.iconLookups", { hold: true });
  await hush.key("t", "cmd", "shift");
  await hush.waitFor("the red tab back with its icon", s => s.tabs[space].active === id && s.page?.title === "Icons A" && near(at(s, id)?.iconColor, [255, 0, 0]));
  await hush.open("about:blank");
  await hush.waitFor("the blank page's pick ended with no icon", s => at(s, id)?.url === "about:blank" && at(s, id).iconPicked && at(s, id).iconColor === null);
  expect(await releaseLookups(fixtures.url("/icons-a"))).toMatchObject({ landed: 0 });
  expect(at(await hush.state(), id).iconColor).toBeNull();
});

test("a step back from another site to a page the engine kept shows its icon, and a load stopped before its end ends its pick with none", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  // A Space whose sites hold the fixture's address would take a new tab, so the tab opens on a mapped name and moves there.
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  await hush.open(fixtures.url("/icons-a"));
  s = await hush.waitFor("the red icon on the fixture's address", s => at(s, id)?.url === fixtures.url("/icons-a") && at(s, id).iconPicked && near(at(s, id).iconColor, [255, 0, 0]));
  // WebKit keeps the page in its page cache, so it never asks the server again.
  await hush.open(on("icona.test", "/icons-cached"));
  await hush.waitFor("the cached page's red icon", s => s.page?.title === "Icons cached" && near(at(s, id)?.iconColor, [255, 0, 0]));
  await hush.open(on("iconb.test", "/icons-b"));
  await hush.waitFor("site B's blue icon", s => s.page?.title === "Icons B" && near(at(s, id)?.iconColor, [0, 0, 255]));
  await hush.key("[", "cmd");
  s = await hush.waitFor("the cached page back with its red icon", s => s.page?.title?.startsWith("Icons cached") && at(s, id)?.iconPicked && near(at(s, id)?.iconColor, [255, 0, 0]));
  expect([s.page.title, fixtures.cacheControl("/icons-cached").length]).toEqual(["Icons cached again", 1]);

  // The stopped page names no icon, so the row drops the same-site icon it kept once the stop ends the pick.
  await hush.open(fixtures.url("/icons-a"));
  await hush.waitFor("the red icon again", s => s.page?.title === "Icons A" && near(at(s, id)?.iconColor, [255, 0, 0]));
  await hush.open(fixtures.url("/stall"));
  s = await hush.waitFor("the stalled page", s => s.page?.title === "Stalled" && s.page.loading);
  for (let read = 0; read < 3; read++, s = await hush.state()) expect(near(at(s, id)?.iconColor, [255, 0, 0])).toBe(true);
  await hush.key(".", "cmd");
  await hush.waitFor("no icon once the stop ends the pick", s => at(s, id)?.iconPicked && at(s, id).iconColor === null);
});

test("a declared icon that answered 404 is skipped until a reload past the cache asks for it again", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  // A Space whose sites hold the fixture's address would take a new tab, so the tab opens on a mapped name and moves there.
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  await hush.open(fixtures.url("/icons-a"));
  s = await hush.waitFor("the red icon on the fixture's address", s => at(s, id)?.url === fixtures.url("/icons-a") && at(s, id).iconPicked && near(at(s, id).iconColor, [255, 0, 0]));
  await hush.open(fixtures.otherUrl("/declared"));
  await hush.waitFor("the declared page's pick ended", s => s.page?.title === "Declared" && fixtures.otherAsks("/gone.svg") === 1 && at(s, id)?.iconPicked && at(s, id).iconColor === null);
  await hush.open(fixtures.otherUrl("/declared?again"));
  await hush.waitFor("the second declared page's pick ended", s => s.page?.title === "Declared?again" && at(s, id)?.iconPicked);
  expect(fixtures.otherAsks("/gone.svg")).toBe(1);
  await hush.key("r", "cmd", "shift");
  s = await hush.waitFor("the reload's pick ended", s => fixtures.otherAsks("/gone.svg") === 2 && at(s, id)?.iconPicked);
  expect(at(s, id).iconColor).toBeNull();
});

test("a same-site page that names no icon keeps the row's icon from its commit until its pick ends, then shows none", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  await hush.open(fixtures.url("/icons-a"));
  let s = await hush.waitFor("the red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  // The other port holds its /favicon.ico, so the reads fall inside the plain page's pick.
  fixtures.holdIcons();
  await hush.open(fixtures.otherUrl("/plain?kept"));
  s = await hush.waitFor("the plain page", s => s.page?.title === "Plain?kept");
  expect([near(at(s, id)?.iconColor, [255, 0, 0]), at(s, id)?.iconPicked]).toEqual([true, false]);
  s = await hush.waitFor("its /favicon.ico held", () => fixtures.iconsHeld() > 0);
  // The pick waits for the icon's fetch, so every read falls inside it.
  for (let read = 0; read < 4; read++, s = await hush.state()) {
    const row = at(s, id);
    expect([near(row.iconColor, [255, 0, 0]), row.iconPicked]).toEqual([true, false]);
  }
  fixtures.releaseIcons();
  await hush.waitFor("no icon once the plain page's pick ends", s => at(s, id)?.iconPicked && at(s, id).iconColor === null);
});

// Chromium fails a load that a newer load replaced and commits no error page for it, so the row keeps its icon.
test("a same-address load that a newer load replaces keeps the row's icon and the pick running until the newer load ends", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  await hush.open(fixtures.url("/icons-a"));
  let s = await hush.waitFor("the red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  // The page never ends its load, so its pick runs on and the row keeps the same-site icon.
  await hush.open(fixtures.url("/replaced"));
  await hush.waitFor("the first load", s => s.page?.title === "Replaced 1" && s.page.loading);
  fixtures.holdReplaced(2);
  await hush.open(fixtures.url("/replaced"));
  await hush.waitFor("the second load held", () => fixtures.replacedHeld() === 1);
  await hush.open(fixtures.url("/replaced"));
  // The turn after the second load's failure comes while the third load is still provisional, so the third load waits too and no commit can hide that turn.
  s = await hush.waitFor("the third load held", () => fixtures.replacedHeld() === 2);
  for (let read = 0; read < 3; read++, s = await hush.state()) expect([near(at(s, id)?.iconColor, [255, 0, 0]), at(s, id)?.iconPicked]).toEqual([true, false]);
  fixtures.releaseReplaced();
  s = await hush.waitFor("the third load", s => s.page?.title === "Replaced 3" && s.page.loading);
  for (let read = 0; read < 3; read++, s = await hush.state()) expect([near(at(s, id)?.iconColor, [255, 0, 0]), at(s, id)?.iconPicked]).toEqual([true, false]);
  await hush.key(".", "cmd");
  await hush.waitFor("no icon once the stop ends the pick", s => at(s, id)?.iconPicked && at(s, id).iconColor === null);
});

test("a page that is only a video names its row after the file, percent-decoded, the way Safari does", async () => {
  const space = (await hush.state()).space;
  const video = fixtures.url("/clips/Big%20Clip.webm");
  await hush.open(video);
  const s = await hush.waitFor("the video's row", s => s.page?.url === video && s.tabs[space].open.find((t: any) => t.id === s.tabs[space].active)?.url === video);
  const id = s.tabs[space].active;
  const named = await hush.waitFor("the file's name on the row", s => s.sidebar.rows.find((r: any) => r.id === id)?.title === "Big Clip.webm");
  expect(named.tabs[space].open.find((t: any) => t.id === id).title).toBe("Big Clip.webm");
});

test("a same-site commit keeps the row's icon until the new page's icon lands, with no read between them that shows none", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
  hush = await Hush.launch("tabs-wait", { args: launchArgs() });
  const space = (await hush.waitFor("the start tab", s => s.page?.title === "Hello")).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  await hush.newTab(on("icona.test", "/icons-a"));
  let s = await hush.waitFor("site A's red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  fixtures.holdIcons();
  await hush.open(on("icona.test", "/icons-gold"));
  s = await hush.waitFor("the gold page with its icon held", s => s.page?.title === "Icons gold" && !s.page.loading && fixtures.iconsHeld() > 0);
  for (let read = 0; read < 4; read++, s = await hush.state()) expect(near(at(s, id)?.iconColor, [255, 0, 0])).toBe(true);
  fixtures.releaseIcons();
  for (const end = Date.now() + 10_000; Date.now() < end; ) {
    s = await hush.state();
    expect(at(s, id)?.iconColor).not.toBeNull();
    if (near(at(s, id).iconColor, [255, 215, 0])) break;
  }
  expect(near(at(s, id)?.iconColor, [255, 215, 0])).toBe(true);
});

test("a same-site load that fails ends the pick at once with no icon and fetches nothing for its error page", async () => {
  const space = (await hush.state()).space;
  const at = (s: any, id: string) => s.tabs[space].open.find((t: any) => t.id === id);
  await hush.open(fixtures.url("/icons-a"));
  let s = await hush.waitFor("the red icon", s => s.page?.title === "Icons A" && near(at(s, s.tabs[space].active)?.iconColor, [255, 0, 0]));
  const id = s.tabs[space].active;
  await hush.open(fixtures.dropUrl("/gone"));
  await hush.waitFor("no icon once the failed load ends the pick", s => at(s, id)?.url === fixtures.dropUrl("/gone") && at(s, id).iconPicked && at(s, id).iconColor === null);
  expect(fixtures.dropAsks("/favicon.ico")).toBe(0);
});
