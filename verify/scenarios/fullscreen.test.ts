import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S25 a page's full screen on the user's tab: the page fills the window over the Ask Claude panel, Esc gives the shell
// and the panel back, and showing another tab ends it first. A test instance only records the window's own full screen, since that would take a screen.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("fullscreen", { args: ["--hush-url", fixtures.url("/fullscreen")] });
  await hush.waitFor("the full screen page", s => s.page?.url.endsWith("/fullscreen") && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const goFull = async () => {
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
};
const size = (frame: any) => `${frame.w}x${frame.h}`;

test("full screen fills the window, and Esc gives the sidebar back", async () => {
  const before = await hush.state();
  const { w, h } = before.window.frame;
  await goFull();
  const full = await hush.waitFor("the page full screen", s => s.page.title === `full true ${w}x${h}`);
  expect(full.fullScreen).toEqual({ tab: full.tabs.general.active, window: ["enter"] });
  expect(full.sidebar.visible).toBe(false);
  expect(full.sidebar.card).toEqual({ x: 0, y: 0, w, h });
  expect(full.toolbar.shown).toBe(false);
  expect(full.window.lights).toBe(false);
  expect(full.toast).toMatchObject({ shown: true, text: "Press Esc to exit full screen", action: null, button: null });
  await hush.capture("full-screen");

  await hush.key("escape");
  const back = await hush.waitFor("full screen over", s => s.page.title === `full false ${size(before.sidebar.card)}`);
  expect(back.fullScreen).toEqual({ tab: null, window: ["enter", "exit"] });
  expect(back.sidebar.visible).toBe(true);
  expect(back.sidebar.card).toEqual(before.sidebar.card);
  expect(back.toolbar).toMatchObject({ shown: true, frame: before.toolbar.frame });
  expect(back.window.lights).toBe(true);

  await hush.key("e", "cmd");
  const asking = await hush.waitFor("the Ask Claude panel", s => s.answerCard?.open && s.answerCard.shown);
  expect(asking.sidebar.card.w).toBe(before.sidebar.card.w - 368);
  await goFull();
  const fullAsk = await hush.waitFor("the page full screen over the panel", s => s.page.title === `full true ${w}x${h}`);
  expect(fullAsk.answerCard).toMatchObject({ open: true, shown: false });
  expect(fullAsk.sidebar.card).toEqual({ x: 0, y: 0, w, h });
  await hush.key("escape");
  const backAsk = await hush.waitFor("the panel back", s => s.page.title === `full false ${size(asking.sidebar.card)}`);
  expect(backAsk.answerCard).toMatchObject({ open: true, shown: true, frame: asking.answerCard.frame });
  expect(backAsk.sidebar.card).toEqual(asking.sidebar.card);
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open && s.sidebar.card.w === before.sidebar.card.w);
});

test("a new tab ends full screen first, and a hidden sidebar stays hidden", async () => {
  await hush.key("s", "cmd");
  const hidden = await hush.waitFor("the sidebar hidden", s => s.sidebar.visible === false && s.sidebar.card.x === 8);
  const first = hidden.tabs.general.active;
  const { w } = hidden.window.frame;
  await goFull();
  await hush.waitFor("the page full screen", s => s.fullScreen.tab === first && s.page.title.startsWith(`full true ${w}x`));
  // The click's own activation lasts 5 s, so the leave comes after it to show whether Hush's leave gave one.
  await Bun.sleep(5500);

  await hush.newTab(fixtures.url("/hello"));
  const next = await hush.waitFor("the new tab", s => s.page.title === "Hello" && s.tabs.general.active !== first);
  expect(next.fullScreen).toEqual({ tab: null, window: ["enter", "exit", "enter", "exit", "enter", "exit"] });
  expect(next.sidebar.visible).toBe(false);
  expect(next.sidebar.card).toEqual(hidden.sidebar.card);
  expect(next.toolbar).toMatchObject({ shown: true, frame: hidden.toolbar.frame });
  expect(next.window.lights).toBe(true);
  // The old tab is hidden now, so its own title shows it left full screen at the card's size.
  await hush.waitFor("the old tab out of full screen",
    s => s.tabs.general.open.find((t: any) => t.id === first).title === `full false ${size(hidden.sidebar.card)}`);
  const page = await hush.waitForPage("the full screen page", p => p.url().endsWith("/fullscreen"));
  expect(await page.evaluate("window.leftActive")).toBe(false);
});

// A player in a virtualized row sits under a transform, a clip and a low stacking context, which a position:fixed pin alone does not escape.
const nested = async (path: string, title: string) => {
  await hush.newTab(fixtures.url(path));
  await hush.waitFor(`the ${path} page`, s => s.page.title === title);
  return hush.waitForPage(path, p => p.url().endsWith(path));
};
const fillsWindow = async (page: any, name: string) => {
  const m = await page.evaluate("window.measure()");
  expect({ name, x: m.x, y: m.y, w: m.w, h: m.h, fs: m.fs }).toEqual({ name, x: 0, y: 0, w: m.iw, h: m.ih, fs: true });
  expect({ name, hit: m.hit, hitId: m.hitId }).toEqual({ name, hit: true, hitId: m.hitId });
  return m;
};

test("a player under a transformed row, a clip and a z-index fills the window and takes the hits", async () => {
  const page = await nested("/fullscreen-nested", "Nested");
  // Hush's script runs among the page's globals, so full screen has to work on a page that replaced some.
  await page.evaluate(() => {
    for (const name of ["HTMLDialogElement", "HTMLFrameElement", "HTMLIFrameElement", "HTMLVideoElement"]) (globalThis as any)[name] = undefined;
    Object.getPrototypeOf = Object.getOwnPropertyDescriptor = undefined as any;
  });
  await goFull();
  await hush.waitFor("the player full screen", s => s.page.title === "nested true");
  // The top layer adds its own background, border and padding, and a player's look stays as the page wrote it, then and later.
  expect(await fillsWindow(page, "main")).toMatchObject({ background: "rgba(0, 0, 0, 0)", color: "rgb(0, 0, 255)", border: "0px", padding: "0px" });
  await page.evaluate(() => { document.getElementById("player")!.className = "full"; });
  expect(await fillsWindow(page, "main")).toMatchObject({ background: "rgb(1, 2, 3)", padding: "7px" });
  await page.evaluate(() => document.getElementById("player")!.removeAttribute("class"));
  await hush.key("escape");
  await hush.waitFor("the player out of full screen", s => s.page.title === "nested false");

  await page.evaluate("window.target = 'shadow'");
  await goFull();
  await hush.waitFor("the shadow player full screen", s => s.page.title === "nested true");
  await fillsWindow(page, "shadow");
  await hush.key("escape");
  await hush.waitFor("the shadow player out of full screen", s => s.page.title === "nested false");
  await page.evaluate("window.target = 'main'");
});

test("leaving puts every touched style back, and keeps what the page wrote meanwhile", async () => {
  const page = await hush.waitForPage("the nested page", p => p.url().endsWith("/fullscreen-nested"));
  const before = await page.evaluate("window.attrs()");
  await goFull();
  await hush.waitFor("the player full screen", s => s.page.title === "nested true");
  await page.evaluate(() => { document.getElementById("player")!.style.color = "red"; document.getElementById("row")!.style.opacity = "0.9"; });
  await hush.key("escape");
  await hush.waitFor("the player out of full screen", s => s.page.title === "nested false");
  const expected = before.replace("color: blue;", "color: red;").replace("transform: translateY(300px);", "transform: translateY(300px); opacity: 0.9;");
  expect(await page.evaluate("window.attrs()")).toBe(expected);

  await goFull();
  await hush.waitFor("the player full screen again", s => s.page.title === "nested true");
  await hush.key("escape");
  await hush.waitFor("the player out of full screen again", s => s.page.title === "nested false");
  expect(await page.evaluate("window.attrs()")).toBe(expected);
});

test("removing the full screen element ends full screen, in a shadow root too", async () => {
  const page = await hush.waitForPage("the nested page", p => p.url().endsWith("/fullscreen-nested"));
  const removed = async (what: string) => {
    const left = await hush.waitFor(`full screen over for ${what}`, s => s.page.title === "nested false" && s.fullScreen.tab === null);
    expect(left.fullScreen.window.at(-1)).toBe("exit");
  };
  await page.evaluate("window.target = 'shadow'");
  await goFull();
  await hush.waitFor("the shadow player full screen", s => s.page.title === "nested true");
  await page.evaluate(() => document.getElementById("host")!.shadowRoot!.getElementById("inner")!.remove());
  await removed("the shadow player");
  await page.evaluate("window.target = 'main'");
  await goFull();
  await hush.waitFor("the player full screen", s => s.page.title === "nested true");
  await page.evaluate(() => document.getElementById("player")!.remove());
  await removed("the player");
});

test("a frame under a transformed row fills the window as an iframe", async () => {
  const page = await nested("/fullscreen-frame?named=querySelectorAll", "Frame");
  const before = await page.evaluate("window.attrs()");
  await goFull();
  await hush.waitFor("the frame full screen", s => s.page.title === "frame true");
  await fillsWindow(page, "frame");
  await hush.key("escape");
  await hush.waitFor("the frame out of full screen", s => s.page.title === "frame false");
  expect(await page.evaluate("window.attrs()")).toBe(before);
});
