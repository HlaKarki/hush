import { afterAll, beforeAll, expect, test } from "bun:test";
import { copyFileSync, cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S33's ways in: the Extensions menu lists each extension of the Space with commands the command bar finds, and the puzzle
// button, which stays with no extension, opens a Hush list whose rows run an extension and whose switches pin it. The
// fixtures are made here from the S33 extension, and a stand-in store serves the store's home, since a test never reaches the network.
const fixtures = serveFixtures();
const folder = join(import.meta.dir, "../lib/extension");
const home = Bun.serve({
  hostname: "127.0.0.1",
  port: 0,
  fetch: request => new URL(request.url).pathname === "/store/category/extensions"
    ? new Response("<!doctype html><title>A stand-in store home</title><h1>Extensions</h1>", { headers: { "content-type": "text/html" } })
    : new Response("no such page", { status: 500 }),
});
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("extensionmenu", { args: ["--hush-url", fixtures.url("/hello"), "--hush-store", `http://127.0.0.1:${home.port}/store/`] });
  await hush.waitFor("the start page", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  void home.stop(true);
  expectQuit(await hush.quit());
  hush.dropProfile();
});

// HUSH_EXT_SHOTS names a folder that gets a copy of each capture a scenario keeps, since the run folder is deleted.
const keep = async (label: string, name: string) => {
  const path = await hush.capture(label);
  const shots = process.env.HUSH_EXT_SHOTS;
  if (shots) {
    mkdirSync(shots, { recursive: true });
    copyFileSync(path, join(shots, `${name}.png`));
  }
};

const made = async (name: string, options: boolean) => {
  const dir = join(runDir, `menu-${name.replace(/\W/g, "-")}`);
  rmSync(dir, { recursive: true, force: true });
  cpSync(folder, dir, { recursive: true });
  const manifest = JSON.parse(readFileSync(join(dir, "manifest.json"), "utf8"));
  manifest.name = name;
  manifest.action.default_title = name;
  if (options) {
    manifest.options_page = "options.html";
    writeFileSync(join(dir, "options.html"), "<!doctype html><title>Options</title><p>options</p>");
  }
  writeFileSync(join(dir, "manifest.json"), JSON.stringify(manifest));
  const installed = await hush.call("debug.extension", { path: dir });
  expect(installed.ok).toBe(true);
  return installed.id as string;
};

const action = (s: any, id: string) => s.extensions.actions.find((a: any) => a.id === id);
const listRow = (s: any, id: string) => s.extensions.list?.rows.find((r: any) => r.id === id);
const openList = async () => {
  await hush.click(...center((await hush.state()).extensions.more));
  return hush.waitFor("the puzzle list", s => s.extensions.list);
};
const command = async (title: string) => {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type(title);
  const bar = await hush.waitFor(`the ${title} command`, s => s.commandBar.rows.some((r: any) => r.kind === "command" && r.title === title));
  const at = bar.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === title);
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
};
const popupFor = (id: string) => hush.waitFor("the popup", s => s.extensions.popup?.id === id && s.extensions.popup.size.w === 220 && s.extensions.popup.focused && s.extensions.popup.title === "Ready");
const alpha = "Menu Alpha", beta = "Menu Beta";
let a = "", b = "";

test("with no extension the Extensions menu holds three items, the puzzle button is there, and its list holds Manage Extensions and Find Extensions", async () => {
  const menu = await hush.mainMenu("Extensions");
  expect(menu.items).toEqual(["Manage Extensions", "Find Extensions", "Add Extension to Hush"]);
  const window = (await hush.mainMenu("Window")).items;
  expect(window.slice(0, 4)).toEqual(["Minimize", "Zoom", "", "Main Window"]);
  expect(window).not.toContain("Extensions");
  expect(window).not.toContain("Add Extension to Hush");
  const bare = await hush.state();
  expect(bare.extensions.actions).toEqual([]);
  expect(bare.extensions.bar).toMatchObject({ w: 28, h: 32 });
  expect(bare.extensions.more).toMatchObject({ w: 28, h: 28 });
  expect(bare.extensions.list).toBeNull();

  const shown = (await openList()).extensions.list;
  expect(shown.rows).toEqual([]);
  expect(shown.manage.h).toBe(32);
  expect(shown.store.y).toBe(shown.manage.y + 32);
  expect(shown.frame).toMatchObject({ w: 300, h: 6 + 64 + 6 });
  const more = bare.extensions.more;
  expect(shown.frame.x + shown.frame.w).toBe(more.x + more.w);
  expect(shown.frame.y).toBeGreaterThan(more.y + more.h);
  await keep("puzzle-list-empty", "puzzle-list-empty");

  await hush.click(...center(shown.manage));
  const managed = await hush.waitFor("the Extensions page", s => s.page?.url === "hush://extensions" && s.extensions.list === null);
  expect(managed.page.url).toBe("hush://extensions");
  await hush.key("w", "cmd");
  await hush.waitFor("the start page back", s => s.page?.title === "Hello");

  await hush.click(...center((await openList()).extensions.list.store));
  const found = await hush.waitFor("the store's home", s => s.page?.url?.startsWith(`http://127.0.0.1:${home.port}/store/category/extensions`) && s.extensions.list === null);
  expect(found.page.url).toBe(`http://127.0.0.1:${home.port}/store/category/extensions`);
  await hush.key("w", "cmd");
  await hush.waitFor("the start page back", s => s.page?.title === "Hello");
});

test("an extension's submenu names it in every command, marks Show in Toolbar while pinned, and an off extension offers only Turn On", async () => {
  a = await made(alpha, true);
  await hush.waitFor("the button", s => action(s, a)?.shown);
  const top = await hush.mainMenu("Extensions");
  expect(top.items).toEqual(["Manage Extensions", "Find Extensions", "Add Extension to Hush", "", alpha]);
  const sub = await hush.mainMenu(`Extensions > ${alpha}`);
  expect(sub.items).toEqual([`Open ${alpha}`, `${alpha} Options`, `Show ${alpha} in Toolbar`, "", `Turn Off ${alpha}`]);
  expect(sub.checked).toEqual([`Show ${alpha} in Toolbar`]);
});

test("the command bar finds Turn Off and Turn On, and each runs from the menu item it lists", async () => {
  await command(`Turn Off ${alpha}`);
  await hush.waitFor("the button gone", s => !action(s, a));
  expect((await hush.mainMenu(`Extensions > ${alpha}`)).items).toEqual([`Turn On ${alpha}`]);
  await command(`Turn On ${alpha}`);
  await hush.waitFor("the button back", s => action(s, a)?.shown);
  expect((await hush.mainMenu(`Extensions > ${alpha}`)).items).toContain(`Turn Off ${alpha}`);

  await command(`Show ${alpha} in Toolbar`);
  await hush.waitFor("the button off the toolbar", s => action(s, a)?.pinned === null && !action(s, a).shown);
  expect((await hush.mainMenu(`Extensions > ${alpha}`)).checked).toEqual([]);
  await command(`Show ${alpha} in Toolbar`);
  await hush.waitFor("the button back on the toolbar", s => action(s, a)?.shown);

  await command(`${alpha} Options`);
  const options = await hush.waitFor("the options page", s => s.page?.url === `chrome-extension://${a}/options.html`);
  expect(options.page.url).toBe(`chrome-extension://${a}/options.html`);
  await hush.key("w", "cmd");
  await hush.waitFor("the start page back", s => s.page?.title === "Hello");

  await command(`Open ${alpha}`);
  await popupFor(a);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);
});

test("a row's switch pins and unpins its button while the list stays open, and the row's note follows", async () => {
  b = await made(beta, false);
  await hush.waitFor("both buttons", s => action(s, a)?.shown && action(s, b)?.shown);
  const state = await hush.state();
  await hush.menu(...center(action(state, b).frame), "Unpin");
  await hush.waitFor("Beta off the toolbar", s => action(s, b)?.pinned === null && !action(s, b).shown);

  const opened = (await openList()).extensions.list;
  expect(opened.rows.map((r: any) => [r.name, r.note, r.pinned, r.enabled])).toEqual([[alpha, "In toolbar", true, true], [beta, "", false, true]]);
  expect(opened.rows.every((r: any) => r.frame.h === 38 && r.frame.w === 288)).toBe(true);
  expect(opened.manage.h).toBe(32);
  await keep("puzzle-list", "puzzle-list");

  await hush.click(...center(listRow(await hush.state(), b).switch));
  const pinned = await hush.waitFor("Beta's button and note", s => action(s, b)?.shown && listRow(s, b)?.note === "In toolbar" && listRow(s, b).pinned);
  expect(pinned.extensions.list).not.toBeNull();
  await hush.click(...center(listRow(pinned, b).switch));
  const gone = await hush.waitFor("Beta's button gone", s => !action(s, b)?.shown && listRow(s, b)?.note === "" && !listRow(s, b).pinned);
  expect(gone.extensions.list).not.toBeNull();
});

test("rows keep the order the list opened with while a switch flips, and reopening sorts again", async () => {
  await hush.key("escape");
  await hush.waitFor("the list closed", s => s.extensions.list === null);
  let s = await openList();
  await hush.click(...center(listRow(s, a).switch));
  await hush.waitFor("Alpha off the toolbar", s => !action(s, a)?.shown && listRow(s, a)?.pinned === false);
  await hush.click(...center(listRow(await hush.state(), b).switch));
  await hush.waitFor("Beta on the toolbar", s => action(s, b)?.shown);
  await hush.key("escape");
  await hush.waitFor("the list closed", s => s.extensions.list === null);

  s = await openList();
  const names = (state: any) => state.extensions.list.rows.map((r: any) => r.name);
  expect(names(s)).toEqual([beta, alpha]);
  expect(s.extensions.list).toMatchObject({ off: [], header: null });
  expect(s.extensions.list.store).not.toBeNull();
  const before = s.extensions.list.rows.map((r: any) => r.frame);
  await hush.click(...center(listRow(s, b).switch));
  s = await hush.waitFor("Beta off the toolbar", s => !action(s, b)?.shown && listRow(s, b)?.pinned === false);
  expect(names(s)).toEqual([beta, alpha]);
  expect(s.extensions.list.rows.map((r: any) => r.frame)).toEqual(before);

  await hush.key("escape");
  await hush.waitFor("the list closed", s => s.extensions.list === null);
  expect(names(await openList())).toEqual([alpha, beta]);
  await hush.click(...center(listRow(await hush.state(), a).switch));
  await hush.waitFor("Alpha back on the toolbar", s => action(s, a)?.shown);
});

test("a click on a row opens that extension's popup at its button, or at the puzzle button, and closes the list", async () => {
  await hush.key("escape");
  await hush.waitFor("the list closed", s => s.extensions.list === null);
  const listed = await openList();
  await hush.click(...center(listRow(listed, a).frame));
  const first = await popupFor(a);
  expect(first.extensions.list).toBeNull();
  expect(first.extensions.popup.frame.x).toBe(action(first, a).frame.x + action(first, a).frame.w - 220);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);

  const again = await openList();
  await hush.click(...center(listRow(again, b).frame));
  const second = await popupFor(b);
  expect(second.extensions.list).toBeNull();
  expect(second.extensions.popup.frame.x).toBe(second.extensions.more.x + second.extensions.more.w - 220);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);
});

test("Escape, a click on the page and a second click on the puzzle button each close the list", async () => {
  await openList();
  await hush.key("escape");
  await hush.waitFor("the list closed by Escape", s => s.extensions.list === null);

  await openList();
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
  await hush.waitFor("the list closed by a click on the page", s => s.extensions.list === null);

  await openList();
  await hush.click(...center((await hush.state()).extensions.more));
  await hush.waitFor("the list closed by the button", s => s.extensions.list === null);
});

test("the puzzle button's tooltip is in the tips", async () => {
  const s = await hush.state();
  expect(s.tips).toContainEqual(["Extensions", "Extensions"]);
  await openList();
  expect((await hush.state()).tips).toContainEqual(["Find Extensions", "Find Extensions"]);
  await hush.key("escape");
  await hush.waitFor("the list closed", s => s.extensions.list === null);
});
