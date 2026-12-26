import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { serveFixtures } from "../lib/fixtures";
import { twoFrames } from "../lib/frames";
import type { Page } from "playwright-core";

// S26 the page's right-click menu: Hush drops the items it can't serve, and an item picked while the menu is open
// does its work. A test instance never shows the menu, it records it and makes the pick the test armed. View >
// Developer > View Source opens the same source tab as the menu's View Page Source.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  // The search items' tabs must never reach Google, so their hosts go to a local port where nothing listens.
  hush = await Hush.launch("pagemenu", { args: ["--hush-url", fixtures.url("/menu"), "--host-resolver-rules=MAP www.google.com 127.0.0.1,MAP lens.google.com 127.0.0.1"] });
  await hush.waitFor("the menu page", s => s.page?.url.endsWith("/menu") && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

test("a link's menu reads Chrome's words, reads Private Window for incognito, and New Tab opens in the background", async () => {
  const before = await hush.state();
  const card = before.sidebar.card;
  await hush.call("debug.pageMenu", { pick: "Open Link in New Tab" });
  await hush.click(card.x + card.w / 2, card.y + card.h / 4, "right");
  const after = await hush.waitFor("the link's tab", s => s.tabs.general.open.length === 2);
  expect(after.pageMenu).toEqual({
    items: ["Open Link in New Tab", "Open Link in Split View", "Open Link in Private Window", "", "Save Link As…", "Copy Link Address", "", "Inspect"],
    picked: "Open Link in New Tab",
  });
  expect(after.tabs.general.active).toBe(before.tabs.general.active);
  expect(after.page.url).toEndWith("/menu");
  expect(after.tabs.general.open.find((t: any) => t.id !== before.tabs.general.active).url).toEndWith("/second");
});

test("a misspelled word's menu keeps the suggestions and Add to Dictionary and leaves out Enhanced Spell Check", async () => {
  const card = (await hush.state()).sidebar.card;
  const fieldY = card.y + card.h * 0.75;
  await hush.click(card.x + card.w / 4, fieldY);
  await hush.key("a", "cmd");
  // Cmd+A goes to the page before Edit > Select All, so the selection can land after the next call.
  const menuPage = hush.pages().find(p => p.url().endsWith("/menu"))!;
  await menuPage.waitForFunction(() => {
    const field = document.querySelector("input")!;
    return field.selectionStart === 0 && field.selectionEnd === field.value.length;
  });
  await hush.type("wrod ");
  // Chromium marks a typed word when the page next goes idle, and nothing tells the page it did.
  await Bun.sleep(1500);
  await hush.click(card.x + 14, fieldY, "right");
  // WebKit's menu is AppKit's own, which calls the same item Learn Spelling.
  const learn = "Learn Spelling";
  const s = await hush.waitFor("the word's menu", s => s.pageMenu?.items.includes(learn));
  const items: string[] = s.pageMenu.items;
  expect(items).toContain("word");
  expect(items).not.toContain("Use Enhanced Spell Check");
  expect(items[items.indexOf(learn) + 1]).toBe("");
  expect(s.pageMenu.picked).toBeNull();
});

test("Opt+Cmd+U opens the page's source in a new tab of the Space that shows, with the page as its opener", async () => {
  const before = await hush.state();
  const page = new URL(before.page.url);
  const source = `view-source:${page.href}`, title = `view-source:${page.host}${page.pathname}`;
  const loads = fixtures.userAgents(page.pathname).length;
  await hush.key("u", "cmd", "opt");
  const active = (s: any) => s.tabs.general.open.find((t: any) => t.id === s.tabs.general.active);
  const after = await hush.waitFor("the source tab", s => s.page?.url === source && active(s)?.title === title && !s.page.loading);
  // WebKit's source is a second fetch of the page, so it sends the page's own agent and never CFNetwork's with the app's name.
  const agents = fixtures.userAgents(page.pathname);
  expect(agents.length).toBe(loads + 1);
  expect(new Set(agents)).toEqual(new Set([agents[0]]));
  expect(after.space).toBe(before.space);
  expect(after.tabs.general.open).toHaveLength(before.tabs.general.open.length + 1);
  expect(active(after)).toMatchObject({ url: source, opener: before.tabs.general.active });
  await hush.capture("source");
});

// Chromium's source page draws a Line wrap box, off by default, so a long line scrolls sideways until the box wraps it.
test("the source page's Line wrap box, off by default, wraps a 2,000 character line", async () => {
  await hush.newTab(fixtures.url("/longline"));
  await hush.waitFor("the long line page", s => s.page?.title === "Long" && !s.page.loading);
  const source = `view-source:${fixtures.url("/longline")}`;
  await hush.key("u", "cmd", "opt");
  const s = await hush.waitFor("the long line's source", s => s.page?.url === source && !s.page.loading);
  await hush.waitForPage("the source page", () => hush.pages().some(p => p.url() === source));
  const page = hush.pages().find(p => p.url() === source)!;
  const read = () => page.evaluate(() => {
    const box = document.querySelector<HTMLInputElement>("input[type=checkbox]")!, scroll = document.scrollingElement!;
    return { label: box.parentElement!.textContent, checked: box.checked, frame: box.getBoundingClientRect().toJSON(), wide: scroll.scrollWidth > scroll.clientWidth };
  });
  const off = await read();
  expect(off).toMatchObject({ label: "Line wrap", checked: false, wide: true });
  await hush.capture("source-unwrapped");
  const pane = s.panes[0].frame;
  await hush.click(pane.x + off.frame.x + off.frame.width / 2, pane.y + off.frame.y + off.frame.height / 2);
  let on = await read();
  for (let end = performance.now() + 5000; !on.checked && performance.now() < end; await Bun.sleep(100)) on = await read();
  expect(on).toMatchObject({ checked: true, wide: false });
  await hush.capture("source-wrapped");
});

// WebKit's own Search with Google hands the text to the Mac's Search With service, which opens Safari, so no test may pick it.
test("a selection's menu searches it with Google in a new tab of this Space, in Chrome's words, and shows no Share", async () => {
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Menu");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  s = await hush.waitFor("the menu tab shown", s => s.page?.url.endsWith("/menu") && s.panes.length === 1);
  const menuPage = hush.pages().find(p => p.url().endsWith("/menu"))!;
  const at = await menuPage.evaluate(() => {
    getSelection()!.removeAllRanges();
    return document.querySelector("p")!.getBoundingClientRect().toJSON();
  });
  const pane = s.panes[0].frame;
  // A right click on a word selects it, as on the Mac, and the menu searches the selection.
  const title = "Search Google for “words”";
  await hush.call("debug.pageMenu", { pick: title });
  await hush.click(pane.x + at.x + at.width * 0.8, pane.y + at.y + at.height / 2, "right");
  const search = "https://www.google.com/search?q=words";
  const after = await hush.waitFor("the search tab shown", s => s.tabs.general.open.find((t: any) => t.id === s.tabs.general.active)?.url === search);
  expect(after.pageMenu.picked).toBe(title);
  expect(after.pageMenu.items).toContain(title);
  expect(after.pageMenu.items).not.toContain("Search with Google");
  expect(after.pageMenu.items).not.toContain("Share…");
  expect(after.space).toBe(s.space);
  expect(after.tabs.general.open).toHaveLength(s.tabs.general.open.length + 1);
});

// Chromium cuts only the item's title, so a long selection's search carries all of it.
test("a 5,000 character selection's search carries the whole selection", async () => {
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Menu");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  s = await hush.waitFor("the menu tab shown", s => s.page?.url.endsWith("/menu") && s.panes.length === 1);
  const menuPage = hush.pages().find(p => p.url().endsWith("/menu"))!;
  const text = Array.from({ length: 500 }, (_, i) => `word${String(i).padStart(5, "0")}`).join(" ") + ".";
  const at = await menuPage.evaluate(text => {
    const p = document.querySelector("p")!;
    p.textContent = text;
    getSelection()!.selectAllChildren(p);
    return p.getBoundingClientRect().toJSON();
  }, text);
  expect([text.length, await menuPage.evaluate(() => getSelection()!.toString().length)]).toEqual([5000, 5000]);
  const pane = s.panes[0].frame;
  const point: [number, number] = [pane.x + at.x + 20, pane.y + at.y + 12];
  await hush.click(...point, "right");
  s = await hush.waitFor("the selection's menu", s => s.pageMenu?.items.some((t: string) => t.startsWith("Search Google for “word00000")));
  const title = s.pageMenu.items.find((t: string) => t.startsWith("Search Google for “word00000"));
  await hush.call("debug.pageMenu", { pick: title });
  const tabs = s.tabs.general.open.length;
  await hush.click(...point, "right");
  const after = await hush.waitFor("the search tab shown", s => s.tabs.general.open.length === tabs + 1 && s.tabs.general.open.find((t: any) => t.id === s.tabs.general.active)?.url?.startsWith("https://www.google.com/search?"));
  const url = new URL(after.tabs.general.open.find((t: any) => t.id === after.tabs.general.active).url);
  expect(after.pageMenu.picked).toBe(title);
  expect(url.searchParams.get("q")).toBe(text);
});

// WebKit's own menu over a page's bare part leaves out Save As, Print and View Page Source, so Hush adds them.
test("a page's bare part's menu offers Save As, Print and View Page Source, and View Page Source opens the source", async () => {
  // WebKit selects the word under a right click, so the click goes below a page whose only text is its heading.
  await hush.newTab(fixtures.url("/third?bare"));
  const s = await hush.waitFor("the bare page", s => s.page?.title === "Third" && !s.page.loading && s.panes.length === 1);
  const pane = s.panes[0].frame;
  const tabs = s.tabs.general.open.length;
  const point: [number, number] = [pane.x + pane.w * 0.75, pane.y + pane.h * 0.9];
  // A fresh page drops clicks until its first paint, so the pick is armed once a right click got the page's menu.
  for (let end = Date.now() + 5000; Date.now() < end && !(await hush.state()).pageMenu?.items.includes("View Page Source");) {
    await hush.click(...point, "right");
    await Bun.sleep(300);
  }
  await hush.call("debug.pageMenu", { pick: "View Page Source" });
  await hush.click(...point, "right");
  const source = `view-source:${s.page.url}`;
  const after = await hush.waitFor("the source tab", s => s.page?.url === source && s.tabs.general.open.length === tabs + 1);
  const tail = ["", "Save As…", "Print…", "", "View Page Source", "Inspect"];
  expect(after.pageMenu.items.slice(-tail.length)).toEqual(tail);
  expect(after.pageMenu.picked).toBe("View Page Source");
});

// WebKit's PDF view pops its own menu past the page's menu delegate, so Hush arms it as it pops.
test("a PDF's menu shows through Hush with Save As and Print, and Save As saves the PDF itself", async () => {
  await hush.newTab(fixtures.url("/doc.pdf"));
  let s = await hush.waitFor("the PDF", s => s.page?.url?.endsWith("/doc.pdf") && !s.page.loading);
  const pane = s.panes[0].frame;
  const path = join(hush.dir, "Menu saved.pdf");
  await hush.call("debug.savePanel", { path });
  // The PDF takes a moment to lay out its page under the click, so the menu can come from a later right click.
  const pdfMenu = (menu: any) => menu?.items.includes("Zoom In");
  for (let end = Date.now() + 5000; Date.now() < end && !pdfMenu((await hush.state()).pageMenu);) {
    await hush.click(pane.x + pane.w / 2, pane.y + pane.h / 2, "right");
    await Bun.sleep(300);
  }
  s = await hush.state();
  expect(s.pageMenu.items.slice(0, 2)).toEqual(["Save As…", "Print…"]);
  await hush.call("debug.pageMenu", { pick: "Save As…" });
  await hush.click(pane.x + pane.w / 2, pane.y + pane.h / 2, "right");
  s = await hush.waitFor("Save As picked", s => s.pageMenu?.picked === "Save As…" && pdfMenu(s.pageMenu));
  for (let end = Date.now() + 10000; Date.now() < end && !existsSync(path);) await Bun.sleep(100);
  expect(readFileSync(path, "latin1").slice(0, 5)).toBe("%PDF-");
  expect((await hush.state()).savePanels.at(-1)).toEqual({ kind: "save", name: "doc.pdf", path, types: ["com.adobe.pdf"] });
});

// Each test opens its own /menus, named by its query, and waits for the page's first paint, since a fresh page drops clicks before it.
async function openMenus(name: string) {
  const url = fixtures.url(`/menus?${name}`);
  await hush.newTab(url);
  await hush.waitFor("the menus page", s => s.page?.url === url && s.page.title === "Menus ready" && !s.page.loading && s.panes.length === 1);
  return { url, page: await hush.waitForPage("the menus page", p => p.url() === url) };
}

// Each part of /menus sits at a fixed place, so the point is the part's own text or box, with the selection set first.
async function menusPoint(page: Page, id: string, select = ""): Promise<[number, number]> {
  const s = await hush.state();
  const pane = s.panes[0].frame;
  const r = await page.evaluate(([id, select]) => {
    getSelection()!.removeAllRanges();
    if (select) getSelection()!.selectAllChildren(document.getElementById(select)!);
    const part = document.getElementById(id)!, text = document.createRange();
    text.selectNodeContents(part);
    return (part.firstChild ? text : part).getBoundingClientRect().toJSON();
  }, [id, select]);
  await twoFrames(page);
  return [pane.x + r.x + Math.min(30, r.width / 2), pane.y + r.y + r.height / 2];
}

// Every new menu drops the last pick, so a menu read waits for its own items and, when armed, its own pick.
// A menu without the armed item never takes the pick, so the read returns it and the items check names what's missing.
async function menuOf(point: [number, number], mine: (items: string[]) => boolean, pick?: string) {
  if (pick) await hush.call("debug.pageMenu", { pick });
  await hush.click(...point, "right");
  return hush.waitFor("the menu", s => s.pageMenu && mine(s.pageMenu.items) && (!pick || s.pageMenu.picked === pick || !s.pageMenu.items.includes(pick)));
}

const linkMenu = (items: string[]) => items.includes("Open Link in New Tab") && items.includes("Copy");
const selectionMenu = (items: string[]) => items[0] === "Look Up “plain words to select”";
const imageMenu = (items: string[]) => items.includes("Open Image in New Tab");

// Speech would talk out loud, so its pick never runs here.
test("a link's menu inside a selection adds Copy, Copy Link to Highlight, Print and Speech, and each pick acts", async () => {
  const { url, page } = await openMenus("link");
  const selected = "words before the inner link and words after";
  await hush.call("debug.clipboard", { text: "before" });
  let s = await menuOf(await menusPoint(page, "inlink", "inpara"), linkMenu, "Copy");
  expect(s.pageMenu.items).toEqual(["Open Link in New Tab", "Open Link in Split View", "Open Link in Private Window", "", "Save Link As…", "Copy Link Address", "",
    "Copy", "Copy Link to Highlight", "Print…", "", "Inspect", "", "Speech"]);
  await hush.waitFor("the selection copied", s => s.clipboard === selected);
  await menuOf(await menusPoint(page, "inlink", "inpara"), linkMenu, "Copy Link to Highlight");
  const highlight = `${url}#:~:text=words%20before%20the%20inner%20link%20and%20words%20after`;
  s = await hush.waitFor("the highlight's link copied", s => s.clipboard === highlight);
  // Chromium prints a selection picked from its menu alone.
  await menuOf(await menusPoint(page, "inlink", "inpara"), linkMenu, "Print…");
  s = await hush.waitFor("the selection's preview", s => s.webDialog.shown?.preview?.pages > 0);
  expect(s.webDialog.shown.preview.text.trim()).toBe(selected);
  await hush.key("escape");
  await hush.waitFor("the preview gone", s => s.webDialog.shown === null);
});

test("a selection's menu prints the selection alone after Copy Link to Highlight", async () => {
  const { page } = await openMenus("selection");
  let s = await menuOf(await menusPoint(page, "plain", "plain"), selectionMenu, "Print…");
  const items: string[] = s.pageMenu.items;
  expect(items.slice(items.indexOf("Copy"), items.indexOf("Copy") + 3)).toEqual(["Copy", "Copy Link to Highlight", "Print…"]);
  s = await hush.waitFor("the selection's preview", s => s.webDialog.shown?.preview?.pages > 0);
  expect(s.webDialog.shown.preview.text.trim()).toBe("plain words to select");
  await hush.key("escape");
  await hush.waitFor("the preview gone", s => s.webDialog.shown === null);
});

// WebKit's search hands Google Lens the image's address rather than uploading the image.
test("an image's menu copies the image's address and searches Google for the image in a new tab", async () => {
  const { page } = await openMenus("image");
  const image = fixtures.url("/dot.png");
  await hush.call("debug.clipboard", { text: "before" });
  let s = await menuOf(await menusPoint(page, "img"), imageMenu, "Copy Image Address");
  const items: string[] = s.pageMenu.items;
  expect(items.slice(items.indexOf("Copy Image"), items.indexOf("Copy Image") + 3)).toEqual(["Copy Image", "Copy Image Address", "Search Google for Image"]);
  s = await hush.waitFor("the image's address copied", s => s.clipboard === image);
  const tabs = s.tabs.general.open.length;
  await menuOf(await menusPoint(page, "img"), imageMenu, "Search Google for Image");
  const search = `https://lens.google.com/uploadbyurl?url=${encodeURIComponent(image)}`;
  s = await hush.waitFor("the search tab shown", s => s.tabs.general.open.length === tabs + 1);
  expect(s.tabs.general.open.find((t: any) => t.id === s.tabs.general.active)?.url).toBe(search);
  await hush.key("w", "cmd");
  await hush.waitFor("the menus page shown", s => s.page?.title === "Menus ready");
});

// A field's menu holds the Edit menu's Undo, Redo, Paste and Match Style and Select All around Cut, Copy and Paste, as Chrome's does.
test("a field's menu has Undo, Redo, Paste and Match Style and Select All in Chrome's order, and Undo and Select All act", async () => {
  const { page } = await openMenus("field");
  const field = () => page.evaluate(() => {
    const field = document.querySelector("input")!;
    return { value: field.value, start: field.selectionStart, end: field.selectionEnd };
  });
  const [x, y] = await menusPoint(page, "field");
  await hush.click(x, y);
  await page.waitForFunction(() => document.activeElement === document.querySelector("input"));
  await hush.type("abc def");
  await page.waitForFunction(() => document.querySelector("input")!.value === "abc def");
  // A right click past the text's end selects the last word on WebKit, so two words tell Select All from that.
  const end: [number, number] = [x + 400, y];
  let s = await menuOf(end, items => items.includes("Paste"), "Select All");
  const items: string[] = s.pageMenu.items;
  const undo = items.indexOf("Undo");
  expect(items.slice(undo, undo + 8)).toEqual(["Undo", "Redo", "", "Cut", "Copy", "Paste", "Paste and Match Style", "Select All"]);
  // Hush has no password import, so its menu leaves out Chrome's Import Passwords and keeps WebKit's own text items.
  expect(items).not.toContain("Import Passwords");
  expect(items.slice(undo + 8)).toEqual(expect.arrayContaining(["Spelling and Grammar", "Substitutions", "Transformations", "Speech"]));
  await page.waitForFunction(() => { const f = document.querySelector("input")!; return f.selectionStart === 0 && f.selectionEnd === 7; });
  s = await menuOf(end, items => items.includes("Paste"), "Undo");
  await page.waitForFunction(() => document.querySelector("input")!.value === "");
  expect(await field()).toEqual({ value: "", start: 0, end: 0 });
  await menuOf(end, items => items.includes("Paste"), "Redo");
  await page.waitForFunction(() => document.querySelector("input")!.value === "abc def");

  // The address field sits in the same window as the page, and its Cmd+Z stays its own.
  await hush.key("l", "cmd");
  await hush.waitFor("the address field", s => s.responder.inAddress);
  for (const shift of [[], ["shift"]] as "shift"[][]) {
    await hush.key("z", "cmd", ...shift);
    await Bun.sleep(300);
    expect((await field()).value).toBe("abc def");
  }
  await hush.click(x, y);
  await hush.waitFor("the keyboard back in the page", s => s.responder.inPage);
  await twoFrames(page);
  const undone = async () => {
    await hush.key("z", "cmd");
    await page.waitForFunction(() => document.querySelector("input")!.value === "", undefined, { timeout: 5000 });
    await hush.key("z", "cmd", "shift");
    await page.waitForFunction(() => document.querySelector("input")!.value === "abc def", undefined, { timeout: 5000 });
  };
  await undone();

  // The page's edits outlast a look at another tab.
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("another tab", s => s.page?.title === "Hello" && !s.page.loading);
  await hush.key("w", "cmd");
  await hush.waitFor("the field's tab again", s => s.page?.url?.includes("/menus"));
  await hush.click(x, y);
  await hush.waitFor("the keyboard in the page once more", s => s.responder.inPage);
  await twoFrames(page);
  await undone();
});
