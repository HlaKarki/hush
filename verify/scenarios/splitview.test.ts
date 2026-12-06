import { afterAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S37 split view: Arc's Split View shows up to 4 tabs side by side, each in its own card. Option+click on a tab, the
// row menu's Open in Split View, Cmd+Return on a command bar row or Ctrl+Shift+= through the bar adds one beside the shown tab, Option+click on
// the shown tab splits it with a copy, the page menu's Open Link in Split View opens a link beside its page, and a tab
// dragged from the sidebar onto the page splits in on the side it's dropped. A click
// in a pane or Ctrl+Shift+[ ] 1 to 4 focuses it, Cmd+W and a cell's X close a pane, Option+click, Ctrl+Shift+- and
// Separate All Tabs take tabs back out, and a split survives a relaunch. A cell too narrow for both its title and its X
// shows the X only under the pointer, and its title as its tooltip while the X hides it.
const fixtures = serveFixtures();
let hush: Hush;
let dir: string;
const ids: Record<string, string> = {};

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) await quitClean();
  hush?.dropProfile();
});

async function quitClean() {
  const quit = await hush.quit();
  expectQuit(quit);
}

const general = (s: any) => s.tabs.general;
const paneTabs = (s: any) => (s.panes ?? []).map((p: any) => p.tab);
const focused = (s: any) => s.panes.find((p: any) => p.focused)?.tab;
const cell = (s: any, name: string) => row(s, ids[name]);
const tabRows = (s: any) => s.commandBar.rows.filter((r: any) => r.target.tab).map((r: any) => r.target.tab);

async function splitKey(key: string) {
  await hush.key(key, "ctrl", "shift");
  await hush.flags();
}

function sideBySide(s: any) {
  const frames = s.panes.map((p: any) => p.frame);
  for (const [i, f] of frames.entries()) {
    expect(f).not.toBeNull();
    if (i === 0) continue;
    const prev = frames[i - 1];
    expect(f.x - (prev.x + prev.w)).toBe(8);
    expect(f.y).toBe(prev.y);
    expect(f.h).toBe(prev.h);
    expect(Math.abs(f.w - prev.w)).toBeLessThanOrEqual(2);
  }
}

test("Option+click on a tab shows it beside the shown tab, both pages side by side", async () => {
  hush = await Hush.launch("split", { args: ["--hush-url", fixtures.url("/second")] });
  dir = hush.dir;
  await hush.waitFor("Second", s => s.page?.title === "Second");
  for (const [path, title] of [["/third", "Third"], ["/hello", "Hello"], ["/find", "Find"], ["/form", "Form"]]) {
    await hush.newTab(fixtures.url(path));
    await hush.waitFor(title, s => s.page?.title === title);
  }
  let s = await hush.waitFor("five tabs listed", s => general(s).open.length === 5 && general(s).open.every((t: any) => t.title));
  for (const tab of general(s).open) ids[tab.title] = tab.id;

  await hush.click(...center(cell(s, "Find").frame), "left", 1, ["opt"]);
  s = await hush.waitFor("a split of Form and Find", s => paneTabs(s).length === 2);
  expect(general(s).splits).toEqual([[ids.Form, ids.Find]]);
  expect(general(s).active).toBe(ids.Find);
  expect(paneTabs(s)).toEqual([ids.Form, ids.Find]);
  expect(focused(s)).toBe(ids.Find);
  expect(s.page.title).toBe("Find");
  sideBySide(s);
  expect(cell(s, "Form").frame.y).toBe(cell(s, "Find").frame.y);
  expect(cell(s, "Find").frame.x).toBeGreaterThan(cell(s, "Form").frame.x);
});

test("the row menu adds a third pane, and a click in a pane focuses its tab", async () => {
  let s = await hush.state();
  await hush.menu(...center(cell(s, "Hello").frame), "Open in Split View");
  s = await hush.waitFor("Hello in the split", s => paneTabs(s).length === 3);
  expect(general(s).splits).toEqual([[ids.Form, ids.Find, ids.Hello]]);
  expect(general(s).open.map((t: any) => t.title)).toEqual(["Second", "Third", "Form", "Find", "Hello"]);
  expect(focused(s)).toBe(ids.Hello);
  sideBySide(s);
  expect(cell(s, "Hello")).toMatchObject({ closeShown: false, titleShown: true, tip: null });
  await hush.hover(...center(cell(s, "Hello").frame));
  expect(cell(await hush.state(), "Hello")).toMatchObject({ closeShown: true, titleShown: false, tip: "Hello" });
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  await hush.waitFor("Hello's X gone with the pointer", s => !cell(s, "Hello").closeShown && cell(s, "Hello").titleShown);
  await hush.capture("split");

  await hush.click(...center(s.panes[0].frame));
  s = await hush.waitFor("Form focused", s => general(s).active === ids.Form && focused(s) === ids.Form);
  expect(s.page.title).toBe("Form");
  expect(paneTabs(s)).toEqual([ids.Form, ids.Find, ids.Hello]);
});

test("Cmd+W closes the focused pane, and a cell's X closes another, with the split's rows landing at once", async () => {
  // A cell takes its new width at once and only positions glide, so a close that changes a split lands without a fold.
  const folds = (s: any) => s.motion.filter((m: any) => m.view === "closeShift" || m.view === "closeRow");
  const before = await hush.state();
  await hush.call("debug.motion", { clear: true });
  await hush.key("w", "cmd");
  let s = await hush.waitFor("Form closed", s => paneTabs(s).length === 2 && s.counts.pages === before.counts.pages - 1);
  expect(folds(s)).toEqual([]);
  expect(general(s).splits).toEqual([[ids.Find, ids.Hello]]);
  expect(general(s).active).toBe(ids.Find);
  expect(focused(s)).toBe(ids.Find);
  sideBySide(s);

  await hush.click(...center(cell(s, "Hello").frame));
  s = await hush.waitFor("Hello focused", s => focused(s) === ids.Hello && cell(s, "Hello").closeShown);
  await hush.click(...center(cell(s, "Hello").close));
  s = await hush.waitFor("Hello closed", s => paneTabs(s).length === 1 && !general(s).open.some((t: any) => t.id === ids.Hello));
  expect(folds(s)).toEqual([]);
  expect(general(s).splits).toEqual([]);
  expect(general(s).active).toBe(ids.Find);
  expect(s.page.title).toBe("Find");
});

test("Option+click grows a split and takes a tab back out, and Separate All Tabs ends it", async () => {
  let s = await hush.state();
  await hush.click(...center(cell(s, "Third").frame), "left", 1, ["opt"]);
  s = await hush.waitFor("Third beside Find", s => paneTabs(s).length === 2);
  await hush.click(...center(cell(s, "Second").frame), "left", 1, ["opt"]);
  s = await hush.waitFor("Second in the split", s => paneTabs(s).length === 3);
  expect(general(s).splits).toEqual([[ids.Find, ids.Third, ids.Second]]);

  await hush.click(...center(cell(s, "Third").frame), "left", 1, ["opt"]);
  s = await hush.waitFor("Third out", s => paneTabs(s).length === 2);
  expect(general(s).splits).toEqual([[ids.Find, ids.Second]]);
  expect(general(s).open.map((t: any) => t.title)).toEqual(["Find", "Second", "Third"]);
  expect(paneTabs(s)).toEqual([ids.Find, ids.Second]);

  await hush.menu(...center(cell(s, "Find").frame), "Separate All Tabs");
  s = await hush.waitFor("the split gone", s => paneTabs(s).length === 1 && general(s).splits.length === 0);
  expect(paneTabs(s)).toEqual([general(s).active]);
  expect(s.panes[0].frame.w).toBeGreaterThan(cell(s, "Find").frame.w);
});

test("a split survives a relaunch", async () => {
  let s = await hush.state();
  await hush.click(...center(cell(s, "Third").frame), "left", 1, ["opt"]);
  await hush.waitFor("Second and Third split", s => general(s).splits.length === 1 && paneTabs(s).length === 2);
  await quitClean();

  hush = await Hush.launch("split", { dir, args: ["--hush-url", fixtures.url("/second")] });
  s = await hush.waitFor("the split restored", s => paneTabs(s).length === 2 && s.panes.every((p: any) => p.frame));
  expect(general(s).splits).toEqual([[ids.Second, ids.Third]]);
  expect(paneTabs(s)).toEqual([ids.Second, ids.Third]);
  expect(general(s).active).toBe(ids.Third);
  sideBySide(s);
  // Find had a page at the quit too, so it comes back beside them, and --hush-restored-awake keeps it from sleeping here.
  await hush.waitFor("both panes loaded", s => ["Second", "Third"].every(title => general(s).open.some((t: any) => t.loaded && t.title === title)));
});

test("Cmd+Return and Ctrl+Shift keys add through the command bar, move between panes and take one out", async () => {
  await hush.key("t", "cmd");
  let s = await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type(fixtures.url("/menu"));
  await hush.waitFor("the typed row", s => s.commandBar.rows[0]?.target.url === fixtures.url("/menu"));
  await hush.key("return", "cmd");
  s = await hush.waitFor("Menu in the split", s => paneTabs(s).length === 3 && s.page?.title === "Menu");
  ids.Menu = focused(s);
  expect(general(s).splits).toEqual([[ids.Second, ids.Third, ids.Menu]]);
  expect(general(s).active).toBe(ids.Menu);
  sideBySide(s);

  await splitKey("=");
  s = await hush.waitFor("the bar in split mode", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  expect(s.commandBar.placeholder).toBe("Add to Split View");
  await hush.type("Third");
  s = await hush.waitFor("rows for Third", s => s.commandBar.text === "Third" && s.commandBar.rows.length > 0);
  expect(tabRows(s)).toEqual([]);
  await hush.key("a", "cmd");
  await hush.type("Find");
  s = await hush.waitFor("Find's tab row", s => tabRows(s).includes(ids.Find));
  await hush.click(...center(s.commandBar.rows.find((r: any) => r.target.tab === ids.Find).frame));
  s = await hush.waitFor("four panes", s => paneTabs(s).length === 4 && !s.commandBar.shown);
  expect(general(s).splits).toEqual([[ids.Second, ids.Third, ids.Menu, ids.Find]]);
  expect(focused(s)).toBe(ids.Find);
  sideBySide(s);
  await hush.capture("four");

  await splitKey("=");
  s = await hush.waitFor("the full split's toast", s => s.toast?.shown && s.toast.text === "Split View holds up to 4 tabs");
  expect(s.commandBar.shown).toBe(false);

  await splitKey("]");
  await hush.waitFor("the first pane after wrapping", s => focused(s) === ids.Second && general(s).active === ids.Second);
  await splitKey("[");
  await hush.waitFor("the last pane after wrapping", s => focused(s) === ids.Find);
  await splitKey("3");
  await hush.waitFor("the third pane", s => focused(s) === ids.Menu && s.page?.title === "Menu");

  await splitKey("-");
  s = await hush.waitFor("Menu alone", s => paneTabs(s).length === 1);
  expect(paneTabs(s)).toEqual([ids.Menu]);
  expect(general(s).splits).toEqual([[ids.Second, ids.Third, ids.Find]]);
  expect(general(s).active).toBe(ids.Menu);
});

test("Option+click on the shown tab splits it with a copy, and the page menu opens a link beside it", async () => {
  let s = await hush.state();
  await hush.click(...center(cell(s, "Menu").frame), "left", 1, ["opt"]);
  s = await hush.waitFor("Menu and its copy", s => paneTabs(s).length === 2);
  const copy = focused(s);
  expect(copy).not.toBe(ids.Menu);
  expect(general(s).splits).toContainEqual([ids.Menu, copy]);
  expect(general(s).open.find((t: any) => t.id === copy).url).toEndWith("/menu");
  await hush.waitFor("the copy loaded", s => s.page?.title === "Menu" && !s.page.loading);
  sideBySide(s);
  // The copy shows its cloned title before it draws and Chromium drops a click on a page before its first paint, so the right-click waits for both pages' paint.
  const menus = () => hush.pages().filter(p => p.url().endsWith("/menu"));
  await hush.waitForPage("the copy's page", () => menus().length === 2);
  await Promise.all(menus().map(p => p.evaluate(() => new Promise<void>(done => new PerformanceObserver((list, seen) => {
    if (list.getEntries().some(e => e.name === "first-contentful-paint")) { seen.disconnect(); done() }
  }).observe({ type: "paint", buffered: true })))));

  const pane = s.panes[1].frame;
  await hush.call("debug.pageMenu", { pick: "Open Link in Split View" });
  await hush.click(pane.x + pane.w / 2, pane.y + pane.h / 4, "right");
  s = await hush.waitFor("the link in a third pane", s => paneTabs(s).length === 3 && s.page?.title === "Second" && !s.page.loading);
  const link = focused(s);
  expect(s.pageMenu.picked).toBe("Open Link in Split View");
  expect(s.pageMenu.items).toContain("Open Link in Split View");
  expect(general(s).splits).toContainEqual([ids.Menu, copy, link]);
  expect(general(s).active).toBe(link);
  expect(general(s).open.find((t: any) => t.id === link)).toMatchObject({ opener: copy });
  sideBySide(s);
  await hush.capture("link");
});

test("a tab dragged onto the page shows where it lands and splits in on that side", async () => {
  await hush.newTab(fixtures.url("/hello"));
  let s = await hush.waitFor("Hello", s => s.page?.title === "Hello");
  const dragged = general(s).active;
  await hush.newTab(fixtures.url("/third"));
  s = await hush.waitFor("Third alone", s => s.page?.title === "Third" && paneTabs(s).length === 1);
  const shown = general(s).active;

  const pane = s.panes[0].frame;
  const over: [number, number] = [pane.x + pane.w / 4, pane.y + pane.h / 2];
  await hush.drag(center(row(s, dragged).frame), over, { release: false });
  s = await hush.waitFor("the drop zone", s => s.splitDrop !== null);
  expect(s.splitDrop).toMatchObject({ tab: shown, side: "before" });
  expect(s.splitDrop.frame.x).toBeGreaterThanOrEqual(pane.x);
  expect(s.splitDrop.frame.x + s.splitDrop.frame.w).toBeLessThanOrEqual(pane.x + pane.w / 2);
  expect(general(s).active).toBe(shown);
  await hush.capture("drop");

  await hush.drag(over, [over[0] + 10, over[1]], { press: false });
  s = await hush.waitFor("the dropped tab first in a split", s => paneTabs(s).length === 2 && s.splitDrop === null);
  expect(general(s).splits).toContainEqual([dragged, shown]);
  expect(paneTabs(s)).toEqual([dragged, shown]);
  expect(focused(s)).toBe(dragged);
  sideBySide(s);
});
