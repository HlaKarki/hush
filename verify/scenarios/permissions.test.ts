import { afterAll, beforeAll, expect, test } from "bun:test";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center, row } from "../lib/sidebar";

// S23 site permissions on the user's tabs: a site's ask shows a prompt on its own tab, Allow and Don't Allow stick for the
// site, the close button and leaving the page don't, and Reset Site Permissions forgets the saved answers. Pop-ups
// that no click opened ask the same way, with Open and Always Allow, or Don't Allow on a page with no host.
// Only location and notifications, since camera and microphone would bring up macOS's own prompt on the user's screen.
// An allowed site's notification is a banner of Hush's own: a click tells the site and shows its tab, a button or a
// close tells the site alone, and a site may show its page only within 2 s of the user's pick.
// WebKit has no Web MIDI, so each ask but the notifications one is for location, with the answers kept in Hush's
// own permissions.json. A test presses Don't Allow or the close button on those and never Allow, since a grant of
// location makes macOS ask on the user's screen. WebKit asks for notifications only inside a click, so its banner checks click
// the page, and it hands an app no worker buttons.
const fixtures = serveFixtures();
const local = (path: string) => fixtures.url(path).replace("127.0.0.1", "localhost");
const port = new URL(fixtures.url("/")).port;
let hush: Hush;
let mcp: Mcp | undefined;

beforeAll(async () => {
  hush = await Hush.launch("permissions", { cdp: false, args: ["--hush-url", fixtures.url("/hello")] });
  await hush.waitFor("the hello page", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  mcp?.kill();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const asked = () => (hush.log().match(/permission ask from/g) ?? []).length;
const open = (s: any) => s.tabs.general.open;
let first: string;

test("a site's location ask shows the prompt, and the close button turns it down", async () => {
  const ask = { page: "/geo", line: "Know your location", kind: "location" };
  await hush.call("debug.motion", { clear: true });
  await hush.open(fixtures.url(ask.page));
  const shown = await hush.waitFor("the prompt", s => s.permission !== null);
  // A site asks without the user doing anything, so the prompt grows in once instead of popping.
  expect(shown.motion.filter((m: any) => m.view === "permission")).toEqual([{ view: "permission", kind: "enter", duration: 0.18, scale: 0.97, reduced: false }]);
  expect(shown.permission).toMatchObject({ site: `127.0.0.1:${port}`, title: `127.0.0.1:${port} wants to`, lines: [ask.line] });
  // Hush draws the buttons itself: the main action keeps a fill and the other is plain.
  expect(shown.permission).toMatchObject({ buttons: ["Don't Allow", "Allow"], roles: ["plain", "primary"] });
  expect(shown.asks).toEqual([{ tab: shown.tabs.general.active, site: `127.0.0.1:${port}`, kinds: [ask.kind] }]);
  first = shown.tabs.general.active;
  await hush.capture("location-prompt");
  await hush.click(...center(shown.permission.close));
  const closed = await hush.waitFor("location turned down", s => s.page.title === "geo denied");
  expect(closed.permission).toBeNull();
  expect(closed.asks).toEqual([]);
});

// The first test's close kept nothing, so the same site asks here again.
test("Don't Allow denies location and a reload is denied without a prompt", async () => {
  const ask = { page: "/geo?n=1", again: "/geo?n=2", line: "Know your location", denied: "geo denied" };
  await hush.open(fixtures.url(ask.page));
  const shown = await hush.waitFor("the prompt", s => s.permission?.lines?.[0] === ask.line);
  await hush.click(...center(shown.permission.deny));
  const denied = await hush.waitFor("the ask denied", s => s.page.title === ask.denied);
  expect(denied.permission).toBeNull();

  const before = asked();
  const saved = () => (hush.log().match(/permission denied by a saved answer/g) ?? []).length;
  const denials = saved();
  await hush.open(fixtures.url(ask.again));
  // WebKit shows a load's address before the old page's title goes, so the saved answer's log line says the new page asked.
  await hush.waitFor("the saved answer", () => saved() > denials);
  await hush.waitFor("the reload denied", s => s.page.url.endsWith("?n=2") && s.page.title === ask.denied);
  expect(asked()).toBe(before);
});

test("the close button leaves the answer open, and leaving the page drops the prompt", async () => {
  const ask = { page: "/geo", again: "/geo?n=2", closed: "geo denied" };
  await hush.newTab(local(ask.page));
  const shown = await hush.waitFor("the localhost prompt", s => s.permission?.site === `localhost:${port}`);
  await hush.hover(...center(shown.permission.close));
  expect((await hush.state()).lit).toEqual(["Close"]);
  await hush.hover(shown.sidebar.card.x + 200, shown.sidebar.card.y + 400);
  expect((await hush.state()).lit).toEqual([]);
  await hush.click(...center(shown.permission.close));
  const closed = await hush.waitFor("the answer left open", s => s.page.title === ask.closed);
  expect(closed.permission).toBeNull();

  await hush.open(local(ask.again));
  await hush.waitFor("the second ask", s => s.page.url.endsWith("?n=2") && s.permission?.site === `localhost:${port}`);
  await hush.open(local("/hello"));
  const left = await hush.waitFor("the prompt gone", s => s.page.title === "Hello" && s.permission === null);
  expect(left.asks).toEqual([]);
  expect(hush.log()).toContain("permission ask dropped");
});

test("a background tab's ask waits for its tab", async () => {
  const ask = { page: "/geo?script", idle: "Geo", asking: "geo asking", line: "Know your location", answer: "deny", answered: "geo denied" };
  await hush.newTab(local(ask.page));
  const loaded = await hush.waitFor("the late page", s => s.page.title === ask.idle && !s.page.loading);
  const late = loaded.tabs.general.active;
  await hush.click(...center(row(loaded, first).frame));
  const away = await hush.waitFor("the first tab shown", s => s.tabs.general.active === first);
  // The page must not ask before the switch lands, or this step proves nothing.
  expect(open(away).find((t: any) => t.id === late).title).toBe(ask.idle);
  // WebKit drops a hidden page's process to background priority, which a loaded Mac starves of timers, so the test's script asks.
  expect((await hush.call("debug.eval", { tab: late, js: "ask(); return document.visibilityState" })).value).toBe("hidden");
  const hidden = await hush.waitFor("the hidden tab asking", s => open(s).find((t: any) => t.id === late).title === ask.asking);
  expect(hidden.permission).toBeNull();
  await hush.capture("background-ask");

  await hush.click(...center(row(hidden, late).frame));
  const shown = await hush.waitFor("the late prompt", s => s.tabs.general.active === late && s.permission?.site === `localhost:${port}`);
  expect(shown.permission.lines).toEqual([ask.line]);
  await hush.click(...center(shown.permission[ask.answer]));
  await hush.waitFor("the late ask answered", s => s.page.title === ask.answered && s.permission === null);
});

test("Reset Site Permissions forgets the site's answers", async () => {
  const state = await hush.state();
  await hush.click(...center(row(state, first).frame));
  const ask = { denied: "geo denied", again: "/geo?n=3", closed: "geo denied" };
  await hush.waitFor("the first tab shown", s => s.tabs.general.active === first && s.page.title === ask.denied);
  await hush.menu(...center(row(state, first).frame), "Reset Site Permissions");
  await hush.waitFor("the reset toast", s => s.toast.shown && s.toast.text === `Reset permissions for 127.0.0.1:${port}`);
  await hush.menu(...center(row(state, first).frame), "Reset Site Permissions");
  await hush.waitFor("the empty reset toast", s => s.toast.text === `127.0.0.1:${port} has no saved permissions`);

  await hush.open(fixtures.url(ask.again));
  const shown = await hush.waitFor("the site asking again", s => s.permission?.site === `127.0.0.1:${port}`);
  await hush.capture("asked-again");
  await hush.click(...center(shown.permission.close));
  await hush.waitFor("the answer left open", s => s.page.title === ask.closed && s.permission === null);
});

const popupAsks = () => (hush.log().match(/pop-ups from .* waiting for the user/g) ?? []).length;
const popped = (s: any) => s.popups.filter((p: any) => p.title === "Popped").length;

test("a pop-up no click opened is blocked, and Open lets it through once", async () => {
  await hush.open(fixtures.url("/pops"));
  // The prompt can show before the page's script retitles itself after window.open fails, so the wait covers both.
  const shown = await hush.waitFor("the pop-up prompt", s => s.permission?.lines?.[0] === "Open a pop-up window" && s.page.title === "Pops blocked");
  expect(shown.permission).toMatchObject({ site: `127.0.0.1:${port}`, title: `127.0.0.1:${port} wants to`, buttons: ["Always Allow", "Open"] });
  expect(popped(shown)).toBe(0);
  await hush.capture("popup-prompt");
  await hush.click(...center(shown.permission.allow));
  const opened = await hush.waitFor("the pop-up window", s => popped(s) === 1 && s.permission === null);
  expect(opened.asks).toEqual([]);
  await hush.waitFor("the pop-up closed itself", s => popped(s) === 0);

  await hush.open(fixtures.url("/pops?again"));
  await hush.waitFor("blocked again", s => s.page.title === "Pops blocked" && s.permission?.lines?.[0] === "Open a pop-up window");
  await hush.open(fixtures.url("/hello"));
  const left = await hush.waitFor("the prompt gone with the page", s => s.page.title === "Hello" && s.permission === null);
  expect(left.asks).toEqual([]);
  expect(popped(left)).toBe(0);

  // A data: page has no host, so it asks without Always Allow.
  const target = JSON.stringify(fixtures.url("/popped"));
  const script = `document.title += window.open(${target}, "_blank", "width=420,height=320") ? " opened" : " blocked"`;
  await hush.open(`data:text/html,<title>Data</title><script>${script}</script>`);
  const hostless = await hush.waitFor("the data page's prompt",
    s => s.page.title === "Data blocked" && s.permission?.site === "This page");
  expect(hostless.permission).toMatchObject({ title: "This page wants to", buttons: ["Don't Allow", "Open"] });
  await hush.click(...center(hostless.permission.allow));
  await hush.waitFor("the data page's pop-up", s => popped(s) === 1 && s.permission === null);
  await hush.waitFor("that pop-up closed itself", s => popped(s) === 0);
});

test("Always Allow lets the site's pop-ups through, and Reset Site Permissions takes that back", async () => {
  await hush.open(local("/pops"));
  const shown = await hush.waitFor("the localhost pop-up prompt", s => s.permission?.site === `localhost:${port}`);
  await hush.click(...center(shown.permission.deny));
  await hush.waitFor("the pop-up window", s => popped(s) === 1 && s.permission === null);
  await hush.waitFor("the pop-up closed itself", s => popped(s) === 0);

  const before = popupAsks();
  await hush.open(local("/pops?n=2"));
  await hush.waitFor("opened with no prompt", s => s.page.title === "Pops opened" && popped(s) === 1);
  expect(popupAsks()).toBe(before);
  const state = await hush.waitFor("the pop-up closed itself", s => popped(s) === 0);

  const tab = state.tabs.general.active;
  await hush.menu(...center(row(state, tab).frame), "Reset Site Permissions");
  await hush.waitFor("the reset toast", s => s.toast.text === `Reset permissions for localhost:${port}`);
  await hush.open(local("/pops?n=3"));
  const again = await hush.waitFor("blocked after the reset", s => s.page.title === "Pops blocked" && s.permission?.site === `localhost:${port}`);
  await hush.click(...center(again.permission.close));
  await hush.waitFor("the prompt closed", s => s.permission === null);
  expect(popped(await hush.state())).toBe(0);

  // The reset took the site's location too, so its pop-up window asks, and the ask shows in that window, which grows to hold it.
  const ask = { page: "/geopop", line: "Know your location", answer: "deny", answered: "geo denied" };
  await hush.open(local(ask.page));
  const blocked = await hush.waitFor("the pop-up prompt", s => s.permission?.lines?.[0] === "Open a pop-up window");
  await hush.click(...center(blocked.permission.deny));
  const asking = await hush.waitFor("the prompt in the pop-up window", s => s.popups[0]?.permission);
  expect(asking.permission).toBeNull();
  expect(asking.popups[0].permission).toMatchObject({ site: `localhost:${port}`, lines: [ask.line], buttons: ["Don't Allow", "Allow"] });
  const { frame } = asking.popups[0].permission;
  expect([frame.x, frame.y]).toEqual([10, 10]);
  expect(asking.popups[0].size.w).toBeGreaterThanOrEqual(frame.w + 20);
  await hush.popup().capture("popup-location");
  await hush.popup().click(...center(asking.popups[0].permission[ask.answer]));
  await hush.waitFor("the ask answered in the pop-up window", s => s.popups[0]?.title === ask.answered && !s.popups[0].permission);
  await hush.popup().key("w", "cmd");
  await hush.waitFor("the pop-up window gone", s => s.popups.length === 0);
});

test("a window.open 1.8 s after the user's key opens its tab, and one 6 s after it asks first", async () => {
  const before = popupAsks();
  const opened = (s: any, ms: number) => s.tabs.general.open.some((t: any) => t.url === fixtures.url(`/second?after=${ms}`));
  await hush.open(fixtures.url("/opens-later?ms=1800"));
  await hush.waitFor("the page painted", s => s.page?.title === "Opens ready" && !s.page.loading);
  await hush.key("a");
  const soon = await hush.waitFor("the tab it opened 1.8 s later", s => opened(s, 1800), 6000);
  expect(soon.permission).toBeNull();
  expect(popupAsks()).toBe(before);

  await hush.open(fixtures.url("/opens-later?ms=6000"));
  await hush.waitFor("the page painted", s => s.page?.title === "Opens ready" && !s.page.loading);
  await hush.key("a");
  const late = await hush.waitFor("the ask 6 s later", s => s.page?.title === "Opens blocked" && s.permission?.lines?.[0] === "Open a pop-up window", 10000);
  expect(opened(late, 6000)).toBe(false);
  expect(popupAsks()).toBe(before + 1);
  await hush.click(...center(late.permission.allow));
  await hush.waitFor("its tab after Open", s => opened(s, 6000) && s.permission === null);
}, 30000);

const notes = (s: any) => s.notifications.filter((n: any) => n.site !== undefined);
const titled = (s: any, id: string) => open(s).find((t: any) => t.id === id)?.title;
const banners = (what: string) => (hush.log().match(new RegExp(`banner ${what}: site-\\d+`, "g")) ?? []).map(line => line.split(": ")[1]);
const showFirst = async () => {
  await hush.click(...center(row(await hush.state(), first).frame));
  await hush.waitFor("the first tab shown", s => s.tabs.general.active === first);
};
let noteTab: string;
// WebKit answers a load's ask denied without a word to Hush, so the page asks again inside a click.
const clickToAsk = async (denied: string) => {
  const before = asked();
  const loaded = await hush.waitFor("the load's ask turned down", s => s.page?.title === denied && !s.page.loading);
  expect(loaded.permission).toBeNull();
  expect(asked()).toBe(before);
  await hush.click(...center(loaded.panes[0].frame));
};

// The engine hands a site's notification to Hush and calls no macOS API, so this Allow can't put a banner on the user's screen.
test("a site's notification posts a banner, the same tag replaces it and the site's close takes it down", async () => {
  await hush.newTab(local("/notes"));
  await clickToAsk("notes denied");
  const asking = await hush.waitFor("the notifications prompt", s => s.permission?.lines?.[0] === "Show notifications");
  await hush.click(...center(asking.permission.allow));
  const posted = await hush.waitFor("the banner", s => notes(s).length === 1 && s.page.title === "notes granted show");
  noteTab = posted.tabs.general.active;
  expect(notes(posted)).toEqual([{ site: 1, title: "Build done", subtitle: `localhost:${port}`, body: "All 12 checks passed", buttons: [], sound: true, icon: true }]);

  await hush.open(local("/notes#again"));
  const again = await hush.waitFor("the replacement", s => notes(s)[0]?.title === "Build failed" && s.page.title.endsWith("show close show"));
  expect(notes(again)).toEqual([{ site: 1, title: "Build failed", subtitle: `localhost:${port}`, body: "2 checks failed", buttons: [], sound: false, icon: true }]);

  await hush.open(local("/notes#close"));
  await hush.waitFor("the banner taken down", s => notes(s).length === 0 && s.page.title.endsWith("show close show close"));
  expect(banners("taken down")).toEqual(["site-1"]);

  await hush.open(local("/notes#again-loud"));
  const loud = await hush.waitFor("a new banner", s => notes(s).length === 1);
  expect(notes(loud)[0]).toMatchObject({ site: 2, sound: true });
  expect(hush.log()).not.toMatch(/Build done|Build failed|checks/);
});

test("a click on a site's banner tells the page and shows its tab, and a dismissed banner tells the page too", async () => {
  await showFirst();
  await hush.call("debug.notification", { site: 2 });
  const clicked = await hush.waitFor("the posting tab shown", s => s.tabs.general.active === noteTab && s.page.title.endsWith("show click"));
  expect(notes(clicked)).toEqual([]);
  expect(banners("clicked")).toEqual(["site-2"]);

  await hush.open(local("/notes#again"));
  await hush.waitFor("the next banner", s => notes(s)[0]?.site === 3);
  await showFirst();
  await hush.call("debug.notification", { site: 3, dismiss: true });
  const dismissed = await hush.waitFor("the page told", s => titled(s, noteTab)?.endsWith("show click close show close"));
  expect(dismissed.tabs.general.active).toBe(first);
  expect(notes(dismissed)).toEqual([]);
  expect(banners("dismissed")).toEqual(["site-3"]);
  await expect(hush.call("debug.notification", { site: 3 })).rejects.toThrow(/no notification site-3/);
});

// A click or a button lets the site show its page for 2 s, so the worker's late ask after Later is turned down.
test("a service worker's banner carries no buttons and a click lets the worker show its tab", async () => {
  await hush.newTab(local("/notes-worker"));
  const posted = await hush.waitFor("the worker's banner", s => notes(s).length === 1 && s.page.title === "worker granted posted", 15000);
  const tab = posted.tabs.general.active;
  expect(notes(posted)[0]).toMatchObject({ site: 4, title: "New message", subtitle: `localhost:${port}`, body: "Lunch at noon?", sound: true, buttons: [] });
  await showFirst();
  await hush.call("debug.notification", { site: 4 });
  // A test page never has focus, so the worker's focus() answers a client that isn't focused.
  const shown = await hush.waitFor("the worker's tab shown", s => s.tabs.general.active === tab && s.page.title === "worker granted posted picked:body focused:false");
  expect(notes(shown)).toEqual([]);
  expect(banners("clicked")).toEqual(["site-2", "site-4"]);
  await hush.capture("site-notes");
});

// WebKit keeps a notifications answer in each open page's own context, so a reset and a grant both have to reach the site's other open pages.
test("Reset Site Permissions takes the notifications grant back from the site's open pages, and a grant on another tab reaches them again", async () => {
  let state = await hush.state();
  await hush.click(...center(row(state, noteTab).frame));
  await hush.waitFor("the notes tab shown", s => s.tabs.general.active === noteTab);
  await hush.open(local("/notes#perm"));
  state = await hush.waitFor("the grant read", s => titled(s, noteTab)?.endsWith("close granted"));
  await hush.menu(...center(row(state, noteTab).frame), "Reset Site Permissions");
  await hush.waitFor("the reset toast", s => s.toast.shown && s.toast.text === `Reset permissions for localhost:${port}`);
  await hush.open(local("/notes#perm-again"));
  await hush.waitFor("the grant gone", s => titled(s, noteTab)?.endsWith("granted default"));

  await hush.newTab(local("/notes"));
  await clickToAsk("notes denied");
  const asking = await hush.waitFor("the notifications prompt", s => s.permission?.lines?.[0] === "Show notifications");
  await hush.click(...center(asking.permission.allow));
  await hush.waitFor("the other tab's grant", s => s.page.title === "notes granted show");
  state = await hush.state();
  await hush.click(...center(row(state, noteTab).frame));
  await hush.waitFor("the notes tab shown", s => s.tabs.general.active === noteTab);
  await hush.open(local("/notes#perm-third"));
  await hush.waitFor("the grant back", s => titled(s, noteTab)?.endsWith("default granted"));
});

// The spec answers an ask with the site's answer once it has one, so a site that asks at load never nags the user for a grant they gave.
test("a site the user allowed reads granted when it asks at load, a denied one reads denied, and a tab's own close() takes down only its banner", async () => {
  const before = asked();
  const posted = banners("posted").length;
  await hush.newTab(local("/notes?tag=a"));
  await hush.waitFor("the first tab's banner", s => s.page.title === "notes granted show" && banners("posted").length === posted + 1);
  await hush.newTab(local("/notes?tag=b"));
  await hush.waitFor("the second tab's banner", s => s.page.title === "notes granted show" && banners("posted").length === posted + 2);
  expect(asked()).toBe(before);
  const [a, b] = banners("posted").slice(-2);
  await hush.open(local("/notes?tag=b#close"));
  const closed = await hush.waitFor("the second tab's banner taken down", s => s.page.title.endsWith("show close") && banners("taken down").includes(b));
  expect(banners("taken down")).not.toContain(a);
  expect(notes(closed).map((n: any) => `site-${n.site}`)).toContain(a);

  await hush.newTab(fixtures.url("/notes"));
  await clickToAsk("notes denied");
  const asking = await hush.waitFor("the 127.0.0.1 prompt", s => s.permission?.lines?.[0] === "Show notifications");
  await hush.click(...center(asking.permission.deny));
  await hush.waitFor("notifications denied", s => s.page.title === "notes denied" && s.permission === null);
  const denied = asked();
  await hush.open(fixtures.url("/notes?n=2"));
  await hush.waitFor("the load's ask denied", s => s.page.url.endsWith("?n=2") && s.page.title === "notes denied" && !s.page.loading);
  expect(asked()).toBe(denied);
});

const execute = async (code: string) => (await mcp!.tool("execute", { task: "notes", code })).text;

// A task's page is Claude's, so a notifications grant the user made never reaches it and its own ask comes back as a refusal.
test("a task's page on a site the user allowed reads denied, posts nothing and reports its refused ask", async () => {
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  expect((await mcp.tool("task_start", { name: "notes", space: "general", allow: ["localhost"] })).isError).toBe(false);
  const posted = banners("posted").length;
  const loaded = await execute(`await page.goto(${JSON.stringify(local("/noteask"))}); await page.waitForFunction(() => document.title.startsWith("asked 1 ")); return await page.title()`);
  expect(loaded).toStartWith("value: asked 1 denied\n");
  const clicked = await execute(`await page.click("div"); await page.waitForFunction(() => document.title.startsWith("asked 2 "));
    const shown = await page.evaluate(() => new Promise(done => { const note = new Notification("Task note"); note.onshow = () => done("shown"); note.onerror = () => done("error") }));
    return await page.evaluate(() => document.title + " " + Notification.permission) + " " + shown`);
  expect(clicked).toStartWith("value: asked 2 denied denied error\n");
  expect(clicked).toContain(`events:\n  refused notifications for ${local("/")}`);
  expect(banners("posted").length).toBe(posted);
});

// A worker can outlive every page of its site in a process no open page shares, so only Hush's own check of the saved answer stops its post.
test("a service worker that posts after the user put its site's pages away and reset the site posts no banner", async () => {
  let state = await hush.state();
  const worker = open(state).find((t: any) => new URL(t.url).pathname === "/notes-worker").id;
  await hush.click(...center(row(state, worker).frame));
  await hush.waitFor("the worker tab shown", s => s.tabs.general.active === worker);
  await hush.open(local("/notes-worker#later"));
  await hush.waitFor("the worker asked to post later", s => s.page.title.endsWith(" later"));
  const posted = banners("posted").length;
  for (const tab of open(state).filter((t: any) => new URL(t.url).hostname === "localhost" && t.id !== noteTab)) {
    state = await hush.state();
    await hush.click(...center(row(state, tab.id).frame));
    await hush.waitFor("the site's tab shown", s => s.tabs.general.active === tab.id);
    await hush.key("w", "cmd");
    await hush.waitFor("the site's tab closed", s => !open(s).some((t: any) => t.id === tab.id));
  }
  state = await hush.state();
  const elsewhere = open(state).find((t: any) => new URL(t.url).hostname !== "localhost").id;
  await hush.click(...center(row(state, elsewhere).frame));
  await hush.waitFor("another site's tab shown", s => s.tabs.general.active === elsewhere);
  expect((await hush.call("debug.sleep", { tab: noteTab })).slept).toBe(true);
  state = await hush.state();
  await hush.menu(...center(row(state, noteTab).frame), "Reset Site Permissions");
  await hush.waitFor("the reset toast", s => s.toast.text === `Reset permissions for localhost:${port}`);
  fixtures.letLater();
  // WebKit turns the post down itself when the reset reaches the worker's process first, else lets it resolve and Hush drops it, so the worker hears it close the way a banner the user closed would.
  const outcomes = [["closed", "listed:0", "posted"], ["listed:0", "refused"]].map(said => said.join());
  const heard = () => fixtures.said().sort().join();
  await hush.waitFor("the worker's late post", () => outcomes.includes(heard()), 10000);
  expect(banners("posted").length).toBe(posted);
  if (heard().includes("posted")) expect(hush.log()).toContain("a site notification with no saved allow was dropped");
});

test("a grant the user makes later never reaches the task's page", async () => {
  await hush.newTab(local("/notes?tag=again"));
  await clickToAsk("notes denied");
  const asking = await hush.waitFor("the notifications prompt", s => s.permission?.lines?.[0] === "Show notifications");
  await hush.click(...center(asking.permission.allow));
  const granted = await hush.waitFor("the user's grant", s => s.page.title === "notes granted show");
  expect(await execute("return await page.evaluate(() => Notification.permission)")).toStartWith("value: denied\n");
  expect((await mcp!.tool("task_end", { task: "notes" })).isError).toBe(false);
  // The relaunch check makes its own grant, so the site goes back to never answered.
  await hush.menu(...center(row(granted, granted.tabs.general.active).frame), "Reset Site Permissions");
  await hush.waitFor("the reset toast", s => s.toast.text === `Reset permissions for localhost:${port}`);
});

test("a private window's notifications ask is turned down with no prompt", async () => {
  const before = asked();
  await hush.key("N", "cmd", "shift");
  let s = await hush.waitFor("a private window", s => s.windows.length === 2);
  const win = 1;
  const w = hush.window(win);
  await w.key("t", "cmd");
  await hush.waitFor("its command bar", s => s.windows[win].commandBar.shown && s.windows[win].commandBar.inField);
  await w.type(local("/noteask"));
  await w.key("return");
  const loaded = await hush.waitFor("the load's ask turned down", s => s.windows[win].page?.title === "asked 1 denied" && !s.windows[win].page.loading);
  const page = loaded.windows[win].page.frame;
  await w.click(page.x + page.w / 2, page.y + page.h / 2);
  s = await hush.waitFor("the click's ask turned down", s => s.windows[win].page?.title === "asked 2 denied");
  expect(s.windows[win].permission).toBeNull();
  expect(asked()).toBe(before);
  await w.key("w", "cmd", "shift");
  await hush.waitFor("no private window", s => s.windows.length === 1);
});

test("a relaunch keeps the site's grant, so its ask at load reads granted and its banner carries the icon it served unless the icon passes 1 MB", async () => {
  await hush.newTab(local("/notes?tag=kept"));
  await clickToAsk("notes denied");
  const asking = await hush.waitFor("the notifications prompt", s => s.permission?.lines?.[0] === "Show notifications");
  await hush.click(...center(asking.permission.allow));
  await hush.waitFor("the user's grant", s => s.page.title === "notes granted show");
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("permissions", { cdp: false, dir: hush.dir });
  await hush.newTab(local("/notes?tag=relaunch&title=Served&served"));
  const posted = await hush.waitFor("the banner after the relaunch", s => s.page?.title === "notes granted show" && notes(s).some((n: any) => n.title === "Served"));
  expect(notes(posted).find((n: any) => n.title === "Served")).toMatchObject({ subtitle: `localhost:${port}`, body: "All 12 checks passed", icon: true });
  // A site can tell an icon fetch by its user agent, so the icon goes out with the one its page sent.
  expect(new Set(fixtures.userAgents("/note-icon.svg"))).toEqual(new Set(fixtures.userAgents("/notes")));
  await hush.newTab(local("/notes?tag=big&title=Big&served=big"));
  const big = await hush.waitFor("the banner with a 2 MB icon", s => s.page?.title === "notes granted show" && notes(s).some((n: any) => n.title === "Big"));
  // Chromium loads the icon itself, and Hush reads at most 1 MB of the one WebKit names.
  expect(notes(big).find((n: any) => n.title === "Big")).toMatchObject({ body: "All 12 checks passed", icon: false });
});
