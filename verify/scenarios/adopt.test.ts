import { afterAll, beforeAll, beforeEach, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";
import { settled } from "../lib/frames";

// S13: pages the engine makes on its own (target=_blank, window.open) get a home, the
// harness can drive them, and closing one leaves nothing behind. A background tab from the shown page
// fades its row in, and with the sidebar hidden a toast says where it went. A shown tab reports visible before its first commit.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("adopt");
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

// A test that fails leaves its tabs, windows, keys or hidden sidebar behind, so each test starts from the boot tab alone.
beforeEach(async () => {
  fixtures.holdKept(0);
  await hush.flags();
  const [, ...left] = hush.pages();
  for (const page of left) await page.close();
  if (!(await hush.state()).sidebar.visible) await hush.key("s", "cmd");
  await hush.waitFor("the boot tab alone", s => s.counts.pages === 1 && s.popups.length === 0 && s.sidebar.visible);
});

const onlyOne = { pages: 1, browsers: 1 };

// The view that holds a page's keyboard focus.
const pageView = "PageWebView";

async function openerOn(path: string, title: string) {
  await hush.page().goto(fixtures.url(path));
  await hush.waitFor(`the window shows "${title}"`, s => s.page?.title === title);
  return hush.page();
}

test("a target=_blank link opens a tab that takes the window and focus, and Cmd+W closes it", async () => {
  const opener = await openerOn("/popup", "Popup");
  const [tab] = await Promise.all([opener.context().waitForEvent("page", { timeout: 5000 }), opener.click("#open")]);
  await tab.waitForLoadState();
  expect(await tab.title()).toBe("Second");
  const shown = await hush.waitFor("the tab in the window", s => s.page?.title === "Second");
  expect(shown.counts).toEqual({ pages: 2, browsers: 1 });
  expect(shown.responder).toMatchObject({ class: pageView, inPage: true });

  await Promise.all([tab.waitForEvent("close", { timeout: 5000 }), hush.key("w", "cmd")]);
  const back = await hush.waitFor("the opener back", s => s.page?.title === "Popup");
  expect(back.counts).toEqual(onlyOne);
});

test("a Cmd+click opens a background tab and the window stays put, its row fades in, and with the sidebar hidden a toast's Show shows it", async () => {
  const opener = await openerOn("/popup", "Popup");
  await hush.call("debug.motion", { clear: true });
  const [tab] = await Promise.all([
    opener.context().waitForEvent("page", { timeout: 5000 }),
    opener.click("#open", { modifiers: ["Meta"] }),
  ]);
  await tab.waitForLoadState();
  let s = await hush.state();
  expect(s.page.title).toBe("Popup");
  expect(s.counts).toEqual({ pages: 2, browsers: 1 });
  expect(s.motion.filter((m: any) => m.view === "openItem")).toEqual([{ view: "openItem", kind: "enter", duration: 0.15, scale: null, reduced: false }]);
  expect(s.toast.shown).toBe(false);
  // WebKit draws a hidden page's picture too.
  await hush.key("tab", "ctrl");
  s = await hush.waitFor("the strip with every page pictured", s => s.switcher?.shown && s.switcher.pictures[0] && s.thumbnailAsks === 0);
  expect(s.switcher).toMatchObject({ titles: ["Popup", "Second"], pictures: [true, true] });
  await hush.key("escape", "ctrl");
  s = await hush.waitFor("the strip gone", s => s.switcher === null);
  expect(s.thumbnailAsks).toBe(0);
  await hush.flags();
  await tab.close();
  await hush.waitFor("the background tab gone", s => s.counts.pages === 1);

  await hush.key("s", "cmd");
  await hush.waitFor("the sidebar hidden", s => !s.sidebar.visible);
  const [hidden] = await Promise.all([
    opener.context().waitForEvent("page", { timeout: 5000 }),
    opener.click("#open", { modifiers: ["Meta"] }),
  ]);
  s = await hush.waitFor("a toast for the background tab", s => s.toast.shown && s.toast.text === "Opened in a new tab");
  expect(s.toast.action).toBe("Show");
  expect(s.page.title).toBe("Popup");
  await hush.click(...center(s.toast.button));
  await hush.waitFor("the new tab shown", s => s.page?.title === "Second" && !s.toast.shown);
  await hush.key("s", "cmd");
  await hush.waitFor("the sidebar back", s => s.sidebar.visible);
  await hidden.close();
  await hush.waitFor("the opener shown again", s => s.counts.pages === 1 && s.page?.title === "Popup");
});

// A new tab's page starts hidden until the page says visible, so the tab must say it while its first load still waits. A load that never
// commits would then keep a tab the user left drawing, so leaving it says hidden before the commit too.
test("a tab shown while its first load waits reports visible, and hidden once the user leaves it", async () => {
  fixtures.holdKept(6000);
  try {
    await hush.newTab(fixtures.url("/keep-a"));
    const uncommitted = (p: any) => p.title !== "Popup" && !String(p.title).startsWith("a ");
    // The kept page answers after 6 s, so both reads inside 5 s come before its commit.
    const waiting = await hush.waitFor("the new tab visible before its commit", s => s.pages.length === 2
      && s.pages.some((p: any) => uncommitted(p) && p.visibility === "visible"), 3000);
    expect(waiting.pages.find((p: any) => p.title === "Popup").visibility).toBe("hidden");
    const kept = { page: waiting.pages.find(uncommitted).id as number };
    // WebKit tells the page itself, so its document says it too before the commit.
    await settled(hush, kept, "visible", 1000);
    await hush.key("up", "cmd", "opt");
    const left = await hush.waitFor("the new tab hidden before its commit", s => s.page?.title === "Popup"
      && s.pages.length === 2 && s.pages.some((p: any) => uncommitted(p) && p.visibility === "hidden"), 2000);
    expect(left.pages.find((p: any) => p.title === "Popup").visibility).toBe("visible");
    await settled(hush, kept, "hidden", 1000);
    fixtures.holdKept(0);
    await hush.waitFor("the kept page loaded", s => s.pages.some((p: any) => String(p.title).startsWith("a ")));
    await hush.key("down", "cmd", "opt");
    await hush.waitFor("the kept page shown", s => String(s.page?.title).startsWith("a "));
    await hush.key("w", "cmd");
    await hush.waitFor("only the opener left", s => s.counts.pages === 1 && s.page?.title === "Popup");
  } finally {
    fixtures.holdKept(0);
    // A red above leaves the new tab shown, so the next test would drive a page the window doesn't show.
    for (const p of (await hush.state()).pages) if (p.title !== "Popup") await hush.call("debug.close", { page: p.id }).catch(() => {});
  }
});

test("window.open gets its own window, which closes with window.close()", async () => {
  const opener = await openerOn("/popup", "Popup");
  const [popup] = await Promise.all([opener.context().waitForEvent("page", { timeout: 5000 }), opener.click("#window")]);
  await popup.waitForLoadState();
  const open = await hush.waitFor("a popup window", s => s.popups[0]?.title === "Second");
  // Sign-in popups take typing, so the page must hold focus.
  expect(open.popups).toMatchObject([{ title: "Second", visible: true, responder: pageView }]);
  expect(open.page.title).toBe("Popup");
  expect(open.counts).toEqual({ pages: 2, browsers: 2 });

  await Promise.all([popup.waitForEvent("close", { timeout: 5000 }), popup.evaluate(() => window.close())]);
  const closed = await hush.waitFor("the popup window gone", s => s.popups.length === 0 && s.counts.browsers === 1);
  expect(closed.counts).toEqual(onlyOne);
});
