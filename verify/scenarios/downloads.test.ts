import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S22 downloads: the Space bar's Downloads button is dim until the session has a download and shows a ring while
// one runs. Its click, View > Downloads or Opt+Cmd+L opens the downloads panel over the sidebar's lower part, where each
// download has a row with its progress: a click opens it, a drag takes its file out, and the close button stops a
// running one. A toast says when a download finished. File > Save Page As saves the shown page where the save panel
// says as one Web Archive, and the saved page lists the same way, or as
// failed when no file landed.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("downloads", { cdp: false, args: ["--hush-url", fixtures.url("/hello")] });
  await hush.waitFor("the hello page", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const download = (s: any, name: string) => s.downloads.rows.find((r: any) => r.name === name);
const panel = (s: any) => s.sidebar.downloadsPanel;
const button = (s: any) => s.sidebar.downloadsButton;
const row = (s: any, name: string) => panel(s).rows?.find((r: any) => r.id === download(s, name)?.id);
const shown = (what: string, on: boolean) => hush.waitFor(what, s => panel(s).shown === on);
const entrances = (s: any, view: string) => s.motion.filter((m: any) => m.view === view);

test("the Downloads button opens an empty panel, and a finished download toasts and lists there, where its row opens it", async () => {
  const start = await hush.state();
  expect(button(start)).toMatchObject({ tip: "Downloads ⌥⌘L", alpha: 0.35, ring: null });
  expect(panel(start)).toEqual({ shown: false });
  expect(start.tips).toContainEqual(["Downloads", "Downloads ⌥⌘L"]);

  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(button(start).frame));
  const empty = await shown("the empty panel", true);
  expect(panel(empty)).toMatchObject({ empty: "No downloads yet", rows: [] });
  expect(button(empty).alpha).toBe(0.9);
  expect(entrances(empty, "downloadsPanel")).toEqual([{ view: "downloadsPanel", kind: "enter", duration: 0.18, scale: 0.97, reduced: false }]);
  // The panel sits right above the Space bar, inside the sidebar with 8 pt on each side.
  expect(panel(empty).frame.x).toBe(empty.sidebar.frame.x + 8);
  expect(panel(empty).frame.w).toBe(empty.sidebar.frame.w - 16);
  expect(panel(empty).frame.y + panel(empty).frame.h).toBeLessThanOrEqual(button(empty).frame.y);
  expect(empty.responder.inPage).toBe(start.responder.inPage);
  await hush.capture("empty");

  await hush.key("escape");
  const closed = await shown("the panel closed by Escape", false);
  expect(button(closed).alpha).toBe(0.35);

  await hush.call("debug.motion", { clear: true });
  await hush.open(fixtures.url("/report.txt"));
  const done = await hush.waitFor("report.txt done", s => download(s, "report.txt")?.state === "done", 15_000);
  const path = join(hush.dir, "Downloads", "report.txt");
  expect(download(done, "report.txt")).toMatchObject({ path, detail: "7 bytes", tip: path.replace(homedir(), "~") });
  expect(done.toast).toMatchObject({ shown: true, text: "Downloaded report.txt", action: null, button: null });
  // A download opens nothing: the button turns bright and the tab list gets no row.
  expect(panel(done)).toEqual({ shown: false });
  expect(button(done)).toMatchObject({ alpha: 0.9, ring: null });
  expect(done.sidebar.rows.map((r: any) => r.id)).toEqual(start.sidebar.rows.map((r: any) => r.id));
  expect(done.sidebar.laidOut).toBe(start.sidebar.laidOut);
  expect(readFileSync(path, "utf8")).toBe("grades\n");
  expect(done.page.title).toBe("Hello");

  await hush.key("l", "cmd", "opt");
  const listed = await shown("the panel from the key", true);
  expect(panel(listed).empty).toBeNull();
  expect(row(listed, "report.txt")).toMatchObject({ detail: "7 bytes", closeLabel: "Remove from List", closeShown: false, progress: null, hovering: false });
  expect(panel(listed).fade).toEqual({ top: 0, bottom: 0 });
  // Rows the panel opens with are there from the start, so none fades in.
  expect(entrances(listed, "downloadRow")).toEqual([]);
  await hush.capture("downloaded");

  await hush.hover(...center(row(listed, "report.txt").frame));
  expect(row(await hush.state(), "report.txt").hovering).toBe(true);

  await hush.click(...center(row(listed, "report.txt").frame));
  await hush.waitFor("the open", s => s.downloads.opened.length === 1);
  await hush.menu(...center(row(listed, "report.txt").frame), "Show in Finder");
  const opened = await hush.waitFor("the reveal", s => s.downloads.opened.length === 2);
  expect(opened.downloads.opened).toEqual([{ path, how: "open" }, { path, how: "reveal" }]);
  expect(panel(opened).shown).toBe(true);

  // A test instance records the drag instead of starting one, since a drag session follows the user's real mouse.
  const [x, y] = center(row(opened, "report.txt").frame);
  await hush.drag([x, y], [x + 40, y - 30]);
  const dragged = await hush.waitFor("the drag", s => s.downloads.opened.length >= 3);
  expect(dragged.downloads.opened).toEqual([{ path, how: "open" }, { path, how: "reveal" }, { path, how: "drag" }]);

  await hush.click(600, 400);
  await shown("the panel closed by a click on the page", false);
});

test("a running download fills the button's ring and its row, the stop button cancels it, and Remove from List drops its row", async () => {
  await hush.click(...center(button(await hush.state()).frame));
  await shown("the panel", true);
  await hush.call("debug.motion", { clear: true });
  await hush.open(fixtures.url("/big.dat"));
  const running = await hush.waitFor("big.dat part way", s => /^[1-9]\d?%$/.test(download(s, "big.dat")?.detail ?? "") && !!row(s, "big.dat"));
  expect(running.downloads.rows.map((r: any) => r.name)).toEqual(["big.dat", "report.txt"]);
  expect(panel(running).rows.map((r: any) => r.id)).toEqual(running.downloads.rows.map((r: any) => r.id));
  expect(download(running, "big.dat").tip).toMatch(/ of 2.1 MB$/);
  expect(row(running, "big.dat")).toMatchObject({ closeLabel: "Cancel Download", closeShown: true });
  // A running download with a known size fills a bar along its row and the button's ring as its bytes arrive.
  expect(Math.abs(row(running, "big.dat").progress * 100 - parseInt(download(running, "big.dat").detail))).toBeLessThan(1);
  expect(Math.abs(button(running).ring - row(running, "big.dat").progress)).toBeLessThan(0.01);
  expect(row(running, "report.txt").progress).toBeNull();
  // The row came while the panel showed, so it fades in once, with no grow.
  expect(entrances(running, "downloadRow")).toEqual([{ view: "downloadRow", kind: "enter", duration: 0.15, scale: null, reduced: false }]);
  expect(panel(running).frame.h).toBeGreaterThan(44);
  await hush.capture("running");

  await hush.click(...center(row(running, "big.dat").close));
  const cancelled = await hush.waitFor("big.dat cancelled", s => download(s, "big.dat")?.state === "cancelled");
  expect(download(cancelled, "big.dat").detail).toBe("Cancelled");
  expect(row(cancelled, "big.dat").progress).toBeNull();
  expect(button(cancelled).ring).toBeNull();
  expect(cancelled.toast.text).toBe("Downloaded report.txt");
  expect(readdirSync(join(hush.dir, "Downloads")).sort()).toEqual(["report.txt"]);
  // macOS keeps WebKit's network process out of Downloads, so WebKit writes here and Hush moves the finished file over.
  expect(readdirSync(join(hush.dir, "Partial Downloads"))).toEqual([]);

  await hush.menu(...center(row(cancelled, "big.dat").frame), "Remove from List");
  const removed = await hush.waitFor("the row gone", s => !download(s, "big.dat") && panel(s).rows.length === 1);
  expect(panel(removed).rows.map((r: any) => r.id)).toEqual([download(removed, "report.txt").id]);
  expect(existsSync(join(hush.dir, "Downloads", "big.dat"))).toBe(false);
  expect(panel(removed).shown).toBe(true);
});

test("a Space switch closes the panel, and a hidden sidebar slides out for it and stays out until it closes", async () => {
  expect(panel(await hush.state()).shown).toBe(true);
  await hush.key("2", "ctrl");
  const away = await hush.waitFor("Campus", s => s.space === "campus");
  expect(panel(away)).toEqual({ shown: false });
  // The list belongs to the session, so the button stays bright in every Space.
  expect(button(away).alpha).toBe(0.9);
  await hush.key("1", "ctrl");
  await hush.waitFor("General back", s => s.space === "general" && s.page?.title === "Hello");

  await hush.key("s", "cmd");
  await hush.waitFor("the sidebar hidden", s => !s.sidebar.visible && !s.sidebar.sliding);
  await hush.key("l", "cmd", "opt");
  const out = await hush.waitFor("the sidebar out with the panel", s => s.sidebar.peek && panel(s).shown && !s.sidebar.sliding);
  // The panel closed under the pointer and heard no exit, so a new open lights no row from the old place.
  expect(panel(out).rows.map((r: any) => r.hovering)).toEqual([false]);
  await hush.capture("slid out");
  await hush.hover(700, 300);
  await Bun.sleep(700);
  expect((await hush.state()).sidebar.peek).toBe(true);

  await hush.key("escape");
  await shown("the panel closed", false);
  await hush.hover(700, 301);
  await hush.waitFor("the sidebar back in", s => !s.sidebar.peek && !s.sidebar.sliding);
  await hush.key("s", "cmd");
  await hush.waitFor("the sidebar docked", s => s.sidebar.visible && !s.sidebar.sliding);
});

test("the panel shows 6 rows and half of the next, and scrolls to the rest, in both appearances", async () => {
  const names = ["a.txt", "b.txt", "c.txt", "d.txt", "e.txt", "f.txt"];
  for (const name of names) {
    await hush.open(fixtures.url(`/files/${name}`));
    await hush.waitFor(`${name} done`, s => download(s, name)?.state === "done", 15_000);
  }
  const state = await hush.state();
  await hush.click(...center(button(state).frame));
  const full = await hush.waitFor("7 rows", s => panel(s).shown && panel(s).rows.length === 7);
  expect(full.downloads.rows.map((r: any) => r.name)).toEqual([...names].reverse().concat("report.txt"));
  // 6 rows of 36 pt with 4 pt between them, then half of the seventh under a fade, so the list reads as one that scrolls.
  expect(panel(full).frame.h).toBe(268);
  expect(panel(full).scroll).toEqual({ top: 0, height: 276, shown: 260 });
  expect(panel(full).fade).toEqual({ top: 0, bottom: 1 });
  const last = row(full, "report.txt").frame;
  expect(last.y).toBeLessThan(panel(full).frame.y + panel(full).frame.h);
  expect(last.y + last.h).toBeGreaterThan(panel(full).frame.y + panel(full).frame.h);
  for (const name of ["light", "dark"]) {
    await hush.call("debug.appearance", { name });
    await hush.capture(`full ${name}`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  await hush.click(...center(button(full).frame));
  await shown("the panel closed by its button", false);
});

// The row words a size the way ByteCountFormatter's file style does, in bytes under 1000 and in whole KB up to a MB.
const onDisk = (path: string) => {
  const size = statSync(path).size;
  return size < 1000 ? `${size} bytes` : `${Math.round(size / 1000)} KB`;
};

// WebKit writes the page and its frames as one Web Archive.
test("Shift+Cmd+S saves the page and its frame where the save panel says, and lists it with its size on disk", async () => {
  await hush.open(fixtures.url("/frame"));
  await hush.waitFor("the frame page", s => s.page?.title === "Frame" && !s.page.loading);
  const name = "Framed.webarchive";
  const path = join(hush.dir, name);
  await hush.call("debug.savePanel", { path });
  await hush.key("s", "cmd", "shift");
  const done = await hush.waitFor(`${name} done`, s => download(s, name)?.state === "done", 15_000);
  expect(done.savePanels).toEqual([{ kind: "save", name: "Frame.webarchive", path, types: ["com.apple.webarchive"] }]);
  const archive = readFileSync(path).toString("latin1");
  expect(archive.startsWith("bplist00")).toBe(true);
  expect(archive).toContain("<h1>framed</h1>");
  expect(archive).toContain("<h1>third page</h1>");
  expect(existsSync(join(hush.dir, "Framed_files"))).toBe(false);
  const detail = onDisk(path);
  expect(download(done, name)).toMatchObject({ path, detail });
  expect(done.toast).toMatchObject({ shown: true, text: `Downloaded ${name}`, action: null, button: null });
  expect(done.downloads.rows[0].name).toBe(name);
  await hush.key("l", "cmd", "opt");
  const listed = await shown("the panel", true);
  expect(row(listed, name)).toMatchObject({ detail });
  await hush.capture("saved");
});

// A PDF shows in a document of its own, and an archive of it would hold no file, so it saves as the PDF under its file's name.
test("Shift+Cmd+S on a PDF saves the PDF itself, named and titled by its file", async () => {
  await hush.open(fixtures.url("/doc.pdf"));
  await hush.waitFor("the PDF", s => s.page?.url?.endsWith("/doc.pdf") && !s.page.loading);
  const path = join(hush.dir, "Saved.pdf");
  await hush.call("debug.savePanel", { path });
  await hush.key("s", "cmd", "shift");
  const done = await hush.waitFor("Saved.pdf done", s => download(s, "Saved.pdf")?.state === "done", 15_000);
  expect(done.savePanels.at(-1)).toEqual({ kind: "save", name: "doc.pdf", path, types: ["com.adobe.pdf"] });
  const saved = readFileSync(path, "latin1");
  expect([saved.slice(0, 5), saved.trimEnd().endsWith("%%EOF")]).toEqual(["%PDF-", true]);
  expect(download(done, "Saved.pdf")).toMatchObject({ path, detail: onDisk(path) });
  await hush.waitFor("the PDF titled by its file", s => s.page?.title === "doc.pdf", 5000);
});

test("Shift+Cmd+S on a text 404 at a .txt.pdf address offers the address's own name, which the panel keeps", async () => {
  await hush.open(fixtures.url("/rfc/rfc9110.txt.pdf"));
  await hush.waitFor("the text 404", s => s.page?.url?.endsWith("/rfc9110.txt.pdf") && !s.page.loading);
  const path = join(hush.dir, "Saved 404.txt");
  await hush.call("debug.savePanel", { path });
  await hush.key("s", "cmd", "shift");
  const done = await hush.waitFor("the 404's save ended", s => ["done", "failed"].includes(download(s, "Saved 404.txt")?.state), 15_000);
  // A panel that takes only text would name the file rfc9110.txt.pdf.txt, so this one takes any type.
  expect(done.savePanels.at(-1)).toEqual({ kind: "save", name: "rfc9110.txt.pdf", path, types: [] });
  expect(download(done, "Saved 404.txt").state).toBe("done");
  expect(readFileSync(path, "utf8")).toBe("404 - Not found\n");
});

test("a page saved where nothing can be written lists as failed, with no file", async () => {
  const locked = join(hush.dir, "locked");
  mkdirSync(locked);
  chmodSync(locked, 0o500);
  const path = join(locked, "Locked.html");
  try {
    await hush.call("debug.savePanel", { path });
    await hush.key("s", "cmd", "shift");
    const ended = await hush.waitFor("Locked.html ended", s => ["done", "failed"].includes(download(s, "Locked.html")?.state), 15_000);
    expect(existsSync(path)).toBe(false);
    expect(download(ended, "Locked.html")).toMatchObject({ path, state: "failed", detail: "Failed" });
    expect(ended.toast).toMatchObject({ shown: true, text: "Locked.html failed to download" });
  } finally {
    chmodSync(locked, 0o700);
  }
});

test("a saved page that can't be written lists a failed row and says so in a toast", async () => {
  await hush.key("escape");
  await shown("the panel closed", false);
  const name = "Lost.webarchive";
  writeFileSync(join(hush.dir, "not-a-folder"), "");
  const path = join(hush.dir, "not-a-folder", name);
  await hush.call("debug.savePanel", { path });
  await hush.key("s", "cmd", "shift");
  const failed = await hush.waitFor(`${name} failed`, s => download(s, name)?.state === "failed", 15_000);
  expect(failed.toast).toMatchObject({ shown: true, text: `${name} failed to download` });
  expect(failed.downloads.rows[0].name).toBe(name);
});

// The page's own process makes the archive, so a page that keeps that process busy closes before its archive comes.
test("a page closed while its saved copy is made still lists the file", async () => {
  await hush.newTab(fixtures.url("/hang?ms=2000"));
  await hush.waitFor("the hang page painted", s => s.page?.title === "Hang");
  const name = "Busy.webarchive";
  const path = join(hush.dir, name);
  await hush.call("debug.savePanel", { path });
  await hush.key("h");
  await hush.key("s", "cmd", "shift");
  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the busy tab closed", s => !s.tabs.general.open.some((t: any) => t.url.includes("/hang")));
  expect(download(closed, name)?.state).toBe("running");
  const done = await hush.waitFor(`${name} done`, s => download(s, name)?.state === "done", 15_000);
  expect(readFileSync(path).toString("latin1")).toContain("h hangs this page");
  expect(download(done, name)).toMatchObject({ path, detail: onDisk(path) });
});

test("a file input on the user's tab asks through an open panel that takes one file, many or a folder, and a page that leaves ends its ask", async () => {
  const opens = (s: any) => s.savePanels.filter((p: any) => p.kind === "open");
  const asked = async (count: number) => opens(await hush.waitFor(`open panel ${count}`, s => opens(s).length === count))[count - 1];
  const start = opens(await hush.state()).length;
  const a = join(hush.dir, "a.txt");
  const b = join(hush.dir, "b.txt");
  writeFileSync(a, "a\n");
  writeFileSync(b, "bb\n");
  await hush.newTab(fixtures.url("/files"));
  await hush.waitFor("the files page", s => s.page?.title === "Files" && !s.page.loading);
  const page = await hush.waitForPage("the files page", p => p.url() === fixtures.url("/files"));
  const picked = (text: string) => page.waitForFunction(text => document.querySelector("#picked")!.textContent === text, text);
  const count = (id: string) => page.evaluate(id => (document.getElementById(id) as HTMLInputElement).files!.length, id);

  // A test instance shows no panel, so one with nothing armed cancels and the input stays empty.
  await page.click("#one");
  expect(await asked(start + 1)).toEqual({ kind: "open", name: null, path: null, multiple: false, folders: false });
  expect(await count("one")).toBe(0);

  // An input for one file takes one, even when the panel is handed two.
  await hush.call("debug.openPanel", { paths: [a, b] });
  await page.click("#one");
  expect(await asked(start + 2)).toEqual({ kind: "open", name: null, path: a, multiple: false, folders: false });
  await picked("one: a.txt 2");

  await hush.call("debug.openPanel", { paths: [a, b] });
  await page.click("#many");
  expect(await asked(start + 3)).toEqual({ kind: "open", name: null, path: a, multiple: true, folders: false });
  await picked("many: a.txt 2, b.txt 3");

  await page.click("#folder");
  expect(await asked(start + 4)).toMatchObject({ kind: "open", path: null, folders: true });
  expect(await count("folder")).toBe(0);

  // The panel is still up when the page leaves, so the ask ends there with no file and the next page's input asks anew.
  await hush.call("debug.openPanel", { hold: true });
  await page.click("#one");
  await asked(start + 5);
  expect(hush.log()).not.toContain("file chooser dropped");
  await hush.open(fixtures.url("/files?again"));
  await hush.waitFor("the page loaded again", s => s.page?.url === fixtures.url("/files?again") && !s.page.loading);
  expect(hush.log().match(/file chooser dropped, since its page left/g)).toHaveLength(1);
  const again = await hush.waitForPage("the files page again", p => p.url() === fixtures.url("/files?again"));
  await again.waitForFunction(() => document.querySelector("#picked")!.textContent === "none");
  await hush.call("debug.openPanel", { paths: [b] });
  await again.click("#one");
  expect(await asked(start + 6)).toMatchObject({ kind: "open", path: b, multiple: false });
  await again.waitForFunction(() => document.querySelector("#picked")!.textContent === "one: b.txt 3");
  // A close waits for the page's answer, so the next test reads its tabs only once this one is gone.
  await hush.key("w", "cmd");
  await hush.waitFor("the files tab closed", s => !s.tabs.general.open.some((t: any) => t.url.includes("/files")));
});

// Chromium closes a tab whose first load only downloads a file, so the tab the user used before shows again.
test("a new tab sent straight to a file closes once its download starts, and the tab before it shows again", async () => {
  const before = await hush.state();
  const tabs = before.tabs.general.open.map((t: any) => t.id);
  await hush.newTab(fixtures.url("/files/lone.txt"));
  const s = await hush.waitFor("lone.txt done and its tab closed", s => download(s, "lone.txt")?.state === "done" && s.tabs.general.open.length === tabs.length, 15_000);
  expect(s.tabs.general.open.map((t: any) => t.id)).toEqual(tabs);
  expect(s.tabs.general.active).toBe(before.tabs.general.active);
  expect(readFileSync(join(hush.dir, "Downloads", "lone.txt"), "utf8")).toBe("lone.txt\n");
});

// A Files & Folders switch the user turned off fails Hush's move of the finished file, so the toast names the switch rather than the file.
test("a download Hush can't write into Downloads says macOS keeps Hush out and offers Settings", async () => {
  const folder = join(hush.dir, "Downloads");
  chmodSync(folder, 0o500);
  try {
    await hush.newTab(fixtures.url("/files/kept-out.txt"));
    const s = await hush.waitFor("kept-out.txt failed", s => download(s, "kept-out.txt")?.state === "failed", 15_000);
    expect(s.toast).toMatchObject({ shown: true, text: "macOS keeps Hush out of Downloads", action: "Open Settings" });
    expect(existsSync(join(folder, "kept-out.txt"))).toBe(false);
    await hush.click(...center(s.toast.button));
    await hush.waitFor("the button acted", () => hush.log().includes("download: would open Files & Folders in System Settings"));
  } finally {
    chmodSync(folder, 0o700);
  }
});
