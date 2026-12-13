import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S61 screen size mode: Ctrl+Cmd+R puts the shown tab in a frame of a picked size inside its page card, the page sees that width,
// the size list, the width and height fields, Rotate and the edge handles change it, and the mode follows the tab through a switch,
// a sleep and a navigation until Done ends it.
const fixtures = serveFixtures();
const sleepFixtures = fixtures;
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("screensize", { args: ["--hush-url", fixtures.url("/screen"), "--hush-sleep-after", "1"] });
  await hush.waitFor("the screen page", s => s.page?.title === "Screen" && !s.page.loading);
});

afterAll(async () => {
  sleepFixtures.stop();
  if (hush?.alive()) expectQuit(await hush.quit());
  hush?.dropProfile();
});

const active = async () => {
  const s = await hush.state();
  const entry = (await hush.listPages()).find((p: any) => p.tab === s.tabs.general.active) as any;
  return { s, entry };
};
const sees = (): Promise<[number, number]> => hush.page().evaluate(() => [innerWidth, innerHeight]);
const inside = (inner: any, outer: any) => inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.x + inner.w <= outer.x + outer.w + 0.5 && inner.y + inner.h <= outer.y + outer.h + 0.5;

let loadId: number;
const sameLoad = async () => expect(await hush.page().evaluate(() => (window as any).loadId)).toBe(loadId);

test("Ctrl+Cmd+R opens the Phone size, the page sees 390 wide, and the frame sits centred in the page's card", async () => {
  const before = await hush.state();
  loadId = await hush.page().evaluate(() => (window as any).loadId);
  await hush.key("r", "ctrl", "cmd");
  const s = await hush.waitFor("the size bar", s => s.screenBar && s.screenBar.width.text === "390");
  const { entry } = await active();
  expect(entry.screen).toMatchObject({ w: 390, h: 844, choice: "fit", agent: false });
  expect(s.panes[0].frame).toEqual(before.panes[0].frame);
  expect(inside(entry.screen.view, s.panes[0].frame)).toBe(true);
  const view = entry.screen.view;
  const host = s.panes[0].frame;
  expect(Math.abs(view.x + view.w / 2 - (host.x + host.w / 2))).toBeLessThan(1.5);
  const [w, h] = await sees();
  expect(w).toBe(390);
  expect(Math.abs(h - 844)).toBeLessThanOrEqual(1);
  expect(await hush.page().evaluate(() => matchMedia("(max-width: 390px)").matches)).toBe(true);
  await sameLoad();
  expect(s.screenBar.frame.y).toBeGreaterThanOrEqual(host.y - 0.5);
  expect(view.y).toBeGreaterThanOrEqual(s.screenBar.frame.y + s.screenBar.frame.h - 0.5);
  await hush.capture("screen-phone");
});

test("the list, the fields, Rotate and the handles change the size, and 100% shows the page at zoom 1", async () => {
  let { s } = await active();
  const list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], "Tablet");
  await hush.waitFor("820 wide", s => s.screenBar?.width.text === "820");
  expect((await sees())[0]).toBe(820);
  await sameLoad();

  s = await hush.state();
  await hush.click(...center(s.screenBar.width.frame));
  await hush.key("a", "cmd");
  await hush.type("500");
  await hush.key("return");
  await hush.waitFor("500 wide", s => s.screenBar?.width.text === "500");
  expect((await sees())[0]).toBe(500);
  await sameLoad();

  s = await hush.state();
  const height = Number(s.screenBar.height.text);
  const right = center(s.screenBar.handles.right);
  await hush.drag(right, [right[0] - 60, right[1]]);
  const dragged = await hush.waitFor("a narrower page", s => s.screenBar && Number(s.screenBar.width.text) < 500);
  const width = Number(dragged.screenBar.width.text);
  expect(width).toBeGreaterThan(350);
  expect(Number(dragged.screenBar.height.text)).toBe(height);
  expect((await sees())[0]).toBe(width);
  await sameLoad();

  const rotate = center(dragged.screenBar.rotate);
  await hush.click(...rotate);
  await hush.waitFor("the numbers swapped", s => s.screenBar && Number(s.screenBar.width.text) === height && Number(s.screenBar.height.text) === width);

  s = await hush.state();
  const fit = center(s.screenBar.fit.frame);
  await hush.menu(fit[0], fit[1], "100%");
  const full = await hush.waitFor("zoom 1", async s => s.screenBar != null);
  const { entry } = await active();
  expect(entry.screen.choice).toBe("actual");
  expect(entry.screen.zoom).toBe(1);
  await sameLoad();
  await hush.capture("screen-actual");
});

test("the Phone user agent switch reloads the page once with an iPhone agent, and switching it off reloads it as a Mac again", async () => {
  expect(await hush.page().evaluate(() => navigator.userAgent)).not.toContain("iPhone");
  let s = await hush.state();
  await hush.click(...center(s.screenBar.agent.frame));
  await hush.waitFor("the Phone agent on", s => s.screenBar?.agent.on && s.page && !s.page.loading);
  await hush.waitFor("an iPhone page", async () => (await hush.page().evaluate(() => navigator.userAgent)).includes("iPhone"));
  const reloaded = await hush.page().evaluate(() => (window as any).loadId);
  expect(reloaded).not.toBe(loadId);
  loadId = reloaded;
  await hush.click(...center((await hush.state()).screenBar.rotate));
  await Bun.sleep(300);
  await sameLoad();
  s = await hush.state();
  await hush.click(...center(s.screenBar.agent.frame));
  await hush.waitFor("a Mac page", async () => !(await hush.page().evaluate(() => navigator.userAgent)).includes("iPhone"));
  loadId = await hush.page().evaluate(() => (window as any).loadId);
  await hush.click(...center((await hush.state()).screenBar.rotate));
  await Bun.sleep(300);
  await sameLoad();
});

test("Zoom In is dim in the mode, and the Developer bar's button and the menu item carry the shortcut", async () => {
  const s = await hush.state();
  expect((await hush.mainMenu("View")).dim).toEqual(expect.arrayContaining(["Zoom In", "Zoom Out", "Actual Size"]));
  const developer = await hush.mainMenu("View > Developer");
  expect(developer.checked).toContain("Screen Size");
  expect(developer.dim).not.toContain("Screen Size");
  expect(s.tips).toContainEqual(["Screen Size", "Screen Size ⌃⌘R"]);
});

test("the mode stays through a tab switch, a sleep and its wake, and a navigation to another page", async () => {
  const { entry: first } = await active();
  const { w, h } = first.screen;
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second");
  expect((await hush.state()).screenBar).toBeNull();
  const s = await hush.state();
  const id = s.tabs.general.open.find((t: any) => t.title === "Screen").id;
  await hush.waitFor("Screen asleep", s => s.tabs.general.open.find((t: any) => t.id === id)?.life === "discarded", 20000);
  await hush.click(...center(row(s, id).frame));
  await hush.waitFor("Screen awake", s => s.page?.title === "Screen" && !s.page.loading && s.screenBar != null);
  let { entry } = await active();
  expect(entry.screen).toMatchObject({ w, h });
  expect((await sees())[0]).toBe(w);

  await hush.open(fixtures.url("/hello"));
  await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading && s.screenBar != null);
  ({ entry } = await active());
  expect(entry.screen).toMatchObject({ w, h });
  expect((await sees())[0]).toBe(w);
});

test("zooming the same site in another tab changes its site zoom but not the frame, and hiding the sidebar leaves the page's width alone", async () => {
  const { entry: before } = await active();
  const { w, h } = before.screen;
  const screenTab = (await hush.state()).tabs.general.active;
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second");
  await hush.key("=", "cmd");
  await hush.waitFor("Second zoomed", s => s.page?.zoom > 1);
  const s = await hush.state();
  await hush.click(...center(row(s, screenTab).frame));
  await hush.waitFor("the screen tab", s => s.tabs.general.active === screenTab && s.screenBar != null);
  const { entry } = await active();
  expect(entry.screen).toMatchObject({ w, h });
  expect((await sees())[0]).toBe(w);
  await hush.key("s", "cmd");
  await Bun.sleep(500);
  expect((await sees())[0]).toBe(w);
  await hush.key("s", "cmd");
  await Bun.sleep(500);
  expect((await sees())[0]).toBe(w);
});

test("at 100% a frame past its room scrolls with Option and the wheel, and a plain wheel over a page that can't scroll leaves it", async () => {
  let s = await hush.state();
  const list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], "Desktop");
  await hush.waitFor("the desktop size", s => s.screenBar?.width.text === "1440");
  s = await hush.state();
  const fit = center(s.screenBar.fit.frame);
  await hush.menu(fit[0], fit[1], "100%");
  s = await hush.waitFor("the frame bigger than the room", async s => s.screenBar != null);
  const { entry } = await active();
  const view = entry.screen.view;
  const before = view;
  await hush.wheel(view.x + 40, view.y + 200, 0, { dy: -3 });
  await Bun.sleep(300);
  const after = (await active()).entry.screen.view;
  expect(after.y).toBe(before.y);
  await hush.wheel(view.x + 40, view.y + 200, 0, { dy: -3, option: true });
  await Bun.sleep(300);
  const moved = (await active()).entry.screen.view;
  expect(moved.y).not.toBe(before.y);
  expect(Math.abs(moved.y - before.y)).toBeLessThanOrEqual(900 - 692 + 1);
  expect(moved.x).toBe(before.x);
});

test("the find bar opens below the size bar", async () => {
  await hush.key("f", "cmd");
  const s = await hush.waitFor("the find bar", s => s.find?.shown);
  expect(s.find.frame.y).toBeGreaterThanOrEqual(s.screenBar.frame.y + s.screenBar.frame.h - 0.5);
  await hush.key("escape");
});

test("Done restores the full frame and the site's zoom, and a relaunch brings the tab back with no mode", async () => {
  const s = await hush.state();
  const host = s.panes[0].frame;
  await hush.click(...center(s.screenBar.done));
  const done = await hush.waitFor("the bar gone", s => s.screenBar == null);
  const { entry } = await active();
  expect(entry.screen).toBeNull();
  expect(entry.zoom).toBeCloseTo(1.1, 5);
  expect(entry.frame).toEqual(host);
  expect((await sees())[0]).toBeGreaterThan(900);
  expect((await hush.mainMenu("View")).dim).not.toContain("Zoom In");
  expect((await hush.mainMenu("View > Developer")).checked).not.toContain("Screen Size");

  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the bar again", s => s.screenBar != null);
  const dir = hush.dir;
  expectQuit(await hush.quit());
  hush = await Hush.launch("screensize", { dir, args: ["--hush-sleep-after", "1", "--hush-restored-awake"] });
  const back = await hush.waitFor("the tab back", s => s.page?.title === "Hello" && !s.page.loading);
  expect(back.screenBar).toBeNull();
  expect((await active()).entry.screen).toBeNull();
});
