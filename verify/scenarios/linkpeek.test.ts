import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S36 link peek: a pinned tab's link to another site opens in a Peek over the page, the way Arc's Peek does. Cmd+W
// closes it at once while the X and a click on the dimmed page fade it out, Cmd+O moves it into a tab the pinned tab
// opened at once while its expand button grows it there, and its permission asks use the prompt. A script's own move and an unpinned tab's link move
// the tab as before, and Shift+click on any link peeks.
const fixtures = serveFixtures();
const port = new URL(fixtures.url("/")).port;
let hush: Hush;
let pinned: string;

beforeAll(async () => {
  hush = await Hush.launch("linkpeek", { args: ["--hush-url", fixtures.url("/peek")] });
  await hush.waitFor("the start tab", s => s.page?.title === "Peek");
  await hush.key("d", "cmd", "shift");
  const s = await hush.waitFor("the tab pinned", s => general(s).pinned.length === 1 && general(s).open.length === 0);
  pinned = general(s).pinned[0].id;
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const general = (s: any) => s.tabs.general;
const leaves = (s: any) => s.motion.filter((m: any) => m.view === "peek" && m.kind === "exit");
// 127.0.0.1 and localhost reach the same fixture server as two sites.
const other = (path: string) => `http://localhost:${port}${path}`;

// The fixture stacks its targets in rows a fifth of the page tall, so a click aims at a row's middle.
// Chromium can drop a click on a page that hasn't drawn since its navigation, so a tap after a back waits for two frames.
const drawn = (page: { evaluate: Function }) => page.evaluate(() => new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));

async function tap(id: "link" | "blank" | "open" | "ask" | "same", modifiers: string[] = []) {
  const card = (await hush.state()).sidebar.card;
  const row = ["link", "blank", "open", "ask", "same"].indexOf(id);
  await hush.click(card.x + card.w / 2, card.y + (card.h * (row + 0.5)) / 5, "left", 1, modifiers);
}

test("a click on a link to another site opens a Peek over the pinned tab, and Cmd+W closes it", async () => {
  const before = await hush.state();
  await hush.call("debug.motion", { clear: true });
  await tap("link");
  const s = await hush.waitFor("the Peek on Second", s => s.peek?.title === "Second" && !s.peek.loading && s.peek.focused);
  // The Peek covers most of the page, so it grows in once, a little slower than the answer card, and its loads don't move it again.
  expect(s.motion.filter((m: any) => m.view === "peek")).toEqual([{ view: "peek", kind: "enter", duration: 0.25, scale: 0.97, reduced: false }]);
  expect(s.peek).toMatchObject({ tab: pinned, url: other("/second"), shown: true });
  expect(general(s).open).toEqual([]);
  expect(general(s).active).toBe(pinned);
  expect(s.page.url).toBe(fixtures.url("/peek"));
  expect(s.counts.pages).toBe(before.counts.pages + 1);
  expect(s.peek.frame.x).toBeGreaterThan(s.peek.dim.x);
  expect(s.peek.page.y).toBeGreaterThan(s.peek.frame.y);
  expect(s.tips).toContainEqual(["Open in New Tab", "Open in New Tab ⌘O"]);
  await hush.capture("peek");

  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the Peek closed", s => s.peek === null && s.counts.pages === before.counts.pages);
  expect(leaves(closed)).toEqual([]);
  expect(general(closed).pinned[0].loaded).toBe(true);
  expect(closed.page.url).toBe(fixtures.url("/peek"));
  expect(closed.responder.inPage).toBe(true);
});

test("a target=_blank link and a window.open without features peek too, and the X fades them out", async () => {
  const before = await hush.state();
  await tap("blank");
  let s = await hush.waitFor("the new tab link's Peek", s => s.peek?.url === other("/third") && s.peek.title === "Third");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.peek.close));
  s = await hush.waitFor("the Peek faded and its page closed", s => s.peek === null && s.counts.pages === before.counts.pages);
  expect(leaves(s)).toEqual([{ view: "peek", kind: "exit", duration: 0.15, scale: null, reduced: false }]);

  await tap("open");
  s = await hush.waitFor("the window.open Peek", s => s.peek?.url === other("/third") && s.peek.title === "Third");
  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.click(...center(s.peek.close));
  s = await hush.waitFor("the Peek closed under Reduce Motion", s => s.peek === null && s.counts.pages === before.counts.pages);
  await hush.call("debug.motion", { reduced: false });
  expect(leaves(s)).toEqual([{ view: "peek", kind: "exit", duration: 0.1, scale: null, reduced: true }]);
  expect(general(s).open).toEqual([]);
});

test("the Peek page's permission ask shows the prompt for its site, and closing the Peek dismisses it", async () => {
  await tap("ask");
  // WebKit answers a load's notifications ask denied without asking Hush, so there the Peek's page asks again inside a click.
  const loaded = await hush.waitFor("the Peek's load ask turned down", s => s.peek?.title === "notes denied" && !s.peek.loading);
  expect(loaded.permission).toBeNull();
  await hush.click(...center(loaded.peek.page));
  await hush.waitFor("the Peek's notifications prompt", s => s.peek !== null && s.permission?.site === `localhost:${port}` &&
    s.permission.lines[0] === "Show notifications");
  await hush.key("w", "cmd");
  await hush.waitFor("the prompt gone with the Peek", s => s.peek === null && s.permission === null);
});

test("Cmd+O moves the Peek into a tab the pinned tab opened at once, its expand button grows the page into the tab, and Cmd+[ at its start shows the pinned tab", async () => {
  const grows = (s: any) => s.motion.filter((m: any) => m.view === "peekExpand");
  await tap("link");
  await hush.waitFor("the Peek on Second", s => s.peek?.title === "Second");
  await hush.call("debug.motion", { clear: true });
  await hush.key("o", "cmd");
  let s = await hush.waitFor("the Peek as a tab", s => s.peek === null && general(s).open.length === 1 && s.page?.title === "Second");
  const tab = general(s).open[0];
  expect(general(s).active).toBe(tab.id);
  expect(tab).toMatchObject({ opener: pinned, url: other("/second") });
  expect(s.toolbar.back.enabled).toBe(true);
  expect(grows(s)).toEqual([]);

  await hush.key("[", "cmd");
  s = await hush.waitFor("the pinned tab back", s => general(s).active === pinned && general(s).open.length === 0);
  expect(s.page.url).toBe(fixtures.url("/peek"));

  await tap("link");
  s = await hush.waitFor("the Peek on Second again", s => s.peek?.title === "Second");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.peek.expand));
  s = await hush.waitFor("the Peek grown into a tab", s => s.peek === null && general(s).open.length === 1 && s.page?.title === "Second");
  expect(grows(s)).toEqual([{ view: "peekExpand", kind: "morph", duration: 0.25, scale: null, reduced: false }]);
  expect(general(s).active).toBe(general(s).open[0].id);
  expect(general(s).open[0]).toMatchObject({ opener: pinned, url: other("/second") });
  await hush.key("[", "cmd");
  await hush.waitFor("the pinned tab back again", s => general(s).active === pinned && general(s).open.length === 0);

  await tap("link");
  s = await hush.waitFor("the Peek on Second a third time", s => s.peek?.title === "Second");
  await hush.call("debug.motion", { reduced: true, clear: true });
  await hush.click(...center(s.peek.expand));
  s = await hush.waitFor("the Peek a tab under Reduce Motion", s => s.peek === null && general(s).open.length === 1);
  await hush.call("debug.motion", { reduced: false });
  expect(grows(s)).toEqual([{ view: "peekExpand", kind: "morph", duration: null, scale: null, reduced: true }]);
  await hush.key("[", "cmd");
  await hush.waitFor("the pinned tab back a third time", s => general(s).active === pinned && general(s).open.length === 0);
});

test("a click on the dimmed page behind the Peek fades it out", async () => {
  const before = await hush.state();
  await tap("link");
  const s = await hush.waitFor("the Peek on Second", s => s.peek?.title === "Second");
  await hush.call("debug.motion", { clear: true });
  await hush.click(s.peek.dim.x + (s.peek.frame.x - s.peek.dim.x) / 2, s.peek.dim.y + s.peek.dim.h / 2);
  const closed = await hush.waitFor("the Peek faded and its page closed", s => s.peek === null && s.counts.pages === before.counts.pages);
  expect(leaves(closed)).toEqual([{ view: "peek", kind: "exit", duration: 0.15, scale: null, reduced: false }]);
  expect(closed.page.url).toBe(fixtures.url("/peek"));
});

test("a script's move to another site stays in the pinned tab, and an unpinned tab's link moves the tab", async () => {
  // A Peek needs the user's click within the last second, so this waits out the previous test's click.
  await Bun.sleep(1100);
  const page = await hush.waitForPage("the pinned page", p => p.url() === fixtures.url("/peek"));
  await page.evaluate(() => void setTimeout(() => (location.href = `http://localhost:${location.port}/second`), 0));
  let s = await hush.waitFor("the pinned tab on Second", s => s.page?.url === other("/second") && s.page.title === "Second");
  expect(s.peek).toBeNull();
  expect(general(s).active).toBe(pinned);

  await page.goBack();
  await hush.waitFor("the pinned tab back on Peek", s => s.page?.title === "Peek" && !s.page.loading);
  await drawn(page);
  await hush.key("d", "cmd", "shift");
  await hush.waitFor("the tab unpinned", s => general(s).pinned.length === 0 && general(s).open.length === 1);
  await tap("link");
  s = await hush.waitFor("the tab on Second", s => s.page?.url === other("/second") && s.page.title === "Second");
  expect(s.peek).toBeNull();
  expect(general(s).open.length).toBe(1);
});

test("Shift+click on a link in an unpinned tab opens a Peek, even to the same site", async () => {
  const page = await hush.waitForPage("the tab on Second", p => p.url() === other("/second"));
  await page.goBack();
  const before = await hush.waitFor("the tab back on Peek", s => s.page?.title === "Peek" && !s.page.loading);
  await drawn(page);
  // The pointer on the link shows its pill, which the Peek takes away and keeps away while the pointer moves over the page under it.
  const size = await page.evaluate(() => ({ w: innerWidth, h: innerHeight }));
  await page.mouse.move(size.w / 2, size.h * 0.9);
  await hush.waitFor("the link's pill", s => s.linkStatus !== null);
  await tap("same", ["shift"]);
  let s = await hush.waitFor("the Peek on Second", s => s.peek?.title === "Second" && !s.peek.loading);
  expect(s.linkStatus).toBeNull();
  await page.mouse.move(size.w / 2, size.h * 0.1);
  await page.mouse.move(size.w / 2, size.h * 0.9);
  await drawn(page);
  s = await hush.state();
  expect(s.linkStatus).toBeNull();
  expect(s.peek.url).toBe(fixtures.url("/second"));
  expect(general(s).open.length).toBe(1);
  expect(s.page.url).toBe(fixtures.url("/peek"));

  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the Peek closed", s => s.peek === null && s.counts.pages === before.counts.pages);
  expect(general(closed).open.length).toBe(1);
});
