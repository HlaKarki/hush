import { afterAll, beforeAll, expect, test } from "bun:test";
import { copyFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { Mcp } from "../lib/mcp";
import { agentClick, lendShownToAct } from "../lib/lent";

// S61 screen size mode: Ctrl+Cmd+R puts the shown tab in a frame of a picked size inside its page card, the page sees that width,
// the size list, the width and height fields, Rotate and the edge handles change it, and the mode follows the tab through a switch,
// a sleep, a navigation, a zoom of its site and a change of its room until Done ends it. The tests run at Fit, so a wrong zoom or a
// missed refit shows in the page's width, and the ones at 100% run last.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("screensize", { args: ["--hush-url", fixtures.url("/screen"), "--hush-sleep-after", "1"] });
  await hush.waitFor("the screen page", s => s.page?.title === "Screen" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) expectQuit(await hush.quit());
  hush?.dropProfile();
});

const active = async () => {
  const s = await hush.state();
  const entry = (await hush.listPages()).find((p: any) => p.tab === s.tabs.general.active) as any;
  return { s, entry };
};
const sees = (): Promise<[number, number]> => hush.page().evaluate(() => [innerWidth, innerHeight]);
const focusedFrame = (s: any) => s.panes.find((p: any) => p.focused).frame;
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
const pickSize = async (name: string, width: string) => {
  const s = await hush.state();
  const list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], name);
  await hush.waitFor(`the ${name} size`, s => s.screenBar?.width.text === width);
};
const pickFit = async (name: "Fit" | "100%") => {
  const s = await hush.state();
  const fit = center(s.screenBar.fit.frame);
  await hush.menu(fit[0], fit[1], name);
  await until(`${name} chosen`, active, a => a.entry.screen.choice === (name === "Fit" ? "fit" : "actual"));
};
// The page's own width is what the mode promises, and the view's width in points over the zoom is how the page can tell it is true.
const laidOutAs = async (width: number) => {
  await until(`a page ${width} wide`, sees, ([w]) => w === width);
  const { entry } = await active();
  expect(entry.screen.w).toBe(width);
  expect(Math.abs(width * entry.screen.zoom - entry.screen.view.w)).toBeLessThan(2);
};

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

test("on a lent tab in the mode Claude's click lands on the button", async () => {
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    const name = await lendShownToAct(hush);
    await agentClick(mcp, name, "#count");
    const read = await mcp.tool("execute", { task: name, code: `return await page.evaluate(() => document.getElementById("count").textContent)` });
    expect(read.text).toStartWith("value: Count 1");
    const s = await hush.state();
    await hush.click(...center(s.screenBar.width.frame));
    await hush.key("escape");
    await hush.key("l", "cmd", "shift");
    await hush.waitFor("the lend ended", s => s.lends.length === 0);
  } finally {
    expect(await mcp.close()).toBe(0);
  }
});

test("the list, the fields, Rotate and the handles change the size, and 100% shows the page at zoom 1, and Fit brings the fit back", async () => {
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
  await laidOutAs(height);

  await pickFit("100%");
  let { entry } = await active();
  expect(entry.screen.zoom).toBe(1);
  await laidOutAs(height);
  expect(Math.abs(entry.screen.view.w - height)).toBeLessThan(1.5);
  await sameLoad();
  await hush.capture("screen-actual");

  await pickSize("Desktop", "1440");
  await pickFit("Fit");
  ({ entry } = await active());
  expect(entry.screen.zoom).toBeLessThan(1);
  expect(entry.screen.zoom).toBeGreaterThan(0.5);
  await laidOutAs(1440);
  await sameLoad();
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
  await Bun.sleep(settle);
  await sameLoad();
  s = await hush.state();
  await hush.click(...center(s.screenBar.agent.frame));
  await hush.waitFor("a Mac page", async () => !(await hush.page().evaluate(() => navigator.userAgent)).includes("iPhone"));
  loadId = await hush.page().evaluate(() => (window as any).loadId);
  await hush.click(...center((await hush.state()).screenBar.rotate));
  await Bun.sleep(settle);
  await sameLoad();
  await laidOutAs(1440);
});

test("Save This Size lists the size and writes it to the file, and Remove This Size takes it out of both", async () => {
  const file = join(hush.dir, "screensizes.json");
  const saved = () => (existsSync(file) ? JSON.parse(readFileSync(file, "utf8")).sizes ?? [] : []);
  let s = await hush.state();
  await hush.click(...center(s.screenBar.width.frame));
  await hush.key("a", "cmd");
  await hush.type("500");
  await hush.key("return");
  s = await hush.waitFor("500 wide", s => s.screenBar?.width.text === "500");
  expect(s.screenBar.items).not.toContain("500 × 900");
  let list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], "Save This Size");
  s = await hush.waitFor("the size in the list", s => s.screenBar?.items.includes("500 × 900") && s.screenBar.items.includes("Remove This Size"));
  await until("the size in the file", async () => saved(), sizes => sizes.some((x: any) => x.width === 500 && x.height === 900));
  list = center(s.screenBar.list.frame);
  await hush.menu(list[0], list[1], "Remove This Size");
  s = await hush.waitFor("the size out of the list", s => s.screenBar && !s.screenBar.items.includes("500 × 900") && s.screenBar.items.includes("Save This Size"));
  await until("the size out of the file", async () => saved(), sizes => !sizes.some((x: any) => x.width === 500 && x.height === 900));
  await pickSize("Desktop", "1440");
});

test("the find bar sits below the size bar, goes back to the top with Done, and a find bar open before the mode starts moves down", async () => {
  await hush.key("f", "cmd");
  let s = await hush.waitFor("the find bar", s => s.find?.shown);
  expect(s.find.frame.y).toBeGreaterThanOrEqual(s.screenBar.frame.y + s.screenBar.frame.h - 0.5);
  await keep("screen-find", "find-under-bar");
  await hush.key("escape");
  await hush.waitFor("the find bar closed", s => !s.find?.shown);
  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the size bar gone", s => s.screenBar == null);
  await hush.key("f", "cmd");
  s = await hush.waitFor("the find bar at the top", s => s.find?.shown);
  const top = s.find.frame.y;
  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the find bar under the size bar", s => s.screenBar != null && s.find?.frame.y >= s.screenBar.frame.y + s.screenBar.frame.h - 0.5);
  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the find bar back at the top", s => s.screenBar == null && s.find?.frame.y === top);
  await hush.key("f", "cmd");
  await hush.key("escape");
  await hush.waitFor("the find bar closed", s => !s.find?.shown);
  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the size bar again", s => s.screenBar != null);
  await laidOutAs(1440);
});

test("Zoom In is dim in the mode, and the Developer bar's button and the menu item carry the shortcut", async () => {
  const s = await hush.state();
  expect((await hush.mainMenu("View")).dim).toEqual(expect.arrayContaining(["Zoom In", "Zoom Out", "Actual Size"]));
  const developer = await hush.mainMenu("View > Developer");
  expect(developer.checked).toContain("Screen Size");
  expect(developer.dim).not.toContain("Screen Size");
  expect(s.tips).toContainEqual(["Screen Size", "Screen Size ⌃⌘R"]);
});

test("Developer Mode turned off on the tab leaves the size bar and the page's width as they are", async () => {
  let s = await hush.state();
  expect(s.devBar.shown).toBe(true);
  await hush.click(...center(s.devBar.buttons.off));
  s = await hush.waitFor("the developer bar gone", s => !s.devBar.shown);
  expect(s.screenBar).not.toBeNull();
  await laidOutAs(1440);
  await sameLoad();
});

test("zooming the same site from another pane changes its site zoom but not the frame, while the screen tab stays shown", async () => {
  const { entry: before, s: first } = await active();
  const { w, h } = before.screen;
  const screenTab = first.tabs.general.active;
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("Second", s => s.page?.title === "Second");
  const secondTab = s.tabs.general.active;
  await hush.click(...center(row(s, screenTab).frame), "left", 1, ["opt"]);
  s = await hush.waitFor("the split", s => s.panes.length === 2);
  await hush.click(...center(s.panes.find((p: any) => p.tab === secondTab).frame));
  await hush.waitFor("the Second pane focused", s => s.panes.find((p: any) => p.focused)?.tab === secondTab);
  await hush.key("=", "cmd");
  await hush.waitFor("Second zoomed", s => s.page?.zoom > 1);
  await Bun.sleep(settle);
  const mine = ((await hush.listPages()) as any[]).find(p => p.tab === screenTab);
  expect(mine.screen).toMatchObject({ w, h });
  s = await hush.state();
  await hush.click(...center(s.panes.find((p: any) => p.tab === screenTab).frame));
  await hush.waitFor("the screen pane focused", s => s.panes.find((p: any) => p.focused)?.tab === screenTab && s.screenBar != null);
  await laidOutAs(w);
  s = await hush.state();
  await hush.menu(...center(row(s, secondTab).frame), "Separate All Tabs");
  s = await hush.waitFor("the split gone", s => s.panes.length === 1);
  await hush.click(...center(row(s, screenTab).frame));
  await hush.waitFor("the screen tab", s => s.tabs.general.active === screenTab && s.screenBar != null);
  await laidOutAs(w);
});

test("the mode stays through a tab switch, a sleep and its wake, and a navigation to another host with another site zoom", async () => {
  const { entry: first } = await active();
  const { w, h } = first.screen;
  await hush.newTab(fixtures.url("/third"));
  await hush.waitFor("Third", s => s.page?.title === "Third");
  expect((await hush.state()).screenBar).toBeNull();
  const s = await hush.state();
  const id = s.tabs.general.open.find((t: any) => t.title === "Screen").id;
  await hush.waitFor("Screen asleep", s => s.tabs.general.open.find((t: any) => t.id === id)?.life === "discarded", 20000);
  await hush.click(...center(row(s, id).frame));
  await hush.waitFor("Screen awake", s => s.page?.title === "Screen" && !s.page.loading && s.screenBar != null);
  let { entry } = await active();
  expect(entry.screen).toMatchObject({ w, h });
  await laidOutAs(w);

  await hush.open(fixtures.url("/second").replace("127.0.0.1", "localhost"));
  await hush.waitFor("Second on localhost", s => s.page?.title === "Second" && !s.page.loading && s.screenBar != null);
  expect(await hush.page().evaluate(() => location.hostname)).toBe("localhost");
  ({ entry } = await active());
  expect(entry.screen).toMatchObject({ w, h });
  await laidOutAs(w);
  await hush.open(fixtures.url("/screen"));
  await hush.waitFor("Screen on 127.0.0.1", s => s.page?.title === "Screen" && !s.page.loading && s.screenBar != null);
  loadId = await hush.page().evaluate(() => (window as any).loadId);
  await laidOutAs(w);
});

test("hiding and showing the sidebar refits the frame in the new room and the page keeps its width", async () => {
  const w = Number((await hush.state()).screenBar.width.text);
  for (let step = 0; step < 2; step++) {
    const before = await active();
    const paneWidth = focusedFrame(before.s).w;
    await hush.key("s", "cmd");
    await hush.waitFor("the pane's width to change", s => focusedFrame(s).w !== paneWidth);
    const after = await until("the frame to refit", active, a => a.entry.screen.view.w !== before.entry.screen.view.w);
    expect(inside(after.entry.screen.view, focusedFrame(after.s))).toBe(true);
    expect(inside(after.s.screenBar.frame, focusedFrame(after.s))).toBe(true);
    await laidOutAs(w);
  }
});

test("opening and closing the Ask panel refits the frame in the new room and the page keeps its width", async () => {
  const w = Number((await hush.state()).screenBar.width.text);
  const before = await active();
  const paneWidth = focusedFrame(before.s).w;
  await hush.key("e", "cmd");
  await hush.waitFor("the Ask panel", s => s.answerCard.open && focusedFrame(s).w !== paneWidth);
  const open = await until("the frame to refit", active, a => a.entry.screen.view.w !== before.entry.screen.view.w);
  expect(inside(open.entry.screen.view, focusedFrame(open.s))).toBe(true);
  expect(inside(open.s.screenBar.frame, focusedFrame(open.s))).toBe(true);
  await laidOutAs(w);
  await hush.key("e", "cmd");
  await hush.waitFor("the Ask panel closed", s => !s.answerCard.open && focusedFrame(s).w === paneWidth);
  await until("the frame back", active, a => Math.abs(a.entry.screen.view.w - before.entry.screen.view.w) < 1.5);
  await laidOutAs(w);
});

test("in a split pane every shown control sits inside the pane, the dropped ones move into the list, and the find bar clears another pane's size bar", async () => {
  let s = await hush.state();
  const mine = s.tabs.general.active;
  await hush.click(...center(s.screenBar.width.frame));
  await hush.key("a", "cmd");
  await hush.type("777");
  await hush.key("return");
  s = await hush.waitFor("777 wide", s => s.screenBar?.width.text === "777");
  expect(s.screenBar.list.title).toBe("Custom");
  await laidOutAs(777);
  const alone = (await active()).entry.screen.view;
  for (const [path, title] of [["/third", "Third"], ["/find", "Find"], ["/form", "Form"]]) {
    await hush.newTab(fixtures.url(path));
    await hush.waitFor(title, s => s.page?.title === title);
  }
  s = await hush.waitFor("the tabs listed", s => s.tabs.general.open.length >= 6 && s.tabs.general.open.every((t: any) => t.title));
  const id = (title: string) => s.tabs.general.open.find((t: any) => t.title === title).id;
  let panes = 1;
  for (const tab of [mine, id("Third"), id("Find")]) {
    await hush.click(...center(row(s, tab).frame), "left", 1, ["opt"]);
    panes++;
    s = await hush.waitFor(`pane ${panes}`, x => x.panes.length === panes);
  }
  await hush.click(...center(s.panes.find((p: any) => p.tab === mine).frame));
  s = await hush.waitFor("the screen pane focused", s => s.panes.find((p: any) => p.focused)?.tab === mine && s.screenBar != null);
  const pane = focusedFrame(s);
  expect(pane.w).toBeLessThan(300);
  const bar = s.screenBar;
  const pieces = [bar.width.frame, bar.height.frame, bar.list.frame, bar.fit.frame, bar.rotate, bar.agent.frame, bar.done];
  const shownPieces = pieces.filter(f => f != null);
  expect(shownPieces.length).toBeGreaterThan(0);
  for (const f of shownPieces) expect(inside(f, pane)).toBe(true);
  expect(bar.width.frame).toBeNull();
  expect(bar.list.title).toBe("777 × 900");
  expect(bar.items).toEqual(expect.arrayContaining(["Rotate", "Fit", "100%", "Phone User Agent"]));
  let entry = (await active()).entry;
  expect(entry.screen.view.w).not.toBe(alone.w);
  expect(inside(entry.screen.view, pane)).toBe(true);
  await laidOutAs(777);
  await keep("screen-narrow-split", "narrow-split");

  const byX = [...s.panes].sort((a: any, b: any) => a.frame.x - b.frame.x);
  const rightmost = byX.at(-1);
  if (rightmost.tab !== mine) {
    await hush.click(...center(rightmost.frame));
    await hush.waitFor("the right pane focused", s => s.panes.find((p: any) => p.focused)?.tab === rightmost.tab);
    await hush.key("r", "ctrl", "cmd");
    await hush.waitFor("a size bar in the right pane", s => s.screenBar != null && s.panes.find((p: any) => p.focused)?.tab === rightmost.tab);
  }
  const plain = byX.find((p: any) => p.tab !== mine && p.tab !== rightmost.tab);
  await hush.click(...center(plain.frame));
  await hush.waitFor("a pane with no mode focused", s => s.panes.find((p: any) => p.focused)?.tab === plain.tab && s.screenBar == null);
  await hush.key("f", "cmd");
  s = await hush.waitFor("the find bar", s => s.find?.shown);
  const pages = await hush.listPages();
  const strips = s.panes.filter((p: any) => (pages.find((e: any) => e.tab === p.tab) as any)?.screen).map((p: any) => ({ x: p.frame.x, y: p.frame.y, w: p.frame.w, h: 36 }));
  expect(strips.length).toBe(rightmost.tab === mine ? 1 : 2);
  const f = s.find.frame;
  expect(f.x + f.w).toBeGreaterThan(rightmost.frame.x);
  for (const strip of strips) {
    const meets = f.x < strip.x + strip.w && f.x + f.w > strip.x && f.y < strip.y + strip.h && f.y + f.h > strip.y;
    expect(meets).toBe(false);
  }
  await hush.key("escape");
  await hush.waitFor("the find bar closed", s => !s.find?.shown);
  if (rightmost.tab !== mine) {
    await hush.click(...center(rightmost.frame));
    await hush.waitFor("the right pane focused", s => s.panes.find((p: any) => p.focused)?.tab === rightmost.tab && s.screenBar != null);
    await hush.key("r", "ctrl", "cmd");
    await hush.waitFor("its size bar gone", s => s.screenBar == null);
  }
});

test("in a pane under 196 points Done drops out for the list, and the list takes the room left", async () => {
  let s = await hush.state();
  const mine = (await hush.listPages()).find((p: any) => p.screen && p.url.includes("/screen")) as any;
  const wide = s.window.frame;
  await hush.call("debug.windowSize", { width: 640, height: wide.h });
  s = await hush.waitFor("the narrowest window", s => s.window.frame.w < wide.w);
  await hush.click(...center(s.panes.find((p: any) => p.tab === mine.tab).frame));
  s = await hush.waitFor("the screen pane focused", s => s.panes.find((p: any) => p.focused)?.tab === mine.tab && s.screenBar != null);
  const pane = focusedFrame(s);
  expect(pane.w).toBeLessThan(196);
  const bar = s.screenBar;
  expect(bar.done).toBeNull();
  expect(bar.items).toContain("Fill the Tab");
  expect(bar.list.title).toBe("777 × 900");
  expect(inside(bar.list.frame, pane)).toBe(true);
  expect(inside(bar.frame, pane)).toBe(true);
  const tiny = (await active()).entry.screen;
  expect(tiny.zoom).toBeCloseTo(0.25, 2);
  expect(inside(tiny.shown, pane)).toBe(true);
  await laidOutAs(777);
  await keep("screen-narrow-tiny", "narrow-split-tiny");
  await hush.call("debug.windowSize", { width: wide.w, height: wide.h });
  s = await hush.waitFor("the window back", s => s.window.frame.w === wide.w);
  await hush.menu(...center(row(s, mine.tab).frame), "Separate All Tabs");
  await hush.waitFor("the split gone", s => s.panes.length === 1);
  await hush.click(...center(row(await hush.state(), mine.tab).frame));
  await hush.waitFor("the screen tab", s => s.tabs.general.active === mine.tab && s.screenBar != null);
  await pickSize("Desktop", "1440");
});

// At 100% a Desktop frame runs past the room both ways, so a wheel the page doesn't use is the frame's to scroll.
async function pastRoom(shot = false) {
  await pickSize("Desktop", "1440");
  if (shot) await keep("screen-desktop", "desktop");
  await pickFit("100%");
}

test("at 100% Claude's hover on a part of the frame outside the room still reaches the page", async () => {
  await hush.open(fixtures.url("/screen"));
  await hush.waitFor("the screen page", s => s.page?.title === "Screen" && !s.page.loading && s.screenBar != null);
  await pastRoom(true);
  const { entry } = await active();
  const button = await hush.page().evaluate(() => document.getElementById("count")!.getBoundingClientRect().bottom);
  expect(button).toBeGreaterThan(entry.screen.shown.h);
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    const name = await lendShownToAct(hush);
    const ran = await mcp.tool("execute", { task: name, code: `await page.hover("#count"); return await page.evaluate(() => [moves, document.getElementById("count").matches(":hover")])` });
    expect(ran.isError).toBe(false);
    expect(ran.text).toMatch(/^value: \[?\s*[1-9]\d*,\s*true/);
    await hush.key("l", "cmd", "shift");
    await hush.waitFor("the lend ended", s => s.lends.length === 0);
  } finally {
    expect(await mcp.close()).toBe(0);
  }
});

test("at 100% a wheel over a page that can't scroll moves the frame, up to the room's edge and no further", async () => {
  await hush.waitFor("100%", s => s.screenBar?.fit.title === "100%");
  const first = await active();
  const view = first.entry.screen.view;
  const overflow = view.h - first.entry.screen.shown.h;
  expect(overflow).toBeGreaterThan(0);
  await hush.wheel(view.x + 40, view.y + 200, 0, { dy: -3 });
  const after = await until("the frame to move", shown, v => v.y !== view.y);
  expect(Math.abs(after.y - view.y)).toBeLessThanOrEqual(overflow);
  expect(after.x).toBe(view.x);
  const top = first.entry.screen.shown.y;
  for (let i = 0; i < 20; i++) await hush.wheel(view.x + 40, view.y + 200, 0, { dy: -30, count: 4 });
  const edge = await until("the frame at its edge", active, a => Math.abs(a.entry.screen.view.y - (top - overflow)) < 1);
  expect(edge.entry.screen.view.x).toBe(view.x);
  expect(edge.s.screenBar.handles.bottom).not.toBeNull();
  expect(edge.s.screenBar.handles.right).toBeNull();
});

test("on a tall page the wheel scrolls the page and the frame stays, and at the page's end the frame moves", async () => {
  await hush.open(fixtures.url("/screen-scroll"));
  await hush.waitFor("the scroll page", s => s.page?.title === "Scroll" && !s.page.loading && s.screenBar != null);
  await pastRoom();
  await scrollFrameTo("start", "start");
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
  // A wheel sent right after the last test's wheels and the script scroll can miss the pane, so this one waits for the engine to settle.
  await Bun.sleep(settle);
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

// The frame's offset in the room, from where the view sits against the part of it that shows.
const offsetOf = (screen: any) => ({ x: screen.shown.x - screen.view.x, y: screen.shown.y - screen.view.y });

async function scrollFrameTo(x: "start" | "end", y: "start" | "end") {
  await hush.page().evaluate(top => scrollTo(0, top ? 0 : 99999), y === "start");
  for (let i = 0; i < 25; i++) {
    const { entry } = await active();
    const o = offsetOf(entry.screen);
    const wantX = x === "start" ? 0 : entry.screen.view.w - entry.screen.shown.w;
    const wantY = y === "start" ? 0 : entry.screen.view.h - entry.screen.shown.h;
    if (Math.abs(o.x - wantX) < 1 && Math.abs(o.y - wantY) < 1) {
      await hush.page().evaluate(() => scrollTo(0, 0));
      return entry.screen;
    }
    const at = entry.screen.shown;
    if (Math.abs(o.y - wantY) >= 1) await hush.wheel(at.x + 400, at.y + 400, 0, { dy: o.y < wantY ? -30 : 30, count: 4 });
    if (Math.abs(o.x - wantX) >= 1) await hush.swipe(at.x + 400, at.y + 400, o.x < wantX ? -200 : 200);
    await Bun.sleep(150);
  }
  throw new Error(`the frame never reached ${x} ${y}`);
}

test("a drag over the same part of the screen copies different pixels when the frame is scrolled than when it is not", async () => {
  await hush.page().evaluate(() => scrollTo(0, 0));
  const end = await scrollFrameTo("start", "end");
  expect(offsetOf(end).y).toBe(end.view.h - end.shown.h);
  const before = await shown();
  const { image: scrolled, layer } = await captureWhole();
  expect(layer.w).toBeLessThan(1440);
  expect((await active()).entry.screen.zoom).toBe(1);
  expect(Math.abs(scrolled.width - layer.w * density)).toBeLessThanOrEqual(density);
  expect(Math.abs(scrolled.height - layer.h * density)).toBeLessThanOrEqual(density);
  expect(await shown()).toEqual(before);
  await keep("screen-scrolled-100", "scrolled-100");
  await scrollFrameTo("start", "start");
  const { image: top } = await captureWhole();
  expect(top.width).toBe(scrolled.width);
  expect(top.digest).not.toBe(scrolled.digest);
});

test("a click on a part at the frame's end boxes that part, so the pick follows the scrolled frame", async () => {
  const end = await scrollFrameTo("start", "end");
  const o = offsetOf(end);
  expect(o.y).toBe(end.view.h - end.shown.h);
  const image = await captureClick(420 - o.x + 100, 600 - o.y + 45);
  expect(Math.abs(image.width - 200 * density)).toBeLessThanOrEqual(density);
  expect(Math.abs(image.height - 90 * density)).toBeLessThanOrEqual(density);
  expect((await active()).entry.screen.view).toEqual(end.view);
});

test("Done restores the full frame and the site's zoom with a Mac agent, and a relaunch brings the tab back with no mode", async () => {
  await hush.open(fixtures.url("/screen"));
  await hush.waitFor("the screen page", s => s.page?.title === "Screen" && !s.page.loading && s.screenBar != null);
  let s = await hush.state();
  const host = focusedFrame(s);
  await hush.click(...center(s.screenBar.agent.frame));
  await hush.waitFor("an iPhone page", async () => (await hush.page().evaluate(() => navigator.userAgent)).includes("iPhone"));
  const phoneLoad = await hush.page().evaluate(() => (window as any).loadId);
  s = await hush.state();
  const last = s.screenBar.width.text;
  await hush.click(...center(s.screenBar.done));
  await hush.waitFor("the bar gone", s => s.screenBar == null);
  await until("a Mac page", () => hush.page().evaluate(() => [navigator.userAgent, (window as any).loadId]), ([ua, id]) => !String(ua).includes("iPhone") && id !== phoneLoad);
  const macLoad = await hush.page().evaluate(() => (window as any).loadId);
  await Bun.sleep(settle);
  expect(await hush.page().evaluate(() => (window as any).loadId)).toBe(macLoad);
  const { entry } = await active();
  expect(entry.screen).toBeNull();
  expect((await hush.state()).page.zoom).toBeCloseTo(1.1, 5);
  const [w, h] = await sees();
  expect(Math.abs(w - host.w / 1.1)).toBeLessThan(2);
  expect(Math.abs(h - host.h / 1.1)).toBeLessThan(2);
  expect((await hush.mainMenu("View")).dim).not.toContain("Zoom In");
  expect((await hush.mainMenu("View > Developer")).checked).not.toContain("Screen Size");

  await hush.key("r", "ctrl", "cmd");
  s = await hush.waitFor("the bar again", s => s.screenBar != null);
  expect(s.screenBar.width.text).toBe(last);
  const dir = hush.dir;
  expectQuit(await hush.quit());
  hush = await Hush.launch("screensize", { dir, args: ["--hush-sleep-after", "1", "--hush-restored-awake"] });
  const back = await hush.waitFor("the tab back", s => s.page?.title === "Screen" && !s.page.loading);
  expect(back.screenBar).toBeNull();
  expect((await active()).entry.screen).toBeNull();
});
