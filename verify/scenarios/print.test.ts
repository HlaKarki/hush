import { afterAll, beforeAll, expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row, type Frame } from "../lib/sidebar";

// S30 print: Cmd+P and a page's window.print() lay the page out for print into a PDF with no panel and show it over the
// tab's card in Hush's own preview (`PrintPreview`), with Save as PDF, Print… while the Mac has a printer, and Cancel. The
// keyboard goes into it, unless the page printed by itself while the user typed in the address field. Save as PDF writes the file, the preview stays with its tab, Escape or closing the tab ends it, a
// popup grows to hold it, and an agent page's preview closes at once so its window.print() returns. The checks read the
// PDF's pages and text from debug.state and press Hush's own buttons. A test only ever
// saves a PDF, so no test sends a print job.
const fixtures = serveFixtures();
let hush: Hush;
let start: string;

beforeAll(async () => {
  hush = await Hush.launch("print", { args: ["--hush-url", fixtures.url("/popup")] });
  const s = await hush.waitFor("the start tab", s => s.page?.title === "Popup");
  start = open(s)[0].id;
});

// An immutable file left behind would stop the profile's removal, so the flag comes off even when a check fails.
let immutable: string | null = null;
const mutable = () => { if (immutable) execFileSync("chflags", ["nouchg", immutable]); immutable = null; };

afterAll(async () => {
  fixtures.stop();
  mutable();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const within = (inner: Frame, outer: Frame) =>
  inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.w <= outer.x + outer.w && inner.y + inner.h <= outer.y + outer.h;

const preview = (s: any) => s.webDialog.shown?.preview;
// Hush lays a print out into a PDF in the support folder's print folder, so a check reads what's left there.
const prints = () => join(hush.dir, "print");
const printFiles = () => existsSync(prints()) ? readdirSync(prints()) : [];
const printRow = (r: any) => r?.kind === "command" && r.title === "Print…";

// The command bar lists only the menu's enabled commands, so it says whether Print can run with no key sent to a disabled item.
async function printOffered() {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("print");
  const s = await hush.waitFor("the bar's answer", s => s.commandBar.answered === "print");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  return s.commandBar.rows.some(printRow);
}

async function until(what: string, check: () => boolean | Promise<boolean>, timeoutMs = 10000) {
  const end = Date.now() + timeoutMs;
  while (!(await check())) {
    if (Date.now() > end) throw new Error(`timed out waiting for ${what}`);
    await Bun.sleep(100);
  }
}

test("Cmd+P shows the page laid out for print over the card with the keyboard in it, and Save as PDF writes the file", async () => {
  expect(await printOffered()).toBe(true);
  await hush.open(fixtures.url("/printable"));
  await hush.waitFor("the printable page", s => s.page?.title === "Printable" && !s.page.loading);
  const page = await hush.waitForPage("the printable page", p => p.url() === fixtures.url("/printable"));
  await hush.key("p", "cmd");
  let s = await hush.waitFor("the preview over the card", s => preview(s)?.pages > 0 && s.responder.inDialog);
  expect(s.webDialog.shown).toMatchObject({ tab: start, title: "Print" });
  expect(within(s.webDialog.shown.frame, s.sidebar.card)).toBe(true);
  // The page's print style shows only on paper, and its page break starts a second sheet.
  expect(preview(s)).toMatchObject({ pages: 2, count: "2 pages" });
  expect(preview(s).text).toContain("only on paper");
  expect(preview(s).text).not.toContain("only on screen");
  expect(preview(s).buttons.map((b: any) => b.title)).toEqual(preview(s).printers ? ["Save as PDF", "Print…", "Cancel"] : ["Save as PDF", "Cancel"]);
  expect(preview(s).buttons.every((b: any) => b.enabled && within(b.frame, s.webDialog.shown.frame))).toBe(true);
  await until("the page's print events", async () => (await page.evaluate(() => (window as any).printEvents.length)) === 2);
  expect(await page.evaluate(() => (window as any).printEvents)).toEqual(["beforeprint", "afterprint"]);
  expect(await printOffered()).toBe(false);
  s = await hush.waitFor("the keyboard back in the preview", s => s.responder.inDialog);
  // A page's own print() while its preview is up returns at once, since one page holds one preview.
  expect(await page.evaluate(() => { print(); return "returned"; })).toBe("returned");
  await hush.capture("preview");
  expect(printFiles()).toHaveLength(1);

  // A save into a folder that isn't there fails, so a toast gives the reason and the preview stays for another try.
  const nowhere = join(hush.dir, "missing", "Printable.pdf");
  await hush.call("debug.savePanel", { path: nowhere });
  await hush.key("return");
  s = await hush.waitFor("the failed save's toast", s => s.toast?.shown && s.toast.text.startsWith("Couldn't save"));
  expect(s.toast).toMatchObject({ text: "Couldn't save the PDF: No such file or directory", icon: "exclamationmark.triangle" });
  expect([preview(s)?.pages, existsSync(nowhere), printFiles().length]).toEqual([2, false, 1]);
  await hush.waitFor("the keyboard back in the preview", s => s.responder.inDialog);

  // A save over a file that fails leaves the file that was there, since the print lands beside it before it takes its place.
  const pdf = join(hush.dir, "Printable.pdf");
  writeFileSync(pdf, "planted");
  const laid = join(prints(), printFiles()[0]);
  chmodSync(laid, 0);
  await hush.call("debug.savePanel", { path: pdf });
  await hush.key("return");
  s = await hush.waitFor("the unreadable print's toast", s => s.toast?.shown && s.toast.text === "Couldn't save the PDF: Permission denied");
  chmodSync(laid, 0o644);
  expect([preview(s)?.pages, existsSync(pdf) && readFileSync(pdf, "utf8"), readdirSync(hush.dir).filter(n => n.endsWith(".pdf"))]).toEqual([2, "planted", ["Printable.pdf"]]);
  await hush.waitFor("the keyboard back in the preview", s => s.responder.inDialog);

  // An immutable file takes no replace, so this save fails after its copy lands beside the file, and the copy goes too.
  const failed = () => hush.log().match(/print couldn't save the PDF/g)?.length ?? 0;
  expect(failed()).toBe(2);
  execFileSync("chflags", ["uchg", pdf]);
  immutable = pdf;
  await hush.call("debug.savePanel", { path: pdf });
  await hush.key("return");
  await until("the failed replace", () => failed() === 3);
  s = await hush.waitFor("the immutable file's toast", s => s.toast?.shown && s.toast.text === "Couldn't save the PDF: Permission denied");
  expect([preview(s)?.pages, readFileSync(pdf, "utf8"), readdirSync(hush.dir).filter(n => n.endsWith(".pdf"))]).toEqual([2, "planted", ["Printable.pdf"]]);
  mutable();
  await hush.waitFor("the keyboard back in the preview", s => s.responder.inDialog);

  await hush.call("debug.savePanel", { path: pdf });
  await hush.key("return");
  s = await hush.waitFor("the preview gone", s => s.webDialog.shown === null && s.webDialog.held.length === 0 && s.responder.inPage);
  expect(s.savePanels).toEqual([nowhere, pdf, pdf, pdf].map(path => ({ kind: "save", name: "Printable.pdf", path, types: ["com.adobe.pdf"] })));
  await until("the PDF", () => existsSync(pdf) && statSync(pdf).size > 0);
  expect(readFileSync(pdf).subarray(0, 4).toString()).toBe("%PDF");
  expect(printFiles()).toEqual([]);
  expect(await printOffered()).toBe(true);
});

test("the preview stays with its tab, Escape closes it, and closing the tab takes its preview along", async () => {
  await hush.key("p", "cmd");
  await hush.waitFor("the preview", s => preview(s)?.pages > 0 && s.responder.inDialog);
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("Second with no preview", s => s.page?.title === "Second" && s.webDialog.shown === null);
  expect(s.webDialog.held).toEqual([{ tab: start, title: "Print" }]);
  // A sleep would drop the page under its preview, so a tab with a print up stays awake.
  expect(await hush.call("debug.sleep", { tab: start })).toEqual({ slept: false });

  await hush.click(...center(row(s, start).frame));
  s = await hush.waitFor("the preview back with its tab", s => s.webDialog.shown?.tab === start && s.responder.inDialog);
  expect(preview(s)).toMatchObject({ pages: 2, count: "2 pages" });
  await hush.key("escape");
  await hush.waitFor("Escape closed it", s => s.webDialog.shown === null && s.webDialog.held.length === 0 && s.responder.inPage);
  expect(printFiles()).toEqual([]);

  await hush.key("p", "cmd");
  await hush.waitFor("the preview again", s => s.webDialog.shown?.tab === start);
  await hush.key("w", "cmd");
  s = await hush.waitFor("the tab and its preview gone", s => s.page?.title === "Second" && s.webDialog.held.length === 0);
  expect(open(s)).toHaveLength(1);
  expect(hush.log().match(/print cancelled/g)).toHaveLength(2);
  // The layout holds its PDF until it lets go, about 0.1 s after a close cut it short, so the check waits for the file to go.
  await until("the cut layout's PDF gone", () => printFiles().length === 0);
});

test("a popup's window.print() grows the popup to hold the preview, and its script goes on only after Cancel", async () => {
  await hush.open(fixtures.url("/popup"));
  await hush.waitFor("the opener", s => s.page?.title === "Popup");
  const opener = await hush.waitForPage("the opener page", p => p.url() === fixtures.url("/popup"));
  const [popup] = await Promise.all([opener.waitForEvent("popup"), opener.click("#window")]);
  let s = await hush.waitFor("a popup window", s => s.popups[0]?.title === "Second");
  const before = s.popups[0].size;
  // print() holds the page's script until the preview ends, so the new title says the script went on after it.
  await popup.evaluate(() => { setTimeout(() => { print(); document.title = "Printed"; }, 0); });
  s = await hush.waitFor("the preview in the popup", s => s.popups[0]?.dialog?.preview?.pages > 0 && s.popups[0].dialog.focused);
  const { size, dialog } = s.popups[0];
  expect(size.w).toBeGreaterThan(before.w);
  expect(size.h).toBeGreaterThan(before.h);
  expect(within(dialog.frame, { x: 24, y: 24, w: size.w - 48, h: size.h - 48 })).toBe(true);
  expect(s.webDialog.held).toEqual([]);
  expect(dialog.preview).toMatchObject({ pages: 1, count: "1 page" });
  expect(dialog.preview.text).toContain("second page");
  await hush.popup().capture("popup-preview");
  expect((await hush.state()).popups[0].title).toBe("Second");
  const cancel = dialog.preview.buttons.find((b: any) => b.title === "Cancel");
  await hush.popup().click(...center(cancel.frame));
  await hush.waitFor("the popup's script past its print", s => s.popups[0]?.title === "Printed" && s.popups[0].dialog === null);
});

test("an agent page's window.print() returns, since nobody would see its preview", async () => {
  const started = await hush.call("task.start", { name: "printer", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(fixtures.url("/hello"));
  const printed = page.evaluate(() => { print(); return "returned"; });
  expect(await Promise.race([printed, Bun.sleep(15000).then(() => "still blocked")])).toBe("returned");
  expect(hush.log()).toContain("a task's page asked to print, so the ask returned at once");
  expect((await hush.state()).webDialog.held).toEqual([]);
  await hush.call("task.end", { name: "printer" });
});

// Chromium holds a hidden tab's preview until the tab shows and keeps its window.print() waiting, so Hush's print waits with its tab too.
test("a hidden tab's window.print() waits with its tab, shows once the tab shows, and returns after Escape", async () => {
  const titleOf = (s: any, id: string) => open(s).find(t => t.id === id)?.title;
  let s = await hush.state();
  const back = s.tabs.general.active;
  await hush.newTab(fixtures.url("/printable"));
  s = await hush.waitFor("the printable tab", s => s.page?.title === "Printable" && !s.page.loading);
  const tab = s.tabs.general.active;
  const page = await hush.waitForPage("the printable page", p => p.url() === fixtures.url("/printable"));
  await hush.click(...center(row(s, back).frame));
  await hush.waitFor("the other tab shown", s => s.tabs.general.active === back && s.page?.loading === false);

  await page.evaluate(() => { setTimeout(() => { print(); document.title = "Printed"; }, 0); });
  s = await hush.waitFor("the print held with its hidden tab", s => s.webDialog.held.some((h: any) => h.tab === tab));
  expect([s.webDialog.shown, s.webDialog.held]).toEqual([null, [{ tab, title: "Print" }]]);

  s = await hush.state();
  await hush.click(...center(row(s, tab).frame));
  s = await hush.waitFor("the preview with its tab", s => s.webDialog.shown?.tab === tab && s.responder.inDialog && preview(s)?.pages > 0);
  expect(titleOf(s, tab)).toBe("Printable");
  expect(preview(s)).toMatchObject({ pages: 2, count: "2 pages" });
  await hush.key("escape");
  await hush.waitFor("the page's script past its print", s => s.webDialog.shown === null && s.webDialog.held.length === 0 && titleOf(s, tab) === "Printed");
  expect(printFiles()).toEqual([]);
});

test("a page's window.print() leaves the keyboard in the address field the user types in", async () => {
  await hush.newTab(fixtures.url("/printable"));
  await hush.waitFor("the printable tab", s => s.page?.url === fixtures.url("/printable") && !s.page.loading);
  await hush.key("l", "cmd");
  await hush.waitFor("the address field", s => s.responder.inAddress);
  await hush.type("half");
  await hush.call("debug.eval", { js: "setTimeout(() => print(), 50); return 1" });
  let s = await hush.waitFor("the page's print", s => preview(s)?.pages > 0);
  expect([s.address, s.responder.inAddress]).toEqual(["half", true]);
  await hush.click(...center(preview(s).buttons.find((b: any) => b.title === "Cancel").frame));
  s = await hush.waitFor("the page's print gone", s => s.webDialog.shown === null);
  expect([s.address, s.responder.inAddress]).toEqual(["half", true]);
  await hush.key("w", "cmd");
});

// Chromium prints a PDF shown in the tab page by page at each page's own size and fits its preview to the whole page, so Hush's preview and file do the same.
test("a PDF's preview shows its first page whole, and Save as PDF keeps each page's own size", async () => {
  await hush.newTab(fixtures.url("/sizes.pdf"));
  // The PDF view takes the file's name as the title once it holds the document.
  await hush.waitFor("the PDF", s => s.page?.url === fixtures.url("/sizes.pdf") && !s.page.loading && s.page.title === "sizes.pdf");
  const file = join(hush.dir, "Sizes.pdf");
  await hush.call("debug.savePanel", { path: file });
  await hush.key("p", "cmd");
  const s = await hush.waitFor("the PDF's preview", s => preview(s)?.pages > 0 && s.responder.inDialog);
  const shown = preview(s);
  expect([shown.count, shown.sizes]).toEqual(["2 pages", [[612, 792], [400, 300]]]);
  expect(shown.text).toContain("top line 1");
  expect(shown.text).toContain("bottom line 1");
  expect(within(shown.firstPage, shown.pageArea)).toBe(true);
  expect(Math.abs(shown.firstPage.w / shown.firstPage.h - 612 / 792)).toBeLessThan(0.01);
  await hush.capture("pdf-preview");
  await hush.key("return");
  await hush.waitFor("the preview gone", s => s.webDialog.shown === null && s.webDialog.held.length === 0);
  await until("the saved PDF", () => existsSync(file) && statSync(file).size > 0);
  const boxes = [...readFileSync(file).toString("latin1").matchAll(/\/MediaBox\s*\[([^\]]*)\]/g)].map(m => m[1].trim().split(/\s+/).map(Number).join(" "));
  expect([...new Set(boxes)].sort()).toEqual(["0 0 400 300", "0 0 612 792"]);
  await hush.key("w", "cmd");
  await hush.waitFor("the PDF's tab gone", s => s.page?.url !== fixtures.url("/sizes.pdf"));
});

// Chromium says it's loading in the middle of its page area until the first page shows, so Hush's layout of a long page reads the same.
test("a long page's preview says it's loading until its pages show", async () => {
  await hush.newTab(fixtures.url("/long"));
  await hush.waitFor("the long page", s => s.page?.title === "Long" && !s.page.loading);
  await hush.key("p", "cmd");
  let s = await hush.waitFor("the preview", s => preview(s) != null);
  expect(preview(s)).toMatchObject({ pages: 0, waiting: "Loading preview…", count: "" });
  await hush.capture("loading-preview");
  s = await hush.waitFor("the pages", s => preview(s)?.pages > 0, 30000);
  expect([preview(s).waiting, preview(s).count]).toEqual([null, `${preview(s).pages} pages`]);
  await hush.key("escape");
  await hush.waitFor("the preview gone", s => s.webDialog.shown === null && s.responder.inPage);
  await hush.key("w", "cmd");
  await hush.waitFor("the long tab gone", s => s.page?.title !== "Long");
});

// A quit or a crash can leave a print's PDF behind, so a launch clears the print folder before any print.
test("a quit with a preview up exits cleanly, and the next launch leaves no print file behind", async () => {
  await hush.open(fixtures.url("/printable"));
  await hush.waitFor("the printable page", s => s.page?.title === "Printable" && !s.page.loading);
  await hush.key("p", "cmd");
  await hush.waitFor("the preview", s => preview(s)?.pages > 0);
  expect(printFiles()).toHaveLength(1);
  writeFileSync(join(prints(), "left.pdf"), "%PDF");
  const dir = hush.dir;
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("print", { args: ["--hush-url", fixtures.url("/second")], dir });
  await hush.waitFor("the relaunch", s => s.page !== null && !s.page.loading);
  expect(printFiles()).toEqual([]);
});
