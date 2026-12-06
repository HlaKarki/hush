import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S27 Developer Tools: Hush opens macOS's Web Inspector, and a local page gets Developer Mode's bar over the card, whose
// buttons open and close its panels. A test instance never opens the inspector: it lists each page's ask in
// devTools.open with the panel asked for. So its checks read who asked for which panel and that a
// close leaves no ask behind. Only the store check connects the real inspector, whose page loads with no window, and
// nothing here covers where it docks or its own window.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("devtools", { args: ["--hush-url", fixtures.url("/menu")] });
  await hush.waitFor("the menu page", s => s.page?.url.endsWith("/menu") && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  // A test connects the real inspector, and WebKit puts it in the card when a later ask finds it closed too early.
  expect(hush.log()).not.toContain("responder WKInspector");
  hush.dropProfile();
});

// Web Inspector asked for on the shown page, as the test instance lists it.
const asked = (s: any) => s.devTools.open as any[];
const ask = (tab: string, panel: string) => ({ tab, panel });

// Web Inspector's own pages keep data like any page, so Hush gives them one store in the engine folder, beside every profile.
test("Web Inspector's pages get Hush's one inspector store in the engine folder, outside every profile", async () => {
  const s = await hush.state();
  const store = { hush: true, persistent: true, outsideProfiles: true, dir: join(s.profile.dir, "Web Inspector") };
  const attached = async () => JSON.stringify((await hush.state()).pageViews).includes("WKInspector");
  // The verb connects the shown page's real inspector, and WebKit opens it for real when it closes before its page loads, so each close waits.
  const inspect = async () => {
    const end = performance.now() + 15000;
    let found: any;
    try {
      while (!(found = await hush.call("debug.inspectorStore")).loaded && performance.now() < end) await Bun.sleep(100);
    } finally {
      expect(await hush.call("debug.inspectorStore", { close: true })).toEqual({ ...store, loaded: true });
    }
    expect(await attached()).toBe(false);
    return found;
  };
  expect(await inspect()).toEqual({ ...store, loaded: true });
  // WebKit keeps a closed frontend's page for a while and hands it to the next connect, so this one has to wait for the new page's load.
  expect(await inspect()).toEqual({ ...store, loaded: true });
  // The store is made once for the whole build, so another tab's inspector gets the same one.
  await hush.newTab(fixtures.url("/menu?second"));
  await hush.waitFor("the second tab", s => s.page?.url.endsWith("/menu?second") && !s.page.loading);
  expect(await inspect()).toEqual({ ...store, loaded: true });
  await hush.key("w", "cmd");
  await hush.waitFor("the second tab closed", s => s.page?.url.endsWith("/menu") && s.tabs.general.open.length === 1);
  expect(await attached()).toBe(false);
  expect(hush.log()).not.toContain("webViewConfiguration is missing");
  expect(hush.log()).not.toContain("off the main thread");
});

// What Developer Mode's bar opened, read from the test instance's own list.
const shows = (what: string, panel: string) => hush.waitFor(what, s => asked(s)[0]?.panel === panel);

test("⌥⌘I asks for Web Inspector on the shown tab and a second press closes it, and ⌥⌘J and ⌥⌘C ask for the console and pick mode", async () => {
  const before = await hush.state();
  const tab = before.tabs.general.active;
  expect(before.devTools).toEqual({ page: before.sidebar.card, open: [] });

  await hush.key("i", "cmd", "opt");
  let s = await hush.waitFor("Web Inspector asked for", s => asked(s).length === 1);
  expect(asked(s)[0]).toMatchObject(ask(tab, "elements"));
  expect(s.devTools.page).toEqual(before.sidebar.card);
  await hush.key("j", "cmd", "opt");
  s = await hush.waitFor("the console asked for", s => asked(s)[0]?.panel === "console");
  expect(asked(s)).toHaveLength(1);
  await hush.key("c", "cmd", "opt");
  s = await hush.waitFor("pick mode asked for", s => asked(s)[0]?.panel === "inspect");
  expect(asked(s)).toHaveLength(1);
  await hush.key("i", "cmd", "opt");
  await hush.waitFor("the ask closed by a second press", s => asked(s).length === 0);
  // Each ask looks up the private calls a real instance makes, and a WebKit without one says so here.
  expect(hush.log()).not.toContain("is missing");
});

test("the page menu's Inspect asks for Web Inspector, a task's page gets none, and closing the tab leaves no ask", async () => {
  const before = await hush.state();
  const card = before.sidebar.card;
  const tab = before.tabs.general.active;
  await hush.call("debug.pageMenu", { pick: "Inspect" });
  await hush.click(card.x + card.w / 4, card.y + card.h / 8, "right");
  const shown = await hush.waitFor("Web Inspector asked for from the menu", s => asked(s)[0]?.panel === "inspect");
  expect(shown.pageMenu.picked).toBe("Inspect");
  expect(shown.pageMenu.items.filter((i: string) => i.startsWith("Inspect"))).toEqual(["Inspect"]);
  // The keys before turned on developer extras for this page, so WebKit lists its own item and Hush adds none.
  expect(hush.log()).toContain("page menu with WebKit's own Inspect Element");

  await hush.newTab(fixtures.url("/hello"));
  const away = await hush.waitFor("the new tab", s => s.page.title === "Hello");
  expect(asked(away)).toHaveLength(1);
  expect(asked(away)[0]).toMatchObject(ask(tab, "inspect"));
  // A sleep drops the page's view, so a tab with Web Inspector up stays awake.
  expect(await hush.call("debug.sleep", { tab })).toEqual({ slept: false });

  const started = await hush.call("task.start", { name: "inspected", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(fixtures.url("/hello"));
  await hush.call("debug.inspect", { page: (page as any).id });
  expect(hush.log()).toContain("no Web Inspector for this page");
  expect(asked(await hush.state())).toHaveLength(1);
  await hush.call("task.end", { name: "inspected" });

  const row = away.sidebar.rows.find((r: any) => r.id === tab).frame;
  await hush.click(row.x + row.w / 2, row.y + row.h / 2);
  await hush.waitFor("the ask still with its tab", s => s.tabs.general.active === tab && asked(s)[0]?.tab === tab);
  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the tab closed", s => s.tabs.general.open.length === 1);
  expect(closed.devTools).toEqual({ page: card, open: [] });
});

test("a local page's Developer Mode bar shows its whole URL over the card, toggles panels, and turns off per site", async () => {
  if ((await hush.state()).devTools.open.length) {
    await hush.key("i", "cmd", "opt");
    await hush.waitFor("DevTools closed", s => s.devTools.open.length === 0);
  }
  const url = fixtures.url("/menu?dev=1");
  await hush.open(url);
  const s = await hush.waitFor("the bar with the whole URL", s => s.devBar.shown && s.devBar.url === url && !s.page.loading);
  const bar = s.devBar.frame, card = s.sidebar.card, tab = s.tabs.general.active;
  expect(bar).toMatchObject({ x: card.x, y: s.toolbar.frame.y + s.toolbar.frame.h, w: card.w, h: 28 });
  expect(card.y).toBe(bar.y + bar.h + 6);
  expect(s.devTools.page).toEqual(card);
  expect(s.devBar.offTip).toBe("Turn Off Developer Mode for 127.0.0.1");
  for (const tip of [["Inspect Element", "Inspect Element ⌥⌘C"], ["Console", "Console ⌥⌘J"], ["Network", "Network"],
    ["Capture", "Capture ⇧⌘2"]]) expect(s.tips).toContainEqual(tip);
  await hush.capture("dev-bar");

  const press = async (name: string) => {
    const b = (await hush.state()).devBar.buttons[name];
    await hush.click(b.x + b.w / 2, b.y + b.h / 2);
  };
  await press("console");
  await hush.waitFor("DevTools open", s => s.devTools.open.length === 1);
  await shows("the console", "console");
  await press("network");
  await shows("the network panel", "network");
  await press("network");
  await hush.waitFor("DevTools closed by a second click", s => s.devTools.open.length === 0);
  await press("inspect");
  await hush.waitFor("DevTools open", s => s.devTools.open.length === 1);
  await shows("the elements panel", "inspect");
  await press("inspect");
  await hush.waitFor("DevTools closed again", s => s.devTools.open.length === 0);

  await press("off");
  const off = await hush.waitFor("the bar gone", s => !s.devBar.shown);
  expect(off.sidebar.card.y).toBe(bar.y);
  const devMode = () => JSON.parse(readFileSync(join(hush.dir, "devmode.json"), "utf8"));
  expect(devMode()).toEqual({ on: [], off: ["127.0.0.1"] });

  await hush.newTab(fixtures.url("/hello").replace("127.0.0.1", "localhost"));
  const other = await hush.waitFor("the bar on localhost", s => s.devBar.shown && s.devBar.url?.startsWith("http://localhost:"));
  expect(other.devBar.offTip).toBe("Turn Off Developer Mode for localhost");
  const row = other.sidebar.rows.find((r: any) => r.id === tab).frame;
  await hush.click(row.x + row.w / 2, row.y + row.h / 2);
  await hush.waitFor("no bar on 127.0.0.1", s => s.tabs.general.active === tab && !s.devBar.shown);

  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("developer mode");
  const wanted = (r: any) => r?.kind === "command" && r.title === "Turn On Developer Mode";
  let bar2 = await hush.waitFor("the Turn On row", s => s.commandBar.rows.some(wanted));
  for (let i = 0; i < 8 && !wanted(bar2.commandBar.rows[bar2.commandBar.selected]); i++) {
    await hush.key("down");
    bar2 = await hush.state();
  }
  await hush.key("return");
  const back = await hush.waitFor("the bar back", s => !s.commandBar.shown && s.devBar.shown && s.devBar.url === url);
  expect(back.sidebar.card).toEqual(card);
  expect(devMode()).toEqual({ on: [], off: [] });
});
