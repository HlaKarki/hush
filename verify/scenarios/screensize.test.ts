import { afterAll, beforeAll, expect, test } from "bun:test";
import { copyFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { Mcp } from "../lib/mcp";
import { agentClick, lendShownToAct } from "../lib/lent";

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

// HUSH_SIZE_SHOTS names a folder that gets a copy of each capture a scenario keeps, since the run folder is deleted.
const keep = async (label: string, name: string) => {
  const path = await hush.capture(label);
  const folder = process.env.HUSH_SIZE_SHOTS;
  if (folder) {
    mkdirSync(folder, { recursive: true });
    copyFileSync(path, join(folder, `${name}.png`));
  }
};

let density = 2;

// Capture's area drag across the whole shown frame, and the image it copies.
async function captureWhole() {
  await hush.key("2", "cmd", "shift");
  let s = await hush.waitFor("the capture bar", s => s.capture?.label === "Click a part or drag an area to capture" && s.capture.focused);
  const layer = s.capture.frame;
  const from: [number, number] = [layer.x + 1, layer.y + 1];
  const to: [number, number] = [layer.x + layer.w, layer.y + layer.h];
  await hush.drag(from, to, { release: false });
  await hush.drag(to, to, { press: false });
  s = await hush.waitFor("the copied toast", s => s.capture === null && s.toast?.text === "Copied capture");
  return { image: s.clipboardImage, layer };
}

// Capture's click on a part of the page, and the image it copies.
async function captureClick(dx: number, dy: number) {
  await hush.key("2", "cmd", "shift");
  let s = await hush.waitFor("the capture bar", s => s.capture?.label === "Click a part or drag an area to capture" && s.capture.focused);
  const layer = s.capture.frame;
  await hush.click(layer.x + dx, layer.y + dy);
  s = await hush.waitFor("the copied toast", s => s.capture === null && s.toast?.text === "Copied capture");
  return s.clipboardImage;
}

let loadId: number;
const sameLoad = async () => expect(await hush.page().evaluate(() => (window as any).loadId)).toBe(loadId);

test("Ctrl+Cmd+R opens the Phone size, the page sees 390 wide, and the frame sits centred in the page's card", async () => {
  const before = await hush.state();
  density = await hush.page().evaluate(() => devicePixelRatio);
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
  await keep("screen-phone", "phone");
});

test("Capture in Phone gives the picked width times the screen's density, not the width it shows", async () => {
  const { image, layer } = await captureWhole();
  expect(layer.w).toBeLessThan(390);
  expect(Math.abs(image.width - 390 * density)).toBeLessThanOrEqual(density);
  expect(Math.abs(image.height - 844 * density)).toBeLessThanOrEqual(density * 2);
});

test("on a lent tab in the mode Claude's click lands on the button, and a click on the size bar leaves the tab lent", async () => {
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    const name = await lendShownToAct(hush);
    await agentClick(mcp, name, "#count");
    const read = await mcp.tool("execute", { task: name, code: `return await page.evaluate(() => document.getElementById("count").textContent)` });
    expect(read.text).toStartWith("value: Count 1");
    const s = await hush.state();
    await hush.click(...center(s.screenBar.width.frame));
    await Bun.sleep(settle);
    expect((await hush.state()).lends).toHaveLength(1);
    await hush.key("escape");
    await hush.key("l", "cmd", "shift");
    await hush.waitFor("the lend ended", s => s.lends.length === 0);
  } finally {
    expect(await mcp.close()).toBe(0);
  }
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

// At 100% a Desktop frame runs past the room both ways, so a wheel the page doesn't use is the frame's to scroll.
async function pastRoom(shot = false) {
  let s = await hush.state();
  const list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], "Desktop");
  await hush.waitFor("the desktop size", s => s.screenBar?.width.text === "1440");
  if (shot) await keep("screen-desktop", "desktop");
  s = await hush.state();
  const fit = center(s.screenBar.fit.frame);
  await hush.menu(fit[0], fit[1], "100%");
  await hush.waitFor("100%", s => s.screenBar?.fit.title === "100%");
}
// A check that something stayed put can only wait, so it waits this long for a late event to move it.
const settle = 400;
async function until<T>(what: string, read: () => Promise<T>, done: (value: T) => boolean, ms = 10000): Promise<T> {
  const end = performance.now() + ms;
  for (;;) {
    const value = await read();
    if (done(value)) return value;
    if (performance.now() > end) throw new Error(`timed out waiting for ${what}, last ${JSON.stringify(value)}`);
    await Bun.sleep(50);
  }
}
const shown = async () => (await active()).entry.screen.view;
const scrollY = () => hush.page().evaluate(() => scrollY);

test("at 100% a wheel over a page that can't scroll moves the frame", async () => {
  await pastRoom(true);
  const view = await shown();
  await hush.wheel(view.x + 40, view.y + 200, 0, { dy: -3 });
  const after = await until("the frame to move", shown, v => v.y !== view.y);
  expect(Math.abs(after.y - view.y)).toBeLessThanOrEqual(900 - 692 + 1);
  expect(after.x).toBe(view.x);
});

test("on a tall page the wheel scrolls the page and the frame stays, and at the page's end the frame moves", async () => {
  await hush.open(fixtures.url("/screen-scroll"));
  await hush.waitFor("the scroll page", s => s.page?.title === "Scroll" && !s.page.loading && s.screenBar != null);
  await pastRoom();
  const view = await shown();
  await hush.wheel(view.x + 400, view.y + 400, 0, { dy: -3 });
  await until("the page to scroll", scrollY, y => y !== 0);
  await Bun.sleep(settle);
  expect(await shown()).toEqual(view);
  for (let i = 0; i < 40 && (await scrollY()) < 2100 - 1; i++) await hush.wheel(view.x + 400, view.y + 400, 0, { dy: -30, count: 4 });
  expect(await scrollY()).toBeGreaterThanOrEqual(2100 - 1);
  await hush.wheel(view.x + 400, view.y + 400, 0, { dy: -30, count: 4 });
  await until("the frame to move at the page's end", shown, v => v.y !== view.y);
});

test("a wheel over an inner pane scrolls the pane and the frame stays", async () => {
  await hush.page().evaluate(() => { scrollTo(0, 0); document.getElementById("pane")!.scrollTop = 0; });
  const view = await shown();
  await hush.wheel(view.x + 100, view.y + 450, 0, { dy: -3 });
  await until("the pane to scroll", () => hush.page().evaluate(() => document.getElementById("pane")!.scrollTop), top => top !== 0);
  await Bun.sleep(settle);
  expect(await scrollY()).toBe(0);
  expect(await shown()).toEqual(view);
});

test("a sideways two finger scroll moves the frame and never goes Back", async () => {
  const before = await active();
  const view = before.entry.screen.view;
  await hush.swipe(view.x + 400, view.y + 400, -300);
  const after = await until("the frame to move sideways", active, a => a.entry.screen.view.x !== view.x);
  expect(after.entry.url).toBe(before.entry.url);
  expect(after.entry.commits).toBe(before.entry.commits);
  await hush.swipe(view.x + 400, view.y + 400, 300);
  await Bun.sleep(settle);
  expect((await active()).entry.url).toBe(before.entry.url);
});

test("Capture with the frame scrolled at 100% still gives the picked width", async () => {
  const before = await shown();
  const { image, layer } = await captureWhole();
  expect(layer.w).toBeLessThan(1440);
  const { entry } = await active();
  expect(entry.screen.zoom).toBe(1);
  expect(Math.abs(image.width - layer.w * density)).toBeLessThanOrEqual(density);
  expect(Math.abs(image.height - layer.h * density)).toBeLessThanOrEqual(density);
  expect(await shown()).toEqual(before);
  await keep("screen-scrolled-100", "scrolled-100");
});

test("a click that boxes a part as wide as the frame, with the frame scrolled at 100%, gives the picked width", async () => {
  const before = await shown();
  const image = await captureClick(300, 20);
  expect(Math.abs(image.width - 1440 * density)).toBeLessThanOrEqual(density);
  expect(Math.abs(image.height - 340 * density)).toBeLessThanOrEqual(density);
  expect(await shown()).toEqual(before);
});

test("the find bar opens below the size bar", async () => {
  await hush.key("f", "cmd");
  const s = await hush.waitFor("the find bar", s => s.find?.shown);
  expect(s.find.frame.y).toBeGreaterThanOrEqual(s.screenBar.frame.y + s.screenBar.frame.h - 0.5);
  await keep("screen-find", "find-under-bar");
  await hush.key("escape");
});

test("in the narrowest split pane every shown control sits inside the pane, and the dropped ones move into the list", async () => {
  for (const [path, title] of [["/third", "Third"], ["/hello", "Hello"]]) {
    await hush.newTab(fixtures.url(path));
    await hush.waitFor(title, s => s.page?.title === title);
  }
  let s = await hush.waitFor("four tabs listed", s => s.tabs.general.open.length >= 4 && s.tabs.general.open.every((t: any) => t.title));
  const id = (title: string) => s.tabs.general.open.find((t: any) => t.title === title).id;
  let panes = 1;
  for (const title of ["Scroll", "Second", "Third"]) {
    await hush.click(...center(row(s, id(title)).frame), "left", 1, ["opt"]);
    panes++;
    s = await hush.waitFor(`${title} in the split`, x => x.panes.length === panes);
  }
  const mine = s.panes.find((p: any) => p.tab === id("Scroll"));
  await hush.click(...center(mine.frame));
  s = await hush.waitFor("the screen pane focused", s => s.panes.find((p: any) => p.focused)?.tab === id("Scroll") && s.screenBar != null);
  const pane = s.panes.find((p: any) => p.focused).frame;
  expect(pane.w).toBeLessThan(300);
  const bar = s.screenBar;
  const pieces = [bar.width.frame, bar.height.frame, bar.list.frame, bar.fit.frame, bar.rotate, bar.agent.frame, bar.done];
  const shownPieces = pieces.filter(f => f != null);
  expect(shownPieces.length).toBeGreaterThan(0);
  for (const f of shownPieces) expect(inside(f, pane)).toBe(true);
  const dropped = pieces.length - shownPieces.length;
  expect(dropped).toBeGreaterThan(0);
  if (bar.rotate == null) expect(bar.items).toContain("Rotate");
  if (bar.fit.frame == null) expect(bar.items).toEqual(expect.arrayContaining(["Fit", "100%"]));
  if (bar.agent.frame == null) expect(bar.items).toContain("Phone User Agent");
  expect(inside((await active()).entry.screen.shown, pane)).toBe(true);
  await keep("screen-narrow-split", "narrow-split");
  await hush.key("escape");
});

test("a sidebar toggle refits the pane's bar and frame inside the pane", async () => {
  const focused = (s: any) => s.panes.find((p: any) => p.focused).frame;
  const first = focused(await hush.state());
  for (const resized of [(w: number) => w !== first.w, (w: number) => w === first.w]) {
    await hush.key("s", "cmd");
    await hush.waitFor("the pane to resize", s => resized(focused(s).w));
    await Bun.sleep(settle);
    const now = await hush.state();
    expect(inside(now.screenBar.frame, focused(now))).toBe(true);
    expect(inside((await active()).entry.screen.shown, focused(now))).toBe(true);
  }
});

test("Done restores the full frame and the site's zoom, and a relaunch brings the tab back with no mode", async () => {
  const s = await hush.state();
  const host = s.panes.find((p: any) => p.focused).frame;
  await hush.click(...center(s.screenBar.done));
  const done = await hush.waitFor("the bar gone", s => s.screenBar == null);
  const { entry } = await active();
  expect(entry.screen).toBeNull();
  expect(entry.zoom).toBeCloseTo(1.1, 5);
  expect(entry.frame).toEqual(host);
  expect(Math.abs((await sees())[0] - host.w / 1.1)).toBeLessThan(2);
  expect((await hush.mainMenu("View")).dim).not.toContain("Zoom In");
  expect((await hush.mainMenu("View > Developer")).checked).not.toContain("Screen Size");

  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the bar again", s => s.screenBar != null);
  const dir = hush.dir;
  expectQuit(await hush.quit());
  hush = await Hush.launch("screensize", { dir, args: ["--hush-sleep-after", "1", "--hush-restored-awake"] });
  const back = await hush.waitFor("the tab back", s => s.page?.title === "Scroll" && !s.page.loading);
  expect(back.screenBar).toBeNull();
  expect((await active()).entry.screen).toBeNull();
});
