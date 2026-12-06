import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S42 private window: Shift+Cmd+N opens a Little window on the Space's incognito profile, dark and marked Private.
// Its cookies stay out of the Space and are gone once the last private window closes, its pages leave no history,
// a link it opens in a new tab gets another private window, and the page menu opens a link in one. Its loads, pop-ups,
// dialogs, downloads and self-closes log with "a private page" where a tab's name the host and the file.
const fixtures = serveFixtures();
const port = new URL(fixtures.url("/")).port;
const host = `127.0.0.1:${port}`;
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("private", { args: ["--hush-url", fixtures.url("/jar"), "--host-resolver-rules=MAP privmark.test 127.0.0.1,MAP tabmark.test 127.0.0.1"] });
  await hush.waitFor("the jar tab", s => s.page?.title === "Jar empty");
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const little = (s: any) => s.little.at(-1);
const open = (s: any) => s.tabs.general.open as any[];

async function newPrivate() {
  await hush.key("N", "cmd", "shift");
  return hush.waitFor("a private window with its field focused", s => little(s)?.private && little(s).fieldFocused);
}

async function load(url: string, title: string) {
  await hush.little().key("l", "cmd");
  await hush.waitFor("the private field focused", s => little(s)?.fieldFocused);
  await hush.little().key("a", "cmd");
  await hush.little().type(url);
  await hush.little().key("return");
  return hush.waitFor(`${title} in the private window`, s => little(s)?.title === title && !little(s).loading);
}

test("Shift+Cmd+N opens a private window whose cookie stays out of the Space", async () => {
  const timed = () => hush.log().split("\n").filter(l => /^\d{4}-\d\d-\d\d \S+ page loaded /.test(l)).length;
  const before = timed();
  expect(before).toBeGreaterThan(0);
  let s = await newPrivate();
  expect(s.little).toHaveLength(1);
  expect(little(s)).toMatchObject({ space: "general", private: true, title: "Private", open: null, chevron: null });
  expect(little(s).privateLabel.w).toBeGreaterThan(0);
  expect(s.window.key).toBe(false);

  await load(fixtures.url("/bake"), "Baked");
  s = await load(fixtures.url("/jar"), "Jar crumb=1");
  expect(little(s).address).toBe(host);
  await hush.little().capture("private-window");
  // A tab's load times go to the log with its host, and a private page leaves neither.
  expect(timed()).toBe(before);

  await hush.key("r", "cmd");
  s = await hush.waitFor("the Space's jar reloaded", s => s.page?.title === "Jar empty" && !s.page.loading);
  expect(timed()).toBe(before + 1);
  expect(open(s)).toHaveLength(1);
});

test("a new tab link in a private window opens in another private window", async () => {
  await hush.waitForPage("the private jar", () => hush.pages().filter(p => p.url() === fixtures.url("/jar")).length === 2);
  let s = await hush.state();
  const page = little(s).page;
  await hush.little().click(page.x + page.w / 2, page.y + page.h / 4);
  s = await hush.waitFor("Third in a second private window", s => s.little.length === 2 && little(s).url === fixtures.url("/third"));
  expect(s.little.map((w: any) => w.private)).toEqual([true, true]);
  expect(s.little[0].title).toBe("Jar crumb=1");
  expect(open(s)).toHaveLength(1);
});

test("closing every private window drops its cookies, and history keeps only the Space's pages", async () => {
  await hush.little().key("w", "cmd");
  await hush.waitFor("one private window", s => s.little.length === 1);
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window", s => s.little.length === 0);
  expect(hush.log()).toContain("private profile dropped for");

  await newPrivate();
  await load(fixtures.url("/jar"), "Jar empty");
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window again", s => s.little.length === 0);

  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second in the Space", s => s.page?.title === "Second" && open(s).length === 2);
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type(`${host}/`);
  // One answer lists the Space's own visit, so the same answer is where a private visit would show.
  const s = await hush.waitFor("a history row for Second", s =>
    s.commandBar.rows.some((r: any) => r.kind === "history" && r.target.url === fixtures.url("/second")));
  expect(s.commandBar.rows.filter((r: any) => r.target.url?.endsWith("/bake") || r.title === "Baked")).toEqual([]);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
});

async function visit(url: string, file: string, sheet: (s: any) => any, key: (name: string) => Promise<unknown>) {
  const page = await hush.waitForPage("the marked page", p => p.url() === url, 15000);
  await page.evaluate(() => { document.title = "Quillmark Title"; });
  await page.evaluate(() => { setTimeout(() => alert("quill"), 0); });
  await hush.waitFor("the alert", s => sheet(s)?.message === "quill");
  await key("escape");
  await hush.waitFor("the alert answered", s => !sheet(s));
  const closed = hush.log().split("page closed itself").length;
  await page.evaluate(() => { window.open("/popped", "_blank", "width=420,height=320"); });
  await hush.waitFor("the pop-up closed itself", () => hush.log().split("page closed itself").length > closed, 15000);
  await page.evaluate(path => { location.href = path; }, `/files/${file}`);
  await hush.waitFor("the download done", s => s.downloads.rows.some((r: any) => r.name === file && r.state === "done"), 15000);
}

test("a private window's load, alert, pop-up, download and self-close log no host, title or file, where a tab's keep theirs", async () => {
  const start = hush.log().split("\n").length - 1;
  const lines = () => hush.log().split("\n").slice(start);
  const privateURL = `http://privmark.test:${port}/hello`;
  await newPrivate();
  await load(privateURL, "Hello");
  await visit(privateURL, "quillmark-private.txt", s => little(s)?.sheet, name => hush.little().key(name));
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window", s => s.little.length === 0);
  const privately = lines();
  // The host map is the harness's own proxy and runs only in a test instance, so its lines are not the page's.
  const pageLines = privately.filter(l => !l.includes(" hostmap: "));
  for (const leak of ["privmark.test", "quillmark-private.txt", "Quillmark Title"]) expect(pageLines.filter(l => l.includes(leak))).toEqual([]);
  for (const line of ["page opened a pop-up window on a private page", "alert on a private page", "page closed itself at a private page",
    "download started from a private page", "download done: a private page"]) {
    expect(privately.some(l => l.endsWith(line))).toBe(true);
  }

  const tabURL = `http://tabmark.test:${port}/hello`;
  const tabs = open(await hush.state()).length;
  await hush.newTab(tabURL);
  await hush.waitFor("the marked tab", s => s.page?.url === tabURL && !s.page.loading);
  await visit(tabURL, "quillmark-tab.txt", s => s.sheet, name => hush.key(name));
  const tabbed = lines().slice(privately.length - 1);
  for (const line of [/ page loaded tabmark\.test: /, / alert on tabmark\.test$/, / page opened a pop-up window on tabmark\.test$/,
    / page closed itself at tabmark\.test$/, / download started from tabmark\.test$/, / download done: quillmark-tab\.txt$/]) {
    expect(tabbed.some(l => line.test(l))).toBe(true);
  }
  await hush.key("w", "cmd");
  await hush.waitFor("the marked tab closed", s => open(s).length === tabs);
});

test("the page menu's Open Link in Private Window opens the link in a private window", async () => {
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Jar empty");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  s = await hush.waitFor("the jar tab shown", s => s.page?.title === "Jar empty");
  const card = s.sidebar.card;
  await hush.call("debug.pageMenu", { pick: "Open Link in Private Window" });
  await hush.click(card.x + card.w / 2, card.y + card.h / 4, "right");
  s = await hush.waitFor("Third in a private window", s => little(s)?.private && little(s).url === fixtures.url("/third"));
  expect(s.pageMenu).toEqual({
    items: ["Open Link in New Tab", "Open Link in Split View", "Open Link in Private Window", "", "Save Link As…", "Copy Link Address", "", "Inspect"],
    picked: "Open Link in Private Window",
  });
  expect(s.little).toHaveLength(1);
  expect(open(s)).toHaveLength(2);
  expect(s.page.title).toBe("Jar empty");
});

// Scripts can't read :visited, so the fixture paints each link blue and a visited one red, read from a capture.
async function links(name: string, window?: "little") {
  const s = await hush.state();
  const shot = window ? await hush.little().capture(name) : await hush.capture(name);
  const [frame, width] = window ? [little(s).page, little(s).frame.w] : [s.panes[0].frame, s.window.frame.w];
  const k = readFileSync(shot).readUInt32BE(16) / width;
  const x = String(Math.round((frame.x + frame.w / 2) * k));
  const at = (y: number) => macprobe("row", shot, String(Math.round(y * k)), x, x).rgbs[0];
  const kind = ([r, g, b]: number[]) => r > 180 && g < 90 && b < 90 ? "visited" : b > 180 && r < 90 && g < 90 ? "unvisited" : `${r},${g},${b}`;
  return [kind(at(frame.y + frame.h / 4)), kind(at(frame.y + frame.h * 3 / 4))];
}

test("a link draws visited after the user's visit and through a relaunch, while private, task, removed and deleted visits leave it unvisited", async () => {
  const visits = fixtures.url("/visits"), second = fixtures.url("/second");
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window", s => s.little.length === 0);
  let s = await hush.state();
  const row = s.sidebar.rows.find((r: any) => r.title === "Second");
  await hush.click(row.frame.x + row.frame.w / 2, row.frame.y + row.frame.h / 2);
  await hush.waitFor("the Second tab shown", s => s.page?.title === "Second");
  await hush.open(visits);
  await hush.waitFor("the visits page", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-space")).toEqual(["visited", "unvisited"]);

  await newPrivate();
  await load(visits, "Visits");
  expect(await links("visits-private", "little")).toEqual(["unvisited", "unvisited"]);
  await load(fixtures.url("/third"), "Third");
  await load(visits, "Visits");
  expect(await links("visits-private-third", "little")).toEqual(["unvisited", "visited"]);
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window", s => s.little.length === 0);
  await newPrivate();
  await load(visits, "Visits");
  expect(await links("visits-private-again", "little")).toEqual(["unvisited", "unvisited"]);
  await hush.little().key("w", "cmd");
  await hush.waitFor("no private window", s => s.little.length === 0);

  const started = await hush.call("task.start", { name: "links", space: "general", allow: ["*"] });
  const task = await hush.pageFor(started.targetIDs[0]);
  await task.goto(fixtures.url("/third"));
  expect(await task.title()).toBe("Third");
  await hush.waitForPage("the user's visits page", () => hush.pages().some(p => p.url() === visits));
  await hush.pages().find(p => p.url() === visits)!.reload();
  await hush.waitFor("the visits page reloaded", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-task")).toEqual(["visited", "unvisited"]);
  expect(await hush.call("task.end", { name: "links" })).toEqual({ ended: "links" });

  const dir = hush.dir;
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("private", { dir });
  await hush.waitFor("the visits page after the relaunch", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-relaunch")).toEqual(["visited", "unvisited"]);

  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type(`${host}/sec`);
  const history = (r: any) => r?.kind === "history" && r.target.url === second;
  s = await hush.waitFor("the Second history row", s => s.commandBar.rows.some(history));
  for (let i = 0; i < 8 && !history(s.commandBar.rows[s.commandBar.selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(history(s.commandBar.rows[s.commandBar.selected])).toBe(true);
  await hush.key("x", "ctrl");
  await hush.flags();
  await hush.waitFor("the Second row removed", s => !s.commandBar.rows.some(history));
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  expect(await links("visits-removed")).toEqual(["unvisited", "unvisited"]);

  // Delete Browsing Data takes the last hour's links and keeps the link of a visit older than the range.
  expect(await hush.call("debug.visit", { space: "general", url: second, title: "Second", ago: 2 * 3600 })).toEqual({ added: true });
  await hush.open(fixtures.url("/third"));
  await hush.waitFor("the third page", s => s.page?.title === "Third" && !s.page.loading);
  await hush.open(visits);
  await hush.waitFor("the visits page again", s => s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-before-delete")).toEqual(["visited", "visited"]);
  await hush.key("delete", "cmd", "shift");
  await hush.waitFor("the delete dialog", s => s.ask?.title === "Delete Browsing Data" && s.ask.data.range === "Last Hour" && s.ask.data.history && s.ask.data.ready);
  await hush.key("delete", "cmd");
  await hush.waitFor("the last hour deleted", s => s.ask === null && s.toast.shown && s.toast.text.startsWith("Deleted the last hour"));
  const loads = fixtures.cacheControl("/visits").length;
  await hush.key("r", "cmd");
  await hush.waitFor("the visits page reloaded", s => fixtures.cacheControl("/visits").length > loads && s.page?.title === "Visits" && !s.page.loading);
  expect(await links("visits-deleted")).toEqual(["visited", "unvisited"]);
});
