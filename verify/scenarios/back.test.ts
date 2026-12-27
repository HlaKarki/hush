import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S29 back to the opener: a link's tab remembers the tab that opened it. Back at the start of its history, from a
// trackpad swipe, the toolbar's button or Cmd+[, closes it and shows the opener, and with the opener gone Back is off.
// Right-clicking Back or Forward lists where each goes, the opener included. Cmd+Y opens Hush's own History page in a new tab
// of the Space, and Cmd+Shift+Delete asks what to delete from the Space's profile and ends even while a hidden tab hangs. While a page loads,
// Reload turns into Stop and a glow flows across the address pill, and Stop or Cmd+. ends the load.
const fixtures = serveFixtures();
let hush: Hush;
let popup: string;

beforeAll(async () => {
  hush = await Hush.launch("back", { args: ["--hush-url", fixtures.url("/popup")] });
  const s = await hush.waitFor("the start tab", s => s.page?.title === "Popup");
  popup = open(s)[0].id;
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];

async function linkTab(selector: string, title: string) {
  const opener = await hush.waitForPage("the popup", p => p.url() === fixtures.url("/popup"));
  await opener.click(selector);
  const s = await hush.waitFor(`the ${title} tab`, s => s.page?.title === title && open(s).length === 2);
  expect(open(s)[1]).toMatchObject({ opener: popup });
  expect(s.toolbar.back.enabled).toBe(true);
  return s;
}

test("a swipe right moves back within a link's tab, then closes it and shows the tab that opened it", async () => {
  await linkTab("#open", "Second");
  await hush.open(fixtures.url("/third"));
  let s = await hush.waitFor("Third in the link's tab", s => s.page?.title === "Third");
  // A page can drop input before it paints after its navigation, so each swipe waits for two frames.
  const swipe = async (path: string) => {
    const page = await hush.waitForPage(path, p => p.url() === fixtures.url(path));
    await page.evaluate(() => new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));
    await hush.swipe(...center(s.sidebar.card), 300);
  };

  await swipe("/third");
  s = await hush.waitFor("back on Second", s => s.page?.title === "Second" && open(s).length === 2);
  await swipe("/second");
  s = await hush.waitFor("the opener shown", s => s.page?.title === "Popup" && open(s).length === 1);
  expect(s.tabs.general.active).toBe(popup);
});

test("the toolbar's Back button and Cmd+[ return to the opener, and a closed opener turns Back off", async () => {
  await hush.key("t", "cmd", "shift");
  let s = await hush.waitFor("the link's tab back", s => s.page?.title === "Second" && open(s).length === 2);
  expect(open(s)[1].opener).toBe(popup);
  await hush.click(...center(s.toolbar.back.frame));
  await hush.waitFor("the opener after the button", s => s.page?.title === "Popup" && open(s).length === 1);

  await linkTab("#third", "Third");
  await hush.key("[", "cmd");
  await hush.waitFor("the opener after Cmd+[", s => s.page?.title === "Popup" && open(s).length === 1);

  s = await linkTab("#open", "Second");
  await hush.click(...center(row(s, popup).frame));
  await hush.waitFor("the opener shown", s => s.page?.title === "Popup");
  await hush.key("w", "cmd");
  s = await hush.waitFor("the link's tab alone", s => s.page?.title === "Second" && open(s).length === 1);
  expect(open(s)[0].opener).toBeNull();
  expect(s.toolbar.back.enabled).toBe(false);
});

test("right-clicking Back or Forward lists the tab's pages nearest first, and a pick jumps there or back to the opener", async () => {
  await hush.open(fixtures.url("/third"));
  await hush.waitFor("Third", s => s.page?.title === "Third" && !s.page.loading);
  await hush.open(fixtures.url("/hello"));
  let s = await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading);
  const pick = (button: any, title: string) => hush.menu(...center(button.frame), title);

  expect(await pick(s.toolbar.back, "Second")).toEqual({ items: ["Third", "Second", "", "Show Full History"], checked: [], dim: [] });
  s = await hush.waitFor("back on Second", s => s.page?.title === "Second" && !s.page.loading);
  expect(await pick(s.toolbar.forward, "Hello")).toEqual({ items: ["Third", "Hello", "", "Show Full History"], checked: [], dim: [] });
  s = await hush.waitFor("forward on Hello", s => s.page?.title === "Hello" && !s.page.loading);
  expect(s.toolbar.forward.enabled).toBe(false);

  const tabs = open(s).length;
  // Under load the popup tab Cmd+W closed earlier can stay in Playwright's list at its address for over 30 s, so only a new page counts.
  const seen = new Set(hush.pages());
  await hush.newTab(fixtures.url("/popup"));
  s = await hush.waitFor("a new Popup tab", s => s.page?.title === "Popup" && open(s).length === tabs + 1);
  popup = s.tabs.general.active;
  const opener = await hush.waitForPage("the popup", p => !seen.has(p) && p.url() === fixtures.url("/popup"));
  await opener.click("#third");
  s = await hush.waitFor("the Third link tab", s => s.page?.title === "Third" && open(s).length === tabs + 2);
  expect(await pick(s.toolbar.back, "Popup")).toEqual({ items: ["Popup", "", "Show Full History"], checked: [], dim: [] });
  s = await hush.waitFor("the opener shown", s => s.page?.title === "Popup" && open(s).length === tabs + 1);
  expect(s.tabs.general.active).toBe(popup);
});

test("Cmd+Y opens a History tab listing this Space's visits, and Cmd+Shift+Delete opens the delete page", async () => {
  const before = open(await hush.state()).length;
  await hush.key("y", "cmd");
  // WebKit has no History page, so Hush serves its own.
  const page = "hush://history";
  await hush.waitFor("the History tab", s => s.page?.url === page && open(s).length === before + 1 && s.address === page);
  const history = await hush.waitForPage("the History page", p => p.url().includes("://history"));
  await history.waitForFunction(() => document.querySelector(".row .title")?.textContent === "Third");
  // The link's tab made the Space's last visit, so that page leads the list with its site and a time.
  const first = await history.evaluate(() => {
    const row = document.querySelector(".row")!;
    return { href: row.getAttribute("href"), host: row.querySelector(".host")!.textContent, time: row.querySelector("time")!.textContent };
  });
  expect(first.href).toBe(fixtures.url("/third"));
  expect(first.host).toBe(new URL(fixtures.url("/")).host);
  expect(first.time).toMatch(/\d/);
  await hush.capture("history");
  await hush.key("l", "cmd");
  await hush.waitFor("the whole address to edit", s => s.responder.inAddress && s.address === page);
  await hush.key("escape");
  await hush.waitFor("the short address again", s => s.responder.inPage && s.address === page);
});

// WebKit has no page that deletes browsing data, so Hush asks in its own dialog.
test("Cmd+Shift+Delete asks what to delete from the Space's profile, Return backs out and Cmd+Delete deletes it", async () => {
  const history = await hush.waitForPage("the History page", p => p.url() === "hush://history");
  const titles = () => history.evaluate(() => [...document.querySelectorAll(".row .title")].map(e => e.textContent));
  const rows = async () => (await hush.call("debug.history", { space: "general" })).rows.map((r: any) => r.url);
  const jar = async (what: string, title: string) => {
    await hush.newTab(fixtures.url("/jar"));
    await hush.waitFor(what, s => s.page?.title === title);
    await hush.key("w", "cmd");
    await hush.waitFor("the History tab again", s => s.page?.url === "hush://history");
  };
  const before = open(await hush.state()).length;
  const old = fixtures.url("/second?old");
  expect(await hush.call("debug.visit", { space: "general", url: old, title: "Old", ago: 2 * 3600 })).toEqual({ added: true });
  await hush.newTab(fixtures.url("/bake"));
  await hush.waitFor("the cookie set", s => s.page?.title === "Baked");
  await hush.key("w", "cmd");
  await hush.waitFor("the History tab shown", s => s.page?.url === "hush://history" && open(s).length === before);
  expect(await rows()).toEqual(expect.arrayContaining([old, fixtures.url("/third"), fixtures.url("/bake")]));

  const ask = async (what: string, test: (data: any) => boolean = () => true) =>
    (await hush.waitFor(what, s => s.ask?.title === "Delete Browsing Data" && test(s.ask.data))).ask;
  await hush.key("delete", "cmd", "shift");
  let asked = await ask("the delete dialog");
  expect(open(await hush.state()).length).toBe(before);
  expect(asked).toMatchObject({ message: "Site permissions and extensions stay. This can't be undone.", destructive: true, focused: true, text: null });
  expect(asked.buttons.map((b: any) => [b.title, b.keys, b.role])).toEqual([["Delete Data", "⌘⌫", "destructive"], ["Cancel", "↩", "primary"]]);
  expect(asked.data).toMatchObject({
    range: "Last Hour", ranges: ["Last Hour", "Last 24 Hours", "Last 7 Days", "Last 4 Weeks", "All Time"],
    history: true, cookies: false, cache: true, line: "Deletes from General.", ready: true,
  });
  for (const name of ["light", "dark"]) {
    await hush.call("debug.appearance", { name });
    await hush.capture(`delete data ${name}`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});

  // Nothing brings the data back, so Return is Cancel.
  await hush.key("return");
  await hush.waitFor("the dialog closed by Return", s => s.ask === null && !s.toast.shown);
  expect(await rows()).toContain(fixtures.url("/third"));

  // With every switch off the action has nothing to do, so it dims and neither its key nor a click runs it.
  await hush.key("delete", "cmd", "shift");
  asked = await ask("the dialog again");
  await hush.click(...center(asked.data.historyFrame));
  await hush.click(...center(asked.data.cacheFrame));
  asked = await ask("nothing picked", d => !d.history && !d.cookies && !d.cache && !d.ready);
  await hush.key("delete", "cmd");
  await hush.click(...center(asked.buttons[0].frame));
  // A switch's knob slides on a layer for about 0.2 s, so the capture waits for it to rest.
  await Bun.sleep(300);
  await hush.capture("delete data nothing picked");
  await hush.click(...center(asked.data.historyFrame));
  await ask("history picked alone", d => d.history && !d.cookies && !d.cache && d.ready);
  await hush.key("delete", "cmd");
  await hush.waitFor("the last hour's history gone", s => s.ask === null && s.toast.shown && s.toast.text === "Deleted the last hour of history");
  // The visit from two hours ago is outside the range, and the open History page draws itself again with what is left.
  expect(await rows()).toEqual([old]);
  await history.waitForFunction(() => document.querySelectorAll(".row").length === 1);
  expect(await titles()).toEqual(["Old"]);
  await jar("the cookie still there", "Jar crumb=1");

  // WebKit asks every tab's process to empty its memory cache and a hung one never answers, so the delete has to end without it.
  const hangs = fixtures.cacheControl("/hang-started").length;
  await hush.newTab(fixtures.url("/hang"));
  const hanging = await hush.waitFor("the page that hangs", s => s.page?.title === "Hang" && !s.page.loading);
  const hung = hanging.tabs.general.active;
  const hungProcess = async () => (await hush.state()).pages.find((p: any) => p.tab === hung)?.process;
  const pid = await hungProcess();
  expect(pid).toBeGreaterThan(0);
  await hush.key("h");
  await hush.waitFor("the page hung", () => fixtures.cacheControl("/hang-started").length > hangs);
  await hush.click(...center(row(hanging, open(hanging).find(t => t.url === "hush://history").id).frame));
  await hush.waitFor("the hung tab hidden", s => s.page?.url === "hush://history");

  // A new ask starts from the same choices, and All Time with the cookies switch on takes the rest.
  await hush.key("delete", "cmd", "shift");
  asked = await ask("a third dialog", d => d.range === "Last Hour" && d.history && !d.cookies && d.cache);
  await hush.menu(...center(asked.data.rangeFrame), "All Time");
  await hush.click(...center(asked.data.cookiesFrame));
  await ask("all time with cookies", d => d.range === "All Time" && d.cookies && d.ready);
  await hush.key("delete", "cmd");
  await hush.waitFor("everything gone", s => s.ask === null && s.toast.shown &&
    s.toast.text === "Deleted all history, cookies, site data and cached files");
  // The page's loop has no end, so the same process still running means the page still hangs.
  expect(await hungProcess()).toBe(pid);
  await hush.hover(...center(row(await hush.state(), hung).frame));
  const lit = await hush.waitFor("the hung row's X", s => row(s, hung).closeShown);
  await hush.click(...center(row(lit, hung).close));
  await hush.waitFor("the hung tab closed", s => open(s).length === before);
  expect(await rows()).toEqual([]);
  await history.waitForFunction(() => document.querySelectorAll(".row").length === 0 && document.querySelector(".note")?.textContent?.startsWith("No pages yet"));
  await jar("the cookie gone", "Jar empty");
  expect(open(await hush.state()).length).toBe(before);
});

test("a page that keeps loading shows Stop in place of Reload and a glow in the address, and Cmd+. or a click on Stop ends the load", async () => {
  // WebKit reports a page whose script still drips as half loaded, so the glow's head creeps to nine tenths over its 24 s.
  const stalled = 0.5;
  await hush.newTab(fixtures.url("/stall"));
  let s = await hush.waitFor("Stop while the image drips", s => s.page?.title === "Stalled" && s.page.loading && s.toolbar.reload.label === "Stop ⌘." &&
    s.toolbar.load.shown && s.toolbar.load.progress === stalled);
  expect(s.page.progress).toBe(0.5);
  // The glow is as tall as the address pill and its head comes to rest nine tenths of the way along it.
  const pill = s.toolbar.pill;
  expect(s.toolbar.load.frame).toMatchObject({ x: pill.x, y: pill.y, h: pill.h });
  expect(Math.abs(s.toolbar.load.frame.w - pill.w * 0.9)).toBeLessThan(1);
  // WebKit's head is still on its 24 s creep from one half, and the held load below checks where that creep ends.
  s = await hush.waitFor("the head at rest", s => s.toolbar.load.edge >= 0.5 && s.toolbar.load.edge < 0.9);
  await hush.capture("stop");
  await hush.call("debug.motion", { clear: true });
  await hush.key(".", "cmd");
  s = await hush.waitFor("stopped by the key", s => !s.page.loading && s.toolbar.reload.label === "Reload ⌘R" && !s.toolbar.load.shown);
  expect(s.motion.filter((m: any) => m.view === "loadGlow").map((m: any) => [m.kind, m.duration])).toEqual([["exit", 0.3]]);

  await hush.click(...center(s.toolbar.reload.frame));
  // The reload reports 0.1 until it commits, so the switch below waits for the progress it expects to find again.
  s = await hush.waitFor("loading again after Reload", s => s.page.loading && s.toolbar.reload.label === "Stop ⌘." && s.toolbar.load.shown &&
    s.toolbar.load.progress === stalled);
  // Another tab's state shows at once, so a switch away and back never plays the fade.
  await hush.call("debug.motion", { clear: true });
  await hush.key("tab", "ctrl");
  await hush.flags();
  s = await hush.waitFor("on a loaded tab", s => s.page?.title !== "Stalled" && !s.page.loading && !s.toolbar.load.shown);
  await hush.key("tab", "ctrl");
  await hush.flags();
  s = await hush.waitFor("back on the stalled tab", s => s.page?.title === "Stalled" && s.page.loading && s.toolbar.load.shown);
  expect(s.toolbar.load.progress).toBe(stalled);
  expect(s.toolbar.load.edge).toBeGreaterThanOrEqual(0.5);
  expect(s.toolbar.load.edge).toBeLessThan(0.6);
  expect(s.motion.filter((m: any) => m.view === "loadGlow")).toEqual([]);

  await hush.click(...center(s.toolbar.reload.frame));
  s = await hush.waitFor("stopped by the button", s => !s.page.loading && s.toolbar.reload.label === "Reload ⌘R" && !s.toolbar.load.shown);
  expect(s.page.title).toBe("Stalled");

  // A server that hasn't answered leaves the engine's progress where it was, so only the glow's own flow can move the head.
  fixtures.holdKept(9_000);
  await hush.call("debug.motion", { freeze: true });
  await hush.newTab(fixtures.url("/keep-a"));
  s = await hush.waitFor("a held load", s => s.page?.loading && s.toolbar.load.shown && s.toolbar.load.progress === 0.1);
  // The head starts with its soft front still off the pill's left edge.
  expect(s.toolbar.load.edge).toBeLessThan(0);
  expect(Math.abs(s.toolbar.load.frame.w - pill.w * 0.9)).toBeLessThan(1);
  await hush.call("debug.motion", { advance: 1 });
  const early = (await hush.state()).toolbar.load;
  expect(early.progress).toBe(0.1);
  expect(early.edge).toBeGreaterThan(0.15);
  expect(early.edge).toBeLessThan(0.4);
  await hush.call("debug.motion", { advance: 4 });
  const later = (await hush.state()).toolbar.load;
  expect(later.progress).toBe(0.1);
  expect(later.edge).toBeGreaterThan(early.edge + 0.2);
  expect(later.edge).toBeLessThan(0.8);
  // The flow ends by itself, so a load that never answers leaves the head still at nine tenths.
  await hush.call("debug.motion", { advance: 30 });
  expect((await hush.state()).toolbar.load.edge).toBeCloseTo(0.9, 3);
  await hush.call("debug.motion", { freeze: false });
  // The card under a page with no frame is [40,40,40] in a dark window, where WebKit drew white.
  await hush.call("debug.appearance", { name: "dark" });
  const held = await hush.state();
  const pane = held.panes[0].frame;
  const shot = await hush.capture("held new tab dark");
  const k = readFileSync(shot).readUInt32BE(16) / held.window.frame.w;
  const x = String(Math.round((pane.x + pane.w / 2) * k));
  const middle = macprobe("row", shot, String(Math.round((pane.y + pane.h / 2) * k)), x, x).rgbs[0];
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  expect(middle).toEqual([40, 40, 40]);
  fixtures.holdKept(0);
  await hush.key(".", "cmd");
  await hush.waitFor("the held load stopped", s => !s.page?.loading && !s.toolbar.load.shown);
});

// Hush draws Chromium's arrow in place of WebKit's sliding page: a dark half circle that comes in from the edge
// with the fingers, darkens, grows 10 pt taller once a lift would go, and steps only when the fingers travel 8% of the trackpad.
test("a swipe brings Chromium's arrow in from the edge it goes toward, and only a swipe past the threshold steps", async () => {
  await hush.newTab(fixtures.url("/second?arrow"));
  await hush.waitFor("Second in a new tab", s => s.page?.title === "Second" && !s.page.loading);
  await hush.open(fixtures.url("/third?arrow"));
  let s = await hush.waitFor("Third after it", s => s.page?.title === "Third" && !s.page.loading);
  const page = await hush.waitForPage("/third?arrow", p => p.url() === fixtures.url("/third?arrow"));
  await page.evaluate(() => new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));
  const card = s.sidebar.card;
  const [x, y] = center(card);

  // Half the threshold shows half the circle at its lightest past a quarter, on the left edge for back.
  await hush.swipe(x, y, 40, { release: false });
  s = await hush.state();
  expect(s.page.swipeArrow).toMatchObject({ back: true, finished: false });
  expect(s.page.swipeArrow.amount).toBeCloseTo(0.5, 2);
  expect(s.page.swipeArrow.alpha).toBeCloseTo(0.5, 2);
  const half = s.page.swipeArrow.frame;
  expect([half.w, half.h].map(Math.round)).toEqual([140, 140]);
  expect(half.x + half.w - card.x).toBeCloseTo(35, 0);
  expect(half.y + half.h / 2).toBeCloseTo(card.y + card.h / 2, 0);
  // Past the threshold it grows and darkens, and the page still shows Third under it.
  await hush.swipe(x, y, 50, { press: false, release: false });
  s = await hush.state();
  expect(s.page.swipeArrow).toMatchObject({ back: true, finished: true, alpha: 0.75, amount: 1 });
  expect([Math.round(s.page.swipeArrow.frame.h), s.page.title]).toEqual([150, "Third"]);
  await hush.capture("swipe arrow back");
  await hush.swipe(x, y, 0, { press: false, ms: 16 });
  s = await hush.waitFor("back on Second", s => s.page?.title === "Second" && s.page.swipeArrow === null);
  expect(s.page.canGoForward).toBe(true);

  // A swipe short of the threshold steps nowhere, and fingers moving left bring the arrow in from the right edge and go forward.
  await hush.swipe(x, y, 60);
  await Bun.sleep(500);
  expect((await hush.state()).page.title).toBe("Second");
  await hush.swipe(x, y, -100, { release: false });
  s = await hush.state();
  expect(s.page.swipeArrow).toMatchObject({ back: false, finished: true });
  expect(s.page.swipeArrow.frame.x).toBeCloseTo(card.x + card.w - 70, 0);
  await hush.swipe(x, y, 0, { press: false, ms: 16 });
  await hush.waitFor("forward on Third", s => s.page?.title === "Third" && s.page.swipeArrow === null);
  await hush.key("w", "cmd");
});

// A shop adds its #fragment before its title, so the title has to find the visit's row without it.
test("a page that adds a fragment before its title keeps that title in its history row", async () => {
  await hush.newTab(fixtures.url("/late-title"));
  await hush.waitFor("the late title", s => s.page?.title === "Late title");
  const rows = (await hush.call("debug.history", { space: "general", search: "late-title" })).rows;
  expect(rows.map((r: any) => [r.url, r.title])).toEqual([[fixtures.url("/late-title"), "Late title"]]);
  await hush.key("w", "cmd");
});
