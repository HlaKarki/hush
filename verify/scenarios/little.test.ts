import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S40 Little window: Cmd+Opt+N opens a small window on the Space's profile for a quick lookup. Its field loads an
// address, the page menu keys act on its page, its alerts show in Hush's dialog over its own page and its new tabs go to the Space.
// Cmd+O or a click on Open moves the page with its history into the Space as a new open tab after the others, and Cmd+W drops it. The chevron opens the
// page fresh in another Space, and Always Open gives the page's site to one Space and opens it there. Copy URL shows
// its toast in the Little window, as does Cmd+Q's ask for a second press, and Cmd+P shows the print preview over the Little page. A main window closed while a
// Little window stays up comes back on a Dock click or Cmd+N. A quit keeps every Little window and never a private window, and the next launch brings each back
// on its Space at its size with its page's history, scroll and typed text, or at its address after a kill.
const fixtures = serveFixtures();
const host = `127.0.0.1:${new URL(fixtures.url("/")).port}`;
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("little", { args: ["--hush-url", fixtures.url("/hello"), "--host-resolver-rules=MAP staging.test 127.0.0.1"] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const little = (s: any) => s.little.at(-1);

async function newLittle(url: string, title: string) {
  await hush.key("n", "cmd", "opt");
  const s = await hush.waitFor("a Little window with its field focused", s => s.little.length === 1 && little(s).fieldFocused);
  expect(little(s)).toMatchObject({ space: "general", address: "", open: { title: "Open in General", tip: "Open in General ⌘O" } });
  await hush.little().type(url);
  await hush.little().key("return");
  return hush.waitFor(`${title} in the Little window`, s =>
    little(s)?.title === title && little(s).address === host && !little(s).fieldFocused && little(s).pageFocused);
}

test("Cmd+Opt+N opens a Little window whose field loads an address, and its pill marks a site that isn't secure", async () => {
  const before = await hush.state();
  let s = await newLittle(fixtures.url("/second"), "Second");
  expect(little(s).url).toBe(fixtures.url("/second"));
  expect(s.window.key).toBe(false);

  await hush.little().key("l", "cmd");
  s = await hush.waitFor("the whole URL in the field", s => little(s).fieldFocused && little(s).address === fixtures.url("/second"));
  await hush.little().key("a", "cmd");
  await hush.little().type(fixtures.url("/little"));
  await hush.little().key("return");
  s = await hush.waitFor("Little in the Little window", s => little(s).title === "Little" && little(s).address === host);
  expect(little(s).insecure.shown).toBe(false);

  // A named host over plain http isn't secure, so the Little pill marks it and the address stops short of the marker.
  const staging = `staging.test:${new URL(fixtures.url("/")).port}`;
  const load = async (url: string) => {
    await hush.little().key("l", "cmd");
    await hush.waitFor("the Little field focused", s => little(s).fieldFocused);
    await hush.little().key("a", "cmd");
    await hush.little().type(url);
    await hush.little().key("return");
  };
  await load(`http://${staging}/hello`);
  s = await hush.waitFor("the Not Secure marker in the Little window", s =>
    little(s).title === "Hello" && little(s).address === staging && little(s).insecure.shown);
  expect(little(s).field.x + little(s).field.w).toBeLessThanOrEqual(little(s).insecure.frame.x);
  await hush.little().capture("little-not-secure");
  await load(fixtures.url("/little"));
  s = await hush.waitFor("a local Little page with no marker", s =>
    little(s).title === "Little" && little(s).address === host && !little(s).insecure.shown);
  expect(open(s).length).toBe(open(before).length);
  expect(s.page.url).toBe(fixtures.url("/hello"));
  await hush.little().capture("little-window");

});

test("an alert and a prompt show in the Little window's own dialog, and a new tab link opens in the Space", async () => {
  const littlePage = await hush.waitForPage("the Little page", p => p.url() === fixtures.url("/little"));
  littlePage.on("dialog", () => {});
  let s = await hush.state();
  const page = little(s).page;
  await hush.little().click(page.x + page.w / 2, page.y + (page.h * 3) / 4);
  s = await hush.waitFor("the alert in the Little window", s => little(s).sheet?.message === "little alert");
  expect(little(s).nativeSheet).toBe(false);
  expect(little(s).sheet).toMatchObject({ kind: "alert", buttons: ["OK"], keys: ["↩"] });
  expect(s.sheet).toBe(null);
  // A system sheet can slide this window onto a real screen, so watch that no test window shows there.
  const onScreen = new Set<string>();
  for (const end = performance.now() + 1000; performance.now() < end; await Bun.sleep(50)) {
    for (const w of macprobe("windows", String(hush.pid))) if (w.onscreen && w.w > 2 && w.x > -10000) onScreen.add(`${w.w}x${w.h} at ${w.x},${w.y}`);
  }
  expect([...onScreen]).toEqual([]);
  // A display change moves every window on no screen onto one, so the test windows have to stay put through it.
  const changed = await hush.call("debug.displayChanged");
  expect(changed.windows.length).toBeGreaterThanOrEqual(2);
  for (const w of changed.windows) expect([w.title, w.frame.x]).toEqual([w.title, -20000]);
  await hush.little().capture("little-alert");
  await hush.little().key("escape");
  await hush.waitFor("the alert closed and the page focused", s => little(s).sheet === null && little(s).pageFocused);

  await littlePage.evaluate(() => { setTimeout(() => { (window as any).answer = prompt("little name?", "x"); }, 0); });
  s = await hush.waitFor("the prompt in the Little window", s => little(s).sheet?.kind === "prompt");
  expect(little(s).sheet).toMatchObject({ message: "little name?", text: "x", typing: 0, buttons: ["OK", "Cancel"], keys: ["↩", "esc"] });
  await hush.little().type("sam");
  await hush.little().capture("little-prompt");
  await hush.little().key("return");
  await hush.waitFor("the prompt closed and the page focused", s => little(s).sheet === null && little(s).pageFocused);
  expect(await littlePage.evaluate(() => (window as any).answer)).toBe("sam");

  const before = open(s).length;
  await hush.little().click(page.x + page.w / 2, page.y + page.h / 4);
  s = await hush.waitFor("Third as a tab in the Space", s => open(s).length === before + 1 && open(s).some(t => t.title === "Third"));
  expect(little(s).url).toBe(fixtures.url("/little"));
});

test("Cmd+R reloads the Little page and leaves the main tab alone", async () => {
  const loads = (path: string) => fixtures.cacheControl(path).length;
  const [little0, hello0] = [loads("/little"), loads("/hello")];
  await hush.little().key("r", "cmd");
  for (const end = performance.now() + 10000; loads("/little") === little0; await Bun.sleep(50)) {
    if (performance.now() > end) throw new Error("Cmd+R didn't reload the Little page");
  }
  await hush.waitFor("the reloaded Little page", s => !s.little[0].loading && s.little[0].title === "Little");
  expect(loads("/hello")).toBe(hello0);
});

test("Cmd+O moves the Little page with its history into the Space after its open tabs, and a click on Open moves another", async () => {
  const before = await hush.state();
  await hush.little().key("o", "cmd");
  const s = await hush.waitFor("the Little page shown as a tab", s =>
    s.little.length === 0 && s.page?.url === fixtures.url("/little") && open(s).length === open(before).length + 1);
  expect(open(s).at(-1)).toMatchObject({ title: "Little", id: s.tabs.general.active });
  expect(s.page.canGoBack).toBe(true);
  expect(s.counts.pages).toBe(before.counts.pages);
  expect(s.window.key).toBe(true);

  const second = await newLittle(fixtures.url("/second"), "Second");
  await hush.little().click(...center(little(second).open.frame));
  const moved = await hush.waitFor("the second Little page shown as a tab by the button", s =>
    s.little.length === 0 && s.page?.url === fixtures.url("/second") && open(s).length === open(before).length + 2);
  expect(open(moved).at(-1)).toMatchObject({ title: "Second", id: moved.tabs.general.active });
  expect(open(moved).at(-2).title).toBe("Little");
  await hush.key("w", "cmd");
  await hush.waitFor("the second tab closed", s => open(s).length === open(before).length + 1);
});

test("Cmd+W closes a Little window and its page, and the Space's tabs stay", async () => {
  const before = await hush.state();
  let s = await newLittle(fixtures.url("/second"), "Second");
  expect(s.counts.pages).toBe(before.counts.pages + 1);
  await hush.little().key("w", "cmd");
  s = await hush.waitFor("the Little window and its browser closed", s =>
    s.little.length === 0 && s.counts.pages === before.counts.pages && s.counts.browsers === before.counts.browsers);
  expect(open(s).length).toBe(open(before).length);
  expect(s.window.key).toBe(true);
});

test("the chevron opens the page in another Space, and Always Open gives the page's site to one Space", async () => {
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
  const sitesOf = (id: string) => saved().find((s: any) => s.id === id).sites;
  let s = await newLittle(fixtures.url("/second"), "Second");
  const before = saved().map((s: any) => s.sites);
  await hush.little().menu(...center(little(s).chevron), "Open in Campus");
  s = await hush.waitFor("Second as a Campus tab", s => s.little.length === 0 && s.space === "campus" && s.page?.url === fixtures.url("/second"));
  expect(s.tabs.campus.open.at(-1)).toMatchObject({ url: fixtures.url("/second"), id: s.tabs.campus.active });
  expect(s.tabs.campus.open.length).toBeGreaterThan(1);
  expect(saved().map((s: any) => s.sites)).toEqual(before);

  await hush.key("n", "cmd", "opt");
  await hush.waitFor("a Little window on Campus", s => s.little.length === 1 && little(s).space === "campus" && little(s).fieldFocused);
  await hush.little().type(fixtures.url("/little"));
  await hush.little().key("return");
  s = await hush.waitFor("Little in the Little window", s => little(s)?.title === "Little" && !little(s).fieldFocused);
  await hush.little().menu(...center(little(s).chevron), "Always Open 127.0.0.1 In > General");
  s = await hush.waitFor("Little as a General tab", s =>
    s.little.length === 0 && s.space === "general" && s.page?.url === fixtures.url("/little"));
  expect(s.toast).toMatchObject({ shown: true, text: "Links to 127.0.0.1 open in General" });
  expect(sitesOf("general")).toEqual(["127.0.0.1"]);
  for (const space of saved().filter((s: any) => s.id !== "general")) expect(space.sites).not.toContain("127.0.0.1");

  // A blank page has no site to give, so its menu has only the other Spaces.
  await hush.key("n", "cmd", "opt");
  s = await hush.waitFor("a blank Little window", s => s.little.length === 1 && little(s).fieldFocused);
  await expect(hush.little().menu(...center(little(s).chevron), "Always Open 127.0.0.1 In")).rejects.toMatchObject({
    code: "no_item", message: expect.stringContaining("Open in Campus"),
  });
  await hush.little().key("w", "cmd");
  await hush.waitFor("the blank Little window gone", s => s.little.length === 0);
});

test("Copy URL shows its toast in the Little window, and Cmd+P shows the print preview over the Little page", async () => {
  const before = await hush.state();
  const url = fixtures.url("/second?printed");
  let s = await newLittle(url, "Second");
  await hush.little().key("c", "cmd", "shift");
  s = await hush.waitFor("the URL copied with the Little window's toast", s => s.clipboard === url && little(s).toast.shown);
  expect(little(s).toast.text).toBe("Copied URL");
  expect(little(s).toast.icon).toBe("doc.on.doc");
  expect(little(s).toast.frame.y).toBe(little(s).page.y + 12);
  await hush.little().key("q", "cmd");
  s = await hush.waitFor("the quit ask in the Little window", s => little(s).toast.text === "Press ⌘Q again to quit");
  expect(hush.alive()).toBe(true);
  expect(s.toast?.text).not.toBe("Copied URL");

  await hush.little().key("p", "cmd");
  // The preview is Hush's own, which says once its PDF is laid out.
  s = await hush.waitFor("the preview over the Little page", s =>
    little(s).webDialog?.title === "Print" && little(s).webDialog.focused && little(s).webDialog.preview?.pages > 0);
  const inside = (inner: any, outer: any) =>
    inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.w <= outer.x + outer.w && inner.y + inner.h <= outer.y + outer.h;
  expect(inside(little(s).webDialog.frame, little(s).page)).toBe(true);
  expect(little(s).open.enabled).toBe(false);
  expect(little(s).chevronEnabled).toBe(false);
  expect(s.webDialog.shown).toBeNull();
  expect(little(s).webDialog.preview.text).toContain("second page");
  await hush.little().capture("little-print");

  await hush.little().key("escape");
  s = await hush.waitFor("Escape closed the preview", s => little(s).webDialog === null && little(s).pageFocused);
  expect(little(s).open.enabled).toBe(true);
  expect(little(s).chevronEnabled).toBe(true);

  // A page that prints by itself leaves the address the user is typing.
  const page = await hush.waitForPage("the Little page", p => p.url() === url);
  await hush.little().key("l", "cmd");
  await hush.waitFor("the Little field", s => little(s).fieldFocused);
  await hush.little().type("half");
  await page.evaluate(() => { setTimeout(() => print(), 50); });
  s = await hush.waitFor("the page's own print", s => little(s).webDialog?.preview?.pages > 0);
  expect([little(s).address, little(s).fieldFocused]).toEqual(["half", true]);
  await hush.little().click(...center(little(s).webDialog.preview.buttons.find((b: any) => b.title === "Cancel").frame));
  s = await hush.waitFor("the page's own print gone", s => little(s).webDialog === null);
  expect([little(s).address, little(s).fieldFocused]).toEqual(["half", true]);

  await hush.little().key("p", "cmd");
  await hush.waitFor("the preview again", s => little(s).webDialog?.title === "Print" && little(s).webDialog.focused);
  await hush.little().key("w", "cmd");
  s = await hush.waitFor("the Little window and its page gone", s => s.little.length === 0 && s.counts.pages === before.counts.pages);
});

test("a main window closed while a Little window stays up comes back on a Dock click and on Cmd+N", async () => {
  const before = await hush.state();
  await newLittle(fixtures.url("/second"), "Second");
  await hush.key("w", "cmd", "shift");
  let s = await hush.waitFor("the main window closed", s => !s.window.visible);
  expect(s.little.length).toBe(1);

  // The Little window counts as a visible window, so AppKit's own reopen would leave the main window closed.
  expect(await hush.call("debug.reopen")).toEqual({ handled: true });
  s = await hush.waitFor("the Dock click brought the main window back", s => s.window.visible && s.window.key);
  expect(s.page.url).toBe(before.page.url);
  expect(s.tabs.general).toEqual(before.tabs.general);
  expect(s.little.length).toBe(1);
  expect(await hush.call("debug.reopen")).toEqual({ handled: false });

  await hush.key("w", "cmd", "shift");
  await hush.waitFor("the main window closed again", s => !s.window.visible);
  await hush.little().key("n", "cmd");
  s = await hush.waitFor("Cmd+N brought the main window back", s => s.window.visible && s.window.key);
  expect(s.page.url).toBe(before.page.url);
  await hush.little().key("w", "cmd");
  await hush.waitFor("the Little window gone", s => s.little.length === 0);
});

test("a quit keeps each Little window and no private window, and the next launch brings each back with its page's history, scroll and typed text", async () => {
  let quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
  // An installed Hush takes about 50 ms to close a browser at a quit, so the quit here waits 0.3 s before each close.
  const args = ["--hush-url", fixtures.url("/hello"), "--hush-close-gap", "0.3"];
  hush = await Hush.launch("littles", { args });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
  const tabsFile = () => JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8"));
  const go = async (url: string, title: string) => {
    await hush.little().key("l", "cmd");
    await hush.waitFor("the Little field focused", s => little(s).fieldFocused);
    await hush.little().key("a", "cmd");
    await hush.little().type(url);
    await hush.little().key("return");
    return hush.waitFor(`${title} in the Little window`, s => little(s).title?.startsWith(title) && !little(s).loading);
  };

  await newLittle(fixtures.url("/second"), "Second");
  await go(fixtures.url("/keep-a"), "a y0 t h2 c0");
  const page = await hush.waitForPage("keep-a", p => p.url().endsWith("/keep-a"));
  await page.fill("#box", "lit");
  await page.evaluate(() => scrollTo(0, 700));
  await hush.waitFor("the text and scroll", s => little(s).title.startsWith("a y700 tlit h2"));
  // The renderer tells the browser its scroll and form state about a second after a change.
  await Bun.sleep(1500);

  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus" && s.page?.title === "Hello");
  await hush.key("n", "cmd", "opt");
  await hush.waitFor("a Little window on Campus", s => s.little.length === 2 && little(s).space === "campus" && little(s).fieldFocused);
  await hush.little().type(fixtures.url("/second"));
  await hush.little().key("return");
  await hush.waitFor("Second on Campus", s => little(s).title === "Second" && !little(s).loading);
  await go(fixtures.url("/third"), "Third");
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  // A window whose address only downloads a file never shows a page, so the quit leaves it out.
  await hush.key("n", "cmd", "opt");
  await hush.waitFor("a third Little window", s => s.little.length === 3 && little(s).fieldFocused);
  await hush.little().type(fixtures.url("/report.txt"));
  await hush.little().key("return");
  await hush.waitFor("the download done", s => s.downloads.rows.some((d: any) => d.state === "done"), 15_000);
  expect((await hush.state()).little[2].url).toBeNull();
  await hush.key("n", "cmd", "shift");
  await hush.waitFor("a private window", s => s.windows.length === 2 && s.windows[1].kind === "private" && s.windows[1].space != null);
  await hush.window(1).key("t", "cmd");
  await hush.waitFor("the private command bar", s => s.windows[1].commandBar.inField);
  await hush.window(1).type(fixtures.url("/hello"));
  await hush.window(1).key("return");
  let s = await hush.waitFor("Hello in the private window", s => s.windows[1].page?.title === "Hello" && !s.windows[1].page.loading);
  expect(s.little.map((l: any) => l.frame.w)).toEqual([760, 760, 760]);

  quit = await hush.quit();
  expectQuit(quit);
  expect(hush.log()).toContain("kept Little window 1 for the next launch");
  expect(hush.log()).toContain("kept Little window 2 for the next launch");
  let saved = tabsFile();
  expect(saved.littles.map((l: any) => [l.space, l.url])).toEqual([["general", fixtures.url("/keep-a")], ["campus", fixtures.url("/third")]]);
  for (const l of saved.littles) expect(l.window).toBeGreaterThan(0);
  expect(saved.littles[0].frame).toMatchObject({ x: -20000, width: 760, height: 620 });
  expect(saved.sessions.campus).toBeDefined();
  saved.littles[0].frame.width = 700;
  saved.littles[0].frame.height = 500;
  writeFileSync(join(hush.dir, "tabs.json"), JSON.stringify(saved));

  hush = await Hush.launch("littles", { dir: hush.dir, args });
  s = await hush.waitFor("both Little windows back as they were", s => s.little.length === 2
    && s.little[0].title?.startsWith("a y700 tlit h2") && s.little[1].title === "Third" && !s.little[1].loading);
  expect(s.little.map((l: any) => [l.space, l.url])).toEqual([["general", fixtures.url("/keep-a")], ["campus", fixtures.url("/third")]]);
  expect(s.windows.map((w: any) => w.kind)).toEqual(["main"]);
  expect(s.little[0].frame).toMatchObject({ w: 700, h: 500 });
  expect(s.little[1].frame).toMatchObject({ w: 760, h: 620 });
  expect(s.window.key).toBe(false);
  // The Campus window loads that Space's profile, and the Space's own tabs wait for the user to open it.
  expect(s.spaces.find((space: any) => space.id === "campus").loaded).toBe(true);
  expect(s.tabs.campus).toBeUndefined();
  expect(hush.log()).toContain("came back in general with its history");
  expect(hush.log()).toContain("came back in campus with its history");
  await hush.little().capture("little-restored");
  await hush.little().key("[", "cmd");
  await hush.waitFor("the Campus window back on Second", s => little(s).title === "Second" && !little(s).loading);
  // The engine's record is used up, so the file keeps only what a crash would load.
  for (let i = 0; i < 40 && tabsFile().littles.some((l: any) => l.window || l.url === fixtures.url("/third")); i++) await Bun.sleep(50);
  saved = tabsFile();
  expect(saved.littles.map((l: any) => [l.space, l.url, l.window ?? null])).toEqual([
    ["general", fixtures.url("/keep-a"), null], ["campus", fixtures.url("/second"), null]]);
  expect(saved.sessions.campus).toBeDefined();

  // A killed Hush leaves the engine no record, so each window loads its address fresh.
  expect(await hush.kill()).toEqual([]);
  hush = await Hush.launch("littles", { dir: hush.dir, args });
  s = await hush.waitFor("both Little windows at their addresses", s => s.little.length === 2
    && s.little[0].title?.startsWith("a y0 t h1") && s.little[1].title === "Second" && !s.little[1].loading);
  expect(hush.log()).toContain("came back in campus at its address");
  await hush.little().key("w", "cmd");
  await hush.waitFor("the Campus window closed", s => s.little.length === 1);
  for (let i = 0; i < 40 && tabsFile().littles.length !== 1; i++) await Bun.sleep(50);
  expect(tabsFile().littles.map((l: any) => l.space)).toEqual(["general"]);
}, 110000);

test("a new Little window opens at the frame the last one was left in, and tabs.json gains only that frame", async () => {
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8"));
  const before = Object.keys(saved()).sort();
  expect(before).not.toContain("littleFrame");
  const count = (await hush.state()).little.length;
  expect(await hush.call("debug.frameEnd", { kind: "little", x: 150, y: 160, width: 520, height: 400 })).toMatchObject({ frame: { w: 520, h: 400 } });
  for (let i = 0; i < 40 && !("littleFrame" in saved()); i++) await Bun.sleep(50);
  expect(Object.keys(saved()).sort()).toEqual([...before, "littleFrame"].sort());
  expect(saved().littleFrame).toEqual({ x: 150, y: 160, width: 520, height: 400 });

  await hush.key("n", "cmd", "opt");
  const s = await hush.waitFor("a new Little window", s => s.little.length === count + 1 && little(s).fieldFocused);
  expect(little(s).frame).toMatchObject({ x: -20000, w: 520, h: 400 });
  await hush.little().key("w", "cmd");
  await hush.waitFor("the new Little window closed", s => s.little.length === count);
  expect(saved().littleFrame.x).toBe(150);
}, 110000);
