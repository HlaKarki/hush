import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { cover, drawn, occlusionArgs, settled } from "../lib/frames";
import { lendShownToAct } from "../lib/lent";
import { Mcp } from "../lib/mcp";
import { ControlClient } from "../../agent/src/control";
import { pageScripts } from "../../agent/src/webkit/injected";
import { markerScripts } from "../lib/marker";
import { center, row } from "../lib/sidebar";

// S9 lend a tab: the user lends a tab with Cmd+Shift+L or its row menu, Claude reads it by its lent- name without
// task_start, acts on it only once the user allows it, and giving it back cuts every agent session on the tab. Claude also
// reads the user's tabs and history with no lend, and each read lands in tasks/reads.jsonl.
const fixtures = serveFixtures();
let hush: Hush;
let mcp: Mcp;
// What hush-agent's worlds held on the tab before its first lend, which giving it back must restore.
let before: any;

beforeAll(async () => {
  hush = await Hush.launch("lend", { cdp: false, args: [...occlusionArgs, "--hush-url", fixtures.url("/lend"), "--hush-sleep-after", "2",
    "--host-resolver-rules=MAP wrap.test 127.0.0.1, MAP pay.test 127.0.0.1"] });
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  await hush.waitFor("the lend page", s => lendTab(s)?.title === "clicks:0");
  await cover(hush, false);
});

afterAll(async () => {
  fixtures.stop();
  expect(await mcp.close()).toBe(0);
  expect(mcp.stderr).toBe("");
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const tabs = (s: any) => [...s.tabs.general.pinned, ...s.tabs.general.open];
const lendTab = (s: any) => tabs(s).find((t: any) => t.url.endsWith("/lend"));
const lendRow = (s: any) => row(s, lendTab(s).id) as any;
// The lend hangs Hush's network watch and its occlusion switch on the tab's own web view, so only the view can say they went.
const left = async () => hush.call("debug.agentLeft", { tab: lendTab(await hush.state()).id }) as Promise<any>;
// Two random tab ids almost never share 6 characters, so each short id is its id's first 6 here.
const short = (tab: any) => `[${tab.id.toLowerCase().replaceAll("-", "").slice(0, 6)}]`;
const secondTab = (s: any) => tabs(s).find((t: any) => t.title === "Second");
const logged = () => readFileSync(join(hush.dir, "tasks", "lent-1", "log.jsonl"), "utf8").trim().split("\n")
  .map(l => JSON.parse(l)).filter(e => /^(lent|actions|unlent)$/.test(e.event)).map(e => e.event + (e.reason ? ` ${e.reason}` : ""));
// The log keeps what Claude asked and how many rows came back, never the titles or URLs.
const reads = () => readFileSync(join(hush.dir, "tasks", "reads.jsonl"), "utf8").trim().split("\n").map(line => {
  expect(line).not.toContain("127.0.0.1");
  const { at, run, ...entry } = JSON.parse(line);
  expect(run).toBeNull();
  return entry;
});

// History matches a search by words, so a path's first word finds its row whatever its query holds.
const history = async (path: string) => (await hush.call("debug.history", { space: "general", search: /^\/([\w-]*)/.exec(path)![1] })) as any;
async function showLendTab() {
  await hush.click(...center(lendRow(await hush.state()).frame));
  await hush.waitFor("the lent tab on screen", s => s.page?.url?.endsWith("/lend") && !s.page.loading && lendTab(s).life === "alive");
}

test("Cmd+Shift+L lends the tab read-only, and the lend keeps it awake while it's hidden", async () => {
  before = await left();
  expect({ network: before.network, occlusion: before.occlusion }).toEqual({ network: false, occlusion: true });
  await hush.key("l", "cmd", "shift");
  const lent = await hush.waitFor("the lend", s => s.lends.length === 1);
  expect(lent.lends).toEqual([{ name: "lent-1", space: "general", tab: lendTab(lent).id, page: true, mode: "read", driver: null, drive: "reading", waiting: false, doing: null }]);
  expect(lendTab(lent).lent).toBe("read");
  expect(lendRow(lent)).toMatchObject({ lent: "Claude can read", lentTip: "Lent to Claude as lent-1" });
  expect(lent.toast).toMatchObject({ shown: true, text: "Lent to Claude as lent-1, read-only", action: null, button: null });
  await hush.capture("lent");
  const listed = (await mcp.tool("task_list", {})).text;
  expect(listed).toBe(`lent-1 (general) lent by the user, read-only\n  ${fixtures.url("/lend")} "clicks:0"`);

  // Nothing has attached yet, so only the lend keeps the hidden tab from sleeping.
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second on screen", s => s.page?.title === "Second");
  await Bun.sleep(3000);
  expect(lendTab(await hush.state()).life).toBe("alive");
  await showLendTab();
});

test("Claude reads the user's tabs and history with no lend, and each read lands in reads.jsonl", async () => {
  const s = await hush.state();
  const listed = await mcp.tool("tabs_list", {});
  expect(listed.isError).toBe(false);
  expect(listed.text).toBe([
    "General (shown Space)", "open:", `  ${short(lendTab(s))} ${fixtures.url("/lend")} "clicks:0" (shown, lent as lent-1, read-only)`,
    `  ${short(secondTab(s))} ${fixtures.url("/second")} "Second"`,
    "", "Campus", "  no tabs", "", "Office", "  no tabs", "", "Personal", "  no tabs",
  ].join("\n"));

  // A task's pages stay out of the Space's history: a load, a redirect, a pushState and a tab a link opens each leave no row.
  await mcp.tool("task_start", { name: "quiet", space: "general", allow: ["127.0.0.1"] });
  // Search Console's Continue steps back, pushes in its popstate and steps back again, which a deleted visit sent to about:blank.
  const went = await mcp.tool("execute", { task: "quiet", code: `
    await page.goto(${JSON.stringify(fixtures.url("/third"))});
    await page.evaluate(() => {
      const button = (id, click) => { const b = document.createElement("button"); b.id = id; b.textContent = id; b.onclick = click; document.body.append(b); };
      button("open", () => history.pushState({ dialog: 1 }, "", location.href));
      button("continue", () => {
        addEventListener("popstate", () => { history.pushState({ route: 1 }, "", location.href); setTimeout(() => history.go(-1), 200); }, { once: true });
        history.go(-1);
      });
    });
    await page.click("#open");
    await page.waitForTimeout(300);
    await page.click("#continue");
    await page.waitForTimeout(1200);
    const stepped = page.url();
    await page.goto(${JSON.stringify(fixtures.url("/redirect?to=/hello"))});
    await page.evaluate(() => history.pushState({}, "", "/pushed"));
    return { stepped, url: page.url() };` });
  expect(went.isError).toBe(false);
  expect(went.text).toContain(`"stepped":"${fixtures.url("/third")}"`);
  expect(went.text).toContain(`"url":"${fixtures.url("/pushed")}"`);
  const popped = await mcp.tool("execute", { task: "quiet",
    code: `await page.goto(${JSON.stringify(fixtures.url("/popup"))});
      const [opened] = await Promise.all([context.waitForEvent("page"), page.click("#open")]); await opened.waitForLoadState()` });
  expect(popped.text).toContain("page p2: Second");
  const renamed = await mcp.tool("execute", { task: "quiet", code: `await use("p1").goto(${JSON.stringify(fixtures.url("/lend"))});
    await use("p1").evaluate(() => { document.title = "Renamed by the agent"; }); await use("p1").waitForTimeout(300); return await use("p1").title()` });
  expect(renamed.text).toStartWith("value: Renamed by the agent\n");
  await mcp.tool("task_end", { task: "quiet" });
  const wait = Date.now();
  let rows = (await history("/")).rows;
  while (rows.length !== 2 && Date.now() - wait < 10000) { await Bun.sleep(100); rows = (await history("/")).rows; }
  expect(rows.map((r: any) => r.url).sort()).toEqual([fixtures.url("/lend"), fixtures.url("/second")]);

  const visit = (path: string, title: string) => `  \\d{4}-\\d\\d-\\d\\d \\d\\d:\\d\\d ${fixtures.url(path)} "${title}" \\(1 visit\\)`;
  const searched = await mcp.tool("history_search", { space: "general" });
  expect(searched.text).toMatch(new RegExp(`^General history, newest first:\n${visit("/second", "Second")}\n${visit("/lend", "clicks:0")}$`));
  expect((await mcp.tool("history_search", { space: "general", limit: 1, days: 1 })).text)
    .toMatch(new RegExp(`^General history, newest first:\n${visit("/second", "Second")}$`));
  expect((await mcp.tool("history_search", { space: "General", text: "second" })).text)
    .toMatch(new RegExp(`^General history, newest first:\n${visit("/second", "Second")}$`));
  expect((await mcp.tool("history_search", { space: "general", text: "nothing-like-this" })).text)
    .toBe(`no pages in General's history match "nothing-like-this"`);
  const nowhere = await mcp.tool("history_search", { space: "nowhere", text: "x" });
  expect(nowhere.isError).toBe(true);
  expect(nowhere.text).toBe("unknown_space: no Space nowhere, the Spaces are General, Campus, Office, Personal");
  expect(reads()).toEqual([
    { event: "tabs_list", space: null, rows: 2 },
    { event: "history_search", space: "general", text: "", days: null, rows: 2 },
    { event: "history_search", space: "general", text: "", days: 1, rows: 1 },
    { event: "history_search", space: "general", text: "second", days: null, rows: 1 },
    { event: "history_search", space: "general", text: "nothing-like-this", days: null, rows: 0 },
  ]);
});

test("Claude reads a lent tab by name, and every act, task_start, handoff and approve refuses", async () => {
  const snap = await mcp.tool("snapshot", { task: "lent-1" });
  expect(snap.isError).toBe(false);
  expect(snap.text).toContain('button "count"');
  // A read lend runs the agent's script in Hush's world only, so it adds no user script and no page world hook.
  const reading = await left();
  expect({ network: reading.network, occlusion: reading.occlusion }).toEqual({ network: true, occlusion: false });
  expect(reading.userScripts).toBe(before.userScripts);
  expect(reading.page.hooked).toBe("undefined");
  expect(reading.frames[0].hush).toBe("function");
  const shot = await mcp.tool("screenshot", { task: "lent-1" });
  expect(shot.text).toStartWith(join(hush.dir, "tasks", "lent-1", "shots", "1.png"));
  expect(shot.images.length).toBe(1);

  // Two agents can read one lent tab, and each one's calls find the script its own connection sent, or hear that it sent none.
  const other = await ControlClient.connect(join(hush.dir, "control.sock"));
  try {
    const [page] = (await other.call("task.pages", { name: "lent-1" })).targetIDs;
    const whose = { name: "lent-1", page, body: "return String(globalThis.__hush())" };
    await expect(other.call("wk.js", whose)).rejects.toMatchObject({ code: "not_prepared" });
    await other.call("wk.prepare", markerScripts("other"));
    expect(await other.call("wk.js", whose)).toBe("other");
  } finally {
    other.close();
  }
  expect((await mcp.tool("snapshot", { task: "lent-1" })).text).toContain('button "count"');

  const ran = await mcp.tool("execute", { task: "lent-1", code: "await page.click('#count')" });
  expect(ran.isError).toBe(true);
  expect(ran.text).toStartWith("read_only: the user lent lent-1 read-only, so only snapshot and screenshot work.");
  expect((await mcp.tool("task_start", { name: "lent-1", space: "general", allow: ["*"] })).text)
    .toStartWith("bad_name: lent- names belong to tabs the user lends");
  expect((await mcp.tool("handoff", { task: "lent-1", message: "Sign in." })).text).toStartWith("lent_tab: lent-1 is the user's own tab");
  const count = snap.text.match(/button "count" \[ref=(\w+)\]/)?.[1];
  expect(count).toBeDefined();
  expect((await mcp.tool("approve", { task: "lent-1", summary: "Count", ref: count!, wait_s: 5 })).text).toStartWith("lent_tab: lent-1 is the user's own tab");
  expect(lendTab(await hush.state()).title).toBe("clicks:0");
});

test("a dialog on the lent tab stays the user's, so Return answers it and Claude reads on", async () => {
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 4);
  const shown = await hush.waitFor("the alert sheet", s => s.sheet !== null, 5000);
  expect(shown.sheet).toMatchObject({ kind: "alert", message: "lent alert" });
  await hush.key("return");
  await hush.waitFor("the sheet gone", s => s.sheet === null);
  const snap = await mcp.tool("snapshot", { task: "lent-1" });
  expect(snap.text).not.toStartWith("dialog_open");
  expect(snap.isError).toBe(false);
});

test("Allow Claude to Act lets execute click, and Claude's right click and typing leave the user's page menu and focus alone", async () => {
  await hush.menu(...center(lendRow(await hush.state()).frame), "Allow Claude to Act");
  const acting = await hush.waitFor("actions on", s => s.lends[0]?.mode === "actions");
  expect(lendRow(acting).lent).toBe("Claude can act");
  expect(acting.toast.text).toBe("Claude can act on lent-1");
  // Claude's click takes CSS pixels times the page's zoom, so the click has to land on the button at a site zoom too.
  await hush.key("=", "cmd");
  await hush.waitFor("a zoomed site", s => s.page?.zoom > 1.001);
  const ran = await mcp.tool("execute", { task: "lent-1", code: "await page.click('#count'); return await page.evaluate(() => clicks)" });
  expect(ran.text).toStartWith("value: 1");
  await hush.waitFor("the click in the user's tab", s => lendTab(s).title === "clicks:1");
  await hush.key("0", "cmd");
  await hush.waitFor("the site back at 100%", s => s.page?.zoom === 1);
  expect((await mcp.tool("execute", { task: "lent-1", code: "await page.setViewportSize({ width: 390, height: 844 })" })).text)
    .toStartWith("lent_tab: lent-1 is the user's own tab, so its size is the user's to set");
  // A click of Claude's that saves a file lands it in the user's Downloads, and its result says so.
  const saved = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
      const a = document.createElement("a"); a.id = "save"; a.href = "/report.txt"; a.textContent = "save"; a.style.cssText = "position:fixed;left:0;bottom:0"; document.body.append(a); });
    await page.click("#save"); await page.evaluate(() => document.querySelector("#save").remove())` });
  expect(saved.text).toMatch(/downloaded \S+report\.txt from \S+\/report\.txt/);
  const heard = await mcp.tool("execute", { task: "lent-1", code: `const [r] = await Promise.all([page.waitForResponse(r => r.url().includes("/nothing?")),
    page.evaluate(() => fetch("/nothing?" + Date.now()).then(() => {}))]); return [r.status(), r.request().method(), r.request().resourceType()].join(" ")` });
  expect(heard.text).toStartWith("value: 404 GET fetch\n");

  // A page that keeps contextmenu for itself asks for no menu, so Claude's right click leaves a held-back ask owed,
  // and the user's own right click must still get its menu.
  const right = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
      window.menus = 0; document.addEventListener("contextmenu", e => { menus++; e.preventDefault(); }, { once: true }); });
    await page.click("#count", { button: "right" }); return await page.evaluate(() => menus)` });
  expect(right.text).toStartWith("value: 1\n");
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h * 0.75, "right");
  const own = await hush.waitFor("the user's own page menu", s => (s.pageMenu?.items ?? []).length > 0);
  expect(own.pageMenu.picked ?? null).toBeNull();
  expect(hush.log()).not.toContain("held back the page menu");
  expect(lendTab(own).title).toBe("clicks:1");

  // The user leaves the page for the address field while Claude is halfway through a field, and Claude types on, focuses and fills there.
  const begun = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
      const i = document.createElement("input"); i.id = "in"; i.style.cssText = "position:fixed;right:0;top:0;width:200px"; document.body.append(i);
      window.keys = []; i.addEventListener("keydown", e => keys.push(e.key)); });
    await page.click("#in"); await page.keyboard.press("w"); return await page.evaluate(() => [document.querySelector("#in").value, document.hasFocus()].join(" "))` });
  expect(begun.text).toStartWith("value: w true\n");
  await hush.key("l", "cmd");
  await hush.waitFor("the address field", s => s.responder.inAddress);
  const typed = await mcp.tool("execute", { task: "lent-1", code: `await page.keyboard.press("x"); await page.keyboard.insertText("yz"); await page.keyboard.press("Backspace");
    const pressed = await page.evaluate(() => document.querySelector("#in").value + " " + keys.join(","));
    await page.evaluate(() => { document.querySelector("#in").blur(); document.querySelector("#in").focus(); }); await page.keyboard.press("v");
    const focused = await page.inputValue("#in");
    await page.fill("#in", "typed by claude");
    return [pressed, focused, await page.inputValue("#in"), await page.evaluate(() => document.hasFocus())].join(" | ")` });
  // A page in the user's unfocused window reads no focus.
  expect(typed.text).toStartWith(`value: wxy w,x,Backspace | wxyv | typed by claude | false\n`);
  const after = await hush.state();
  expect(after.responder.inAddress).toBe(true);
  expect(after.addressSelection).not.toBeNull();
  await hush.key("escape");

  // A page keeps one hover point, so Claude's move and the user's pointer share it and the newest move wins.
  const hovered = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
      const style = document.createElement("style"); style.id = "hs";
      style.textContent = "#menu{position:fixed;left:0;bottom:0;width:200px;height:80px} #menu .items{display:none} #menu:hover .items{display:block}";
      const menu = document.createElement("div"); menu.id = "menu"; menu.innerHTML = "Menu <div class=items><button id=item>Item</button></div>";
      menu.querySelector("#item").onclick = e => window.picked = e.isTrusted; document.head.append(style); document.body.append(menu); });
    await page.hover("#menu"); await page.locator("#item").click({ timeout: 3000 });
    return await page.evaluate(() => [window.picked, document.querySelector("#menu").matches(":hover")].join(" "))` });
  expect(hovered.text).toStartWith("value: true true\n");
  await hush.call("debug.pointer", { x: 300, y: 10 });
  const taken = await mcp.tool("execute", { task: "lent-1", code: `const out = [await page.evaluate(() => document.querySelector("#menu").matches(":hover")), await page.locator("#item").isVisible()];
    await page.evaluate(() => { document.querySelector("#menu").remove(); document.querySelector("#hs").remove(); }); return out.join(" ")` });
  expect(taken.text).toStartWith("value: false false\n");

  // Playwright tells a page it drives that the Mac prefers light, so this checks the lent page still follows the Mac.
  await hush.call("debug.appearance", { name: "dark" });
  const dark = await mcp.tool("execute", { task: "lent-1", code: "await page.waitForFunction(() => matchMedia('(prefers-color-scheme: dark)').matches, null, { timeout: 5000 }); return true" });
  expect(dark.text).toStartWith("value: true");
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
});

// WebKit hands a key the page leaves alone back to the app, where the user's own key would run a menu item or an extension's shortcut.
test("Claude's shortcuts stay in the page: Cmd+A selects there, a copy or undo the page doesn't claim says so, and one the page leaves alone runs nothing of the user's", async () => {
  const folder = join(hush.dir, "keys-extension");
  mkdirSync(folder);
  writeFileSync(join(folder, "manifest.json"), JSON.stringify({ manifest_version: 3, name: "Hush Keys", version: "1.0",
    action: { default_popup: "popup.html" }, commands: { _execute_action: { suggested_key: { default: "Ctrl+Shift+Y" } } } }));
  writeFileSync(join(folder, "popup.html"), "<!doctype html><title>Keys Popup</title>");
  const { id } = await hush.call("debug.extension", { path: folder });
  await hush.waitFor("its button", s => s.extensions.actions.some((a: any) => a.id === id));
  await hush.call("debug.clipboard", { text: "the user's" });

  const ran = await mcp.tool("execute", { task: "lent-1", code: `const press = combo => page.keyboard.press(combo).then(() => "ran", error => error.message.split(".")[0]);
    await page.fill("#in", "old"); await page.evaluate(() => { keys.length = 0; });
    const out = [await press("Meta+Shift+a")]; await page.keyboard.insertText("er"); out.push(await page.inputValue("#in"));
    out.push(await press("Meta+a")); await page.keyboard.insertText("new"); out.push(await page.inputValue("#in"));
    out.push(await press("Meta+a"), await press("Meta+c"), await press("Meta+z"), await press("Meta+Shift+c"));
    await page.evaluate(() => document.querySelector("#in").addEventListener("keydown", e => { if (e.key === "z") e.preventDefault(); }));
    out.push(await press("Meta+Z")); await page.fill("#in", "").catch(error => out.push(error.message)); out.push("[" + await page.inputValue("#in") + "]");
    out.push(await press("Meta+Shift+y"), await page.evaluate(() => keys.join("")));
    // WebKit calls no listener in a frame that may run no scripts, so the driver never hears a key there.
    await page.evaluate(() => new Promise(done => { const f = document.createElement("iframe"); f.id = "mute"; f.sandbox = "allow-same-origin";
      f.srcdoc = "<textarea></textarea>"; f.onload = () => done(); document.body.append(f); }));
    await page.frameLocator("#mute").locator("textarea").focus(); out.push(await press("Meta+c"));
    await page.evaluate(() => document.querySelector("#mute").remove());
    return out.join(" | ")` });
  // An extension's run reaches the window after the page heard the key, so a check that nothing ran waits past that.
  await Bun.sleep(1200);
  const after = await hush.state();
  const unclaimed = (key: string) => `The page didn't claim ${key}, and Hush runs no copy, cut, paste or undo for an agent`;
  expect({ said: ran.text.split("\n")[0]!.split(" | "), popup: after.extensions.popup?.title ?? null, clipboard: after.clipboard }).toEqual({
    said: ["value: ran", "older", "ran", "new", "ran", unclaimed("Meta+c"), unclaimed("Meta+z"), unclaimed("Meta+Shift+c"), "ran", "[]", "ran", "AaaczCzY", unclaimed("Meta+c")],
    popup: null, clipboard: "the user's" });
});

test("a lent tab Claude can act in opens no file for an agent, and passes no action on to the user's window", async () => {
  await hush.call("wk.prepare", pageScripts());
  const [page] = (await hush.call("task.pages", { name: "lent-1" })).targetIDs;
  await expect(hush.call("wk.load", { name: "lent-1", page, url: "file:///etc/hosts" })).rejects.toMatchObject({ code: "bad_url" });
  await expect(hush.call("wk.input", { name: "lent-1", page, kind: "selector", selector: "performClose:" })).rejects.toMatchObject({ code: "bad_args" });
  expect(lendTab(await hush.state()).title).toStartWith("clicks:");
});

test("an upload button on the lent tab opens the open panel for the user's own click or shortcut, and nothing for Claude's click or key", async () => {
  const opens = (s: any) => s.savePanels.filter((p: any) => p.kind === "open").length;
  const start = opens(await hush.state());
  // A page hears no change when the same file is picked again, so each pick gets its own.
  const files = ["mine.txt", "second.txt"].map(name => join(hush.dir, name));
  for (const file of files) writeFileSync(file, "mine\n");
  await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
      const i = document.createElement("input"); i.type = "file"; i.addEventListener("change", () => { document.title = "picked " + i.files[0].name; });
      const b = document.createElement("button"); b.id = "upload"; b.textContent = "upload"; b.style.cssText = "position:fixed;left:0;top:0;width:100%;height:50%";
      b.onclick = () => i.click(); document.body.append(b); window.uploads = new AbortController();
      addEventListener("keydown", e => { if (e.metaKey && e.key === "u") { e.preventDefault(); i.click(); } }, { signal: uploads.signal }); })` });
  const { x, y, w, h } = (await hush.state()).sidebar.card;
  try {
    // The user's own click is still fresh at each of Claude's, so it must not count as the press behind them.
    for (const [index, act] of ["page.click('#upload')", "page.focus('#upload').then(() => page.keyboard.press('Enter'))"].entries()) {
      await hush.click(x + w / 2, y + h * 0.75);
      await hush.waitFor("the user's click", s => lendTab(s).title === `clicks:${index + 2}`);
      expect((await mcp.tool("execute", { task: "lent-1", code: `await ${act}; await page.waitForTimeout(300)` })).isError).toBe(false);
      expect(opens(await hush.state())).toBe(start);
    }
    await hush.call("debug.openPanel", { paths: [files[0]] });
    await hush.key("u", "cmd");
    await hush.waitFor("the file the user's shortcut picked", s => lendTab(s).title === "picked mine.txt");
    await hush.call("debug.openPanel", { paths: [files[1]] });
    await hush.click(x + w / 2, y + h / 4);
    await hush.waitFor("the file the user's click picked", s => lendTab(s).title === "picked second.txt");
    expect(opens(await hush.state())).toBe(start + 2);
  } finally {
    await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => { uploads.abort(); document.querySelector("#upload").remove(); clicks = 1; document.title = "clicks:1"; })` });
  }
});

// Chromium asks for a page's menu only once the page has handled the press, so a page slow over its mousedown asks late.
test("Claude's right click on a lent page that takes 3.2 s over its mousedown still opens no page menu", async () => {
  const unarmed = "Nothing by this name";
  const menus = () => hush.log().split(`the page menu has no ${unarmed}`).length - 1;
  const helds = () => hush.log().split("held back the page menu").length - 1;
  const held = helds(), shown = menus();
  await hush.call("debug.pageMenu", { pick: unarmed });
  try {
    const clicked = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => {
        const d = document.createElement("div"); d.id = "slow"; d.style.cssText = "position:fixed;left:300px;top:200px;width:100px;height:100px";
        d.addEventListener("mousedown", () => { const end = Date.now() + 3200; while (Date.now() < end); }, { once: true });
        d.addEventListener("contextmenu", () => { d.dataset.menu = "asked"; }); document.body.append(d); });
      await page.click("#slow", { button: "right" }); await page.waitForTimeout(300);
      return await page.locator("#slow").getAttribute("data-menu")` });
    expect(clicked.text).toStartWith("value: asked\n");
    await hush.waitFor("Claude's held-back menu", () => helds() === held + 1);
    expect(menus()).toBe(shown);
  } finally {
    await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => document.querySelector("#slow")?.remove())` });
  }
});

// A frame's content starts where its iframe's box does, so a press in a nested frame of the user's tab lands only if every frame's place adds up.
test("Claude's right click and drag land in a third site's frame inside another's on the lent tab, and the right click opens no page menu", async () => {
  const frame = 'page.frameLocator("#nest").frameLocator("#f")';
  const unarmed = "Nothing by this name";
  // An armed pick logs its miss on the next page menu that shows, so the count says how many menus showed.
  const menus = () => hush.log().split(`the page menu has no ${unarmed}`).length - 1;
  const helds = () => hush.log().split("held back the page menu").length - 1;
  const held = helds();
  await hush.call("debug.pageMenu", { pick: unarmed });
  // The frame covers the lent page's own buttons, so it goes whatever this test finds.
  try {
    const clicked = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(src => new Promise(done => {
        const f = document.createElement("iframe"); f.id = "nest"; f.src = src; f.onload = () => done();
        f.style.cssText = "position:fixed;left:40px;top:60px;width:600px;height:400px;border:0"; document.body.append(f); }), ${JSON.stringify(fixtures.url("/nest?pay.test").replace("127.0.0.1", "wrap.test"))});
      await ${frame}.locator("#pad").click({ button: "right" }); await page.waitForTimeout(300);
      return await ${frame}.locator("#pad").evaluate(() => [location.host.split(":")[0], ...log.pad].join(", "))` });
    expect(clicked.text).toStartWith("value: pay.test, mousedown true 2, contextmenu true 2, mouseup true 2\n");
    await hush.waitFor("Claude's held-back menu", () => helds() === held + 1);
    expect(menus()).toBe(0);
    const dragged = await mcp.tool("execute", { task: "lent-1", code: `await ${frame}.locator("#knob").dragTo(${frame}.locator("#stop"));
      return await ${frame}.locator("#knob").evaluate(() => log.knob)` });
    expect(dragged.text).toStartWith("value: 300\n");
    // A Control click is the Mac's other way to ask for a menu, and it comes as the left button.
    const control = await mcp.tool("execute", { task: "lent-1", code: `await ${frame}.locator("#pad").evaluate(() => { log.pad.length = 0; });
      await ${frame}.locator("#pad").click({ modifiers: ["Control"] }); await page.waitForTimeout(300);
      return await ${frame}.locator("#pad").evaluate(() => log.pad.join(", "))` });
    expect(control.text).toStartWith("value: mousedown true 0, contextmenu true 0, mouseup true 0\n");
    await hush.waitFor("Claude's second held-back menu", () => helds() === held + 2);
    expect(menus()).toBe(0);

    // The user's own right click right after still gets the page's menu.
    const card = (await hush.state()).sidebar.card;
    await hush.click(card.x + 20, card.y + 20, "right");
    await hush.waitFor("the user's own page menu", () => menus() === 1);
    expect(helds()).toBe(held + 2);
    expect(lendTab(await hush.state()).title).toBe("clicks:1");
  } finally {
    await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => document.querySelector("#nest")?.remove())` });
  }
});

// The driver waits up to 2 s to hear that a press landed and logs the ones it never heard, which are those it listens for in the wrong frame.
const unheard = () => readFileSync(join(hush.dir, "tasks", "lent-1", "log.jsonl"), "utf8").trim().split("\n")
  .map(line => JSON.parse(line)).filter(e => e.event === "unheard").map(e => e.input);
test.each(["another site's frame", "a frame its page writes"])("Claude's raw clicks, keys, drags and Tab into %s on the lent tab are heard as soon as they land", async kind => {
  const site = kind.startsWith("another") ? fixtures.url("/editor").replace("127.0.0.1", "pay.test") : null;
  // An editor that writes its own frame takes every listener off it, the driver's from an earlier read too.
  const write = `await page.frameLocator("#editor").locator("body").count();
      await page.evaluate(async () => { const html = await (await fetch("/editor")).text(), d = document.querySelector("#editor").contentDocument; d.open(); d.write(html); d.close(); });`;
  const before = unheard().length;
  try {
    const ran = await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(src => new Promise(done => {
        const f = document.createElement("iframe"); f.id = "editor"; f.src = src; f.onload = () => done();
        f.style.cssText = "position:fixed;left:40px;top:60px;width:300px;height:100px;border:0"; document.body.append(f); }), ${JSON.stringify(site ?? "about:blank")});
      ${site ? "" : write}
      const missed = [], step = (name, act) => act().catch(error => missed.push(name + ": " + error.message));
      await step("click", () => page.mouse.click(190, 110));
      await step("type", () => page.keyboard.type("hi"));
      await step("Cmd+Z", () => page.keyboard.press("Meta+z"));
      await step("drag", async () => { await page.mouse.move(60, 80); await page.mouse.down(); await page.mouse.move(120, 80, { steps: 4 }); await page.mouse.up(); });
      await step("right click", () => page.mouse.click(190, 110, { button: "right" }));
      const text = page.frameLocator("#editor").locator("#t");
      const out = [await text.inputValue(), await text.evaluate(() => log.join(", "))];
      // The frame can hear Tab in the millisecond it was sent, which 1 in 12 did on a calm Mac, so one Tab wouldn't show a miss.
      await step("Tab", async () => { for (let i = 0; i < 20; i++) { await page.focus("#in"); await page.keyboard.press("Tab"); } });
      await step("Cmd+A", () => page.keyboard.press("Meta+a")); await step("type after Tab", () => page.keyboard.type("ab"));
      return JSON.stringify([...out, await text.inputValue(), missed])` });
    expect(ran.isError).toBe(false);
    expect(JSON.parse(ran.text.split("\n")[0]!.replace(/^value: /, ""))).toEqual(["undone",
      "mousedown 0, mouseup 0, mousedown 0, mouseup 0, mousedown 2, contextmenu 2, mouseup 2", "ab", []]);
    expect(unheard().slice(before)).toEqual([]);
  } finally {
    await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(() => document.querySelector("#editor")?.remove())` });
  }
});

test("a hidden lent tab still takes Claude's click, hover and fill, and the user's key back to it hands the page focus", async () => {
  await hush.click(...center(row(await hush.state(), secondTab(await hush.state()).id).frame));
  await hush.waitFor("Second on screen", s => s.page?.title === "Second");
  const probe = await mcp.tool("execute", { task: "lent-1", code: `
    const out = { visibility: await page.evaluate(() => document.visibilityState), focus: await page.evaluate(() => document.hasFocus()) };
    await page.click('#count'); out.clicks = await page.evaluate(() => clicks);
    await page.evaluate(() => {
      const b = document.createElement("button"); b.id = "h"; b.textContent = "Menu"; b.style.cssText = "position:fixed;left:0;bottom:0;width:200px;height:80px";
      b.onmouseenter = e => b.dataset.hovered = String(e.isTrusted); document.body.append(b); });
    out.hover = await page.hover("#h", { timeout: 3000 }).then(() => page.waitForFunction(() => document.querySelector("#h").dataset.hovered, null, { timeout: 3000 }))
      .then(() => page.evaluate(() => document.querySelector("#h").dataset.hovered), e => "failed: " + e.message.split("\\n")[0]);
    out.fill = await page.fill("#in", "hidden fill", { timeout: 3000 }).then(() => page.inputValue("#in"), e => "failed: " + e.message.split("\\n")[0]);
    out.focusAfter = await page.evaluate(() => document.hasFocus());
    out.active = await page.evaluate(() => document.activeElement?.id ?? null);
    return JSON.stringify(out)` });
  expect(probe.isError).toBe(false);
  expect(JSON.parse(probe.text.split("\n")[0]!.replace(/^value: /, ""))).toEqual({
    visibility: "hidden", focus: false, clicks: 2, hover: "true", fill: "hidden fill", focusAfter: false, active: "in" });
  const s = await hush.state();
  expect(s.page.title).toBe("Second");
  expect(lendTab(s).title).toBe("clicks:2");

  // The user steps back to the lent tab with a key while one of Claude's calls still runs, and the page still takes the focus.
  const slow = mcp.tool("execute", { task: "lent-1", code: "await page.evaluate(() => new Promise(done => setTimeout(done, 1500))); return 'slow'" });
  await Bun.sleep(400);
  await hush.key("up", "cmd", "opt");
  await hush.waitFor("the lent tab on screen", s => s.page?.url?.endsWith("/lend") && !s.page.loading);
  expect((await hush.state()).responder.inPage).toBe(true);
  expect((await slow).isError).toBe(false);
});

test("an alert Claude's click opens on the lent tab is the user's to answer, and Claude reads on once the user does", async () => {
  const opened = mcp.tool("execute", { task: "lent-1", code: "await page.click('#alert', { noWaitAfter: true }); return 'clicked'" });
  const shown = await hush.waitFor("the alert in the user's window", s => s.sheet !== null, 5000);
  expect(shown.sheet).toMatchObject({ kind: "alert", message: "lent alert" });
  expect((await opened).text).toStartWith("value: clicked\n");
  const held = await mcp.tool("snapshot", { task: "lent-1" });
  expect(held.isError).toBe(true);
  expect(held.text).toStartWith("lent_dialog: the user has a dialog open on this tab");
  await hush.key("return");
  await hush.waitFor("the sheet gone", s => s.sheet === null);
  expect((await opened).text).toStartWith("value: clicked\n");
  const snap = await mcp.tool("snapshot", { task: "lent-1" });
  expect(snap.isError).toBe(false);
  expect(lendTab(await hush.state()).title).toBe("clicks:2");

  // Text typed in a field keeps a tab awake, so Claude reloads the page to let the given-back tab sleep.
  expect((await mcp.tool("execute", { task: "lent-1", code: "await page.reload()" })).isError).toBe(false);
  await hush.waitFor("the lent tab reloaded", s => lendTab(s).title === "clicks:0" && !s.page.loading);
});

// The page is the user's, so its Leave this page? goes to the user's window and Claude's load waits on the user's answer.
test("Claude's load to another site from a lent page that asks before it leaves waits on the user's Stay or Leave", async () => {
  const unload = fixtures.url("/beforeunload");
  const away = fixtures.url("/third").replace("127.0.0.1", "pay.test");
  const leave = `return await page.goto(${JSON.stringify(away)}).then(() => "left", e => /ERR_ABORTED/.test(e.message) ? "stayed" : e.message.split("\\n")[0])`;
  try {
    // A click before the page's first paint can go missing, and the page then never arms its Leave this page?.
    const armed = await mcp.tool("execute", { task: "lent-1",
      code: `await page.goto(${JSON.stringify(unload)}); await page.waitForFunction(() => document.title === "Unload ready"); await page.click("p"); return await page.title()` });
    expect(armed.text).toStartWith("value: Unload armed\n");
    const staying = mcp.tool("execute", { task: "lent-1", code: leave });
    let { sheet } = await hush.waitFor("Leave this page? in the user's window", s => s.sheet !== null, 5000);
    expect(sheet.kind).toBe("beforeUnload");
    await hush.key("escape");
    const stayed = (await staying).text;
    expect(stayed).toStartWith("value: stayed\n");
    expect(stayed).toContain(`: Unload armed\nurl: ${unload}\n`);
    await hush.waitFor("the lent page kept", s => s.sheet === null && s.page?.url === unload && s.page.title === "Unload armed" && !s.page.loading);

    const leaving = mcp.tool("execute", { task: "lent-1", code: leave });
    ({ sheet } = await hush.waitFor("Leave this page? again", s => s.sheet !== null, 5000));
    expect(sheet.kind).toBe("beforeUnload");
    await hush.key("return");
    const gone = (await leaving).text;
    expect(gone).toStartWith("value: left\n");
    expect(gone).toContain(`: Third\nurl: ${away}\n`);
    expect(lendTab(await hush.state())).toBeUndefined();
  } finally {
    // A red above can leave the sheet up or the tab away from /lend, which every later lend test finds the tab by.
    if ((await hush.state()).sheet) await hush.key("return");
    await mcp.tool("execute", { task: "lent-1", code: `await page.goto(${JSON.stringify(fixtures.url("/lend"))})` });
    await hush.waitFor("the lent tab back on its page", s => lendTab(s)?.title === "clicks:0" && !s.page.loading);
  }
});

test("Stop Lending gives the tab back with nothing of hush-agent left in it, and cuts every agent session on it", async () => {
  // A selector on the document never finds a frame in a shadow root, though Claude can read and press in one.
  const deep = fixtures.url("/second");
  expect((await mcp.tool("execute", { task: "lent-1", code: `await page.evaluate(src => new Promise(done => {
      const host = document.createElement("div"), f = document.createElement("iframe"); f.src = src; f.onload = () => done();
      document.body.append(host); host.attachShadow({ mode: "open" }).append(f); }), ${JSON.stringify(deep)});
    return await page.frameLocator("iframe").locator("body").count()` })).text).toStartWith("value: 1\n");
  // WebKit stops drawing the user's pages in a covered window, and a lent tab keeps drawing under Claude until the user takes it back.
  await cover(hush, true);
  const held = await drawn(hush, { tab: lendTab(await hush.state()).id });
  expect(held.visibility).toBe("visible");
  expect(held.frames).toBeGreaterThan(5);
  // A script can wait for what the user does next in the tab, so giving it back has to end the script's call too.
  const reader = await ControlClient.connect(join(hush.dir, "control.sock"));
  await reader.call("wk.prepare", markerScripts("reader"));
  const [page] = (await reader.call("task.pages", { name: "lent-1" })).targetIDs;
  const reading = reader.call("wk.js", { name: "lent-1", page, body: `return await new Promise(r => addEventListener("mousemove", e => r("the user's pointer at " + e.clientX), true))` })
    .catch(e => `${e.code}: ${e.reason}`);
  await reader.call("task.pages", { name: "lent-1" });
  await hush.menu(...center(lendRow(await hush.state()).frame), "Stop Lending");
  const back = await hush.waitFor("the lend gone", s => s.lends.length === 0);
  await hush.call("debug.eval", { tab: lendTab(back).id, js: `dispatchEvent(new MouseEvent("mousemove", { clientX: 7 }))` });
  expect(await reading).toBe("unknown_task: lent-1's tab closed or went back to the user before this call ended");
  reader.close();
  expect(lendTab(back).lent).toBeNull();
  expect(lendRow(back).lent).toBeNull();
  expect(back.toast.text).toBe("Stopped lending lent-1");
  // The release runs after the lend leaves the list, so the rig, the watch and the switch go a moment later.
  let given = await left();
  for (const end = Date.now() + 5000; (given.network || given.frames.some((f: any) => f.hush !== "undefined")) && Date.now() < end;) {
    await Bun.sleep(100);
    given = await left();
  }
  expect(given).toMatchObject({ rig: false, navigation: false, network: false, occlusion: true, userScripts: before.userScripts, policy: before.policy,
    stage: { unstage: "undefined", approved: "undefined" }, page: { hooked: "undefined", console: "undefined", marked: 0 } });
  expect(given.frames.map((f: any) => f.url)).toContain(deep);
  for (const frame of given.frames) {
    expect(frame).toMatchObject({ hush: "undefined", input: "undefined", listen: "undefined", off: "undefined", handler: "undefined", approved: "undefined",
      nativeListen: true, nativeObserver: true });
  }
  await settled(hush, { tab: lendTab(back).id }, "hidden");
  expect(await drawn(hush, { tab: lendTab(back).id })).toEqual({ frames: 0, visibility: "hidden" });
  await cover(hush, false);

  // A tab with any agent session on it can't sleep, so sleeping before Claude calls again shows the cut reached every one.
  const second = secondTab(await hush.state());
  await hush.click(...center(row(await hush.state(), second.id).frame));
  await hush.waitFor("the given-back tab asleep", s => lendTab(s).life === "discarded", 8000);
  expect((await mcp.tool("snapshot", { task: "lent-1" })).text)
    .toStartWith("unknown_task: no tab is lent as lent-1, the user lends one with Cmd+Shift+L");
});

test("a lend ends when Claude calls task_end or the user closes the tab", async () => {
  await showLendTab();
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the second lend", s => s.lends[0]?.name === "lent-1");
  const again = await mcp.tool("snapshot", { task: "lent-1" });
  expect(again.text).toContain('button "count"');

  // A favorite has no row, so its tile carries the lend badge.
  const id = lendTab(await hush.state()).id;
  await hush.menu(...center(lendRow(await hush.state()).frame), "Add to Favorites");
  const tiled = await hush.waitFor("the lent favorite", s => s.sidebar.favorites[0]?.id === id);
  expect(tiled.sidebar.favorites[0]).toMatchObject({ lent: "Claude can read", lentTip: "Lent to Claude as lent-1", audio: null, audioButton: null });
  await hush.capture("lent-favorite");
  const s = await hush.state();
  expect((await mcp.tool("tabs_list", { space: "general" })).text).toBe([
    "General (shown Space)", "favorites:", `  ${short({ id })} ${fixtures.url("/lend")} "clicks:0" (shown, lent as lent-1, read-only)`,
    "open:", `  ${short(secondTab(s))} ${fixtures.url("/second")} "Second"`,
  ].join("\n"));
  expect(reads().at(-1)).toEqual({ event: "tabs_list", space: "general", rows: 2 });
  await hush.menu(...center(tiled.sidebar.favorites[0].frame), "Remove from Favorites");
  await hush.waitFor("the lent tab pinned", s => s.sidebar.favorites.length === 0 && s.tabs.general.pinned[0]?.id === id);
  await hush.menu(...center(lendRow(await hush.state()).frame), "Unpin Tab");
  await hush.waitFor("the lent tab open again", s => s.tabs.general.open.some((t: any) => t.id === id));

  expect((await mcp.tool("task_end", { task: "lent-1" })).text).toBe("gave lent-1 back to the user, the tab stays open");
  const given = await hush.waitFor("the lend given back", s => s.lends.length === 0);
  expect(given.toast.text).toBe("Claude gave back lent-1");
  expect(lendTab(given)).toBeDefined();

  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the third lend", s => s.lends.length === 1);
  // The script's own requests hold the page while it goes in, so the user takes the tab back before the call's body can start.
  const reader = await ControlClient.connect(join(hush.dir, "control.sock"));
  const { script, hook } = markerScripts("held");
  await reader.call("wk.prepare", { hook, script: `${script}; for (const path of ["/said?held-script", "/later"]) {
    const ask = new XMLHttpRequest(); ask.open("GET", path, false); ask.send(); }` });
  const [page] = (await reader.call("task.pages", { name: "lent-1" })).targetIDs;
  const late = reader.call("wk.js", { name: "lent-1", page, body: `document.body.dataset.late = "ran"` }).catch(e => e.code);
  await hush.waitFor("the script held on its way in", () => fixtures.said().includes("held-script"));
  await hush.menu(...center(lendRow(await hush.state()).frame), "Stop Lending");
  const back = await hush.waitFor("the third lend gone", s => s.lends.length === 0);
  fixtures.letLater();
  expect(await late).toBe("unknown_task");
  expect(await hush.call("debug.eval", { tab: lendTab(back).id, js: `return document.body.dataset.late ?? "untouched"` })).toEqual({ value: "untouched" });
  reader.close();

  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the fourth lend", s => s.lends.length === 1);
  await hush.key("w", "cmd");
  await hush.waitFor("the lent tab closed", s => s.lends.length === 0 && !lendTab(s));
  expect(logged()).toEqual(["lent", "actions", "unlent user", "lent", "unlent agent", "lent", "unlent user", "lent", "unlent closed"]);
});

// WebKit's public script calls run as a click in the page, so Hush's own reads of a lent tab, the sweep that gives it back and
// its leftovers read go without one. hush-agent's snapshot runs as a click, so this lend takes no snapshot.
test("a tab lent, read through Hush's own verbs and given back keeps no activation from them", async () => {
  // A form's name also stands in for a global nobody set, as __hushOff is until hush-agent's script runs.
  const path = "/activation?named=querySelectorAll,__hushOff";
  await hush.newTab(fixtures.url(path));
  const title = (s: any) => s.page?.url?.endsWith(path) ? s.page.title : "";
  const polls = (s: any) => Number(title(s).split(" ").at(-1));
  await hush.waitFor("the page polling", s => /^Idle [1-9]/.test(title(s)));
  await hush.key("l", "cmd", "shift");
  const lent = (await hush.waitFor("the lend", s => s.lends.length === 1)).lends[0].name;
  await hush.call("wk.prepare", pageScripts());
  const [page] = (await hush.call("task.pages", { name: lent })).targetIDs;
  // The first read finds the lent tab's document without hush-agent's script, so it puts the script in first.
  expect(await hush.call("wk.frames", { name: lent, page })).toMatchObject([{ main: false }]);
  await hush.call("wk.fields", { name: lent, page });
  const before = polls(await hush.state());
  expect(title(await hush.waitFor("three polls past the reads", s => polls(s) >= before + 3))).toStartWith("Idle ");
  await hush.key("l", "cmd", "shift");
  const back = await hush.waitFor("the lend gone", s => s.lends.length === 0);
  const tab = back.tabs.general.open.find((t: any) => t.url.endsWith(path)).id;
  // The release runs after the lend leaves the list, and its sweep reads each frame a few ms after the rig goes.
  for (const end = Date.now() + 5000; (await hush.call("debug.agentLeft", { tab }) as any).rig && Date.now() < end;) await Bun.sleep(50);
  const after = polls(await hush.state());
  const read = await hush.waitFor("three polls past the sweep", s => polls(s) >= after + 3);
  expect(title(read)).toStartWith("Idle ");
  await hush.key("w", "cmd");
});

// The page is up before the lend, so its element already answers to __hush when hush-agent's script gets there.
test("Claude reads and clicks a lent page that has an element named __hush", async () => {
  const site = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response(
    `<!doctype html><title>Taken</title><p id="__hush">words</p><button onclick="document.title = 'Pressed'">Press</button>`, { headers: { "content-type": "text/html" } }) });
  try {
    await hush.newTab(site.url.href);
    const shown = await hush.waitFor("the page", s => s.page?.url === site.url.href && s.page.title === "Taken" && !s.page.loading);
    const tab = shown.tabs.general.open.find((t: any) => t.url === site.url.href).id;
    await hush.key("l", "cmd", "shift");
    const lent = (await hush.waitFor("the lend", s => s.lends.length === 1)).lends[0].name;
    const read = await mcp.tool("snapshot", { task: lent });
    expect(read.isError).toBe(false);
    expect(read.text).toContain("words");
    await hush.menu(...center((row(await hush.state(), tab) as any).frame), "Allow Claude to Act");
    await hush.waitFor("acting allowed", s => s.lends[0]?.mode === "actions");
    const ref = /button "Press" \[ref=(\w+)\]/.exec(read.text)?.[1];
    const clicked = await mcp.tool("execute", { task: lent, code: `await ref(${JSON.stringify(ref)}).click(); return await page.title()` });
    expect(clicked.text).toStartWith("value: Pressed\n");
    await hush.key("l", "cmd", "shift");
    await hush.waitFor("the lend gone", s => s.lends.length === 0);
    await hush.key("w", "cmd");
  } finally {
    site.stop(true);
  }
});

// Every button on this site tells the top page it was clicked, so a click that lands on the wrong one shows.
const button = (label: string) => `<button onclick="top.clicked.push(this.textContent)">${label}</button>`;
async function onLentSite(pages: Record<string, string>, test: (lent: string, url: string) => Promise<void>) {
  const site = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: req => {
    const { pathname, search } = new URL(req.url);
    return new Response(`<!doctype html><script>if (top === window) window.clicked = []</script>${pages[pathname] ?? button(decodeURIComponent(search.slice(1)))}`, { headers: { "content-type": "text/html" } });
  } });
  try {
    await hush.newTab(site.url.href);
    await hush.waitFor("the page", s => s.page?.url === site.url.href && s.page.title === "Shown" && !s.page.loading);
    await test(await lendShownToAct(hush), site.url.href);
    await hush.key("l", "cmd", "shift");
    await hush.waitFor("the lend gone", s => s.lends.length === 0);
    await hush.key("w", "cmd");
  } finally {
    site.stop(true);
  }
}
const valueOf = (ran: { text: string }) => JSON.parse(ran.text.split("\n")[0]!.slice("value: ".length));

// Both agents start on the page anew: one's connection ends as soon as it is idle, and the other never saw the page before.
test.each(["the same agent back from an idle stop", "a second agent"])("once the user's click swaps a lent page's frames, a ref from before clicks nothing and %s clicks the button its new snapshot shows", async who => {
  const reader = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_IDLE_MS: "1" });
  const second = who === "a second agent" ? await Mcp.start(join(hush.dir, "control.sock")) : reader;
  try {
    await onLentSite({ "/": `<title>Shown</title><style>body{margin:0;height:100vh}</style><iframe src="/frame?Ad"></iframe><iframe src="/frame?Keep draft"></iframe><script>onclick = () => {
        const frame = document.createElement("iframe"); frame.src = "/frame?Delete all"; frame.onload = () => { document.title = "Swapped"; };
        document.querySelector("iframe").remove(); document.body.append(frame); }</script>` }, async lent => {
      const old = (await reader.tool("snapshot", { task: lent })).text.match(/button "Keep draft" \[ref=(\w+)\]/)![1]!;
      const { x, y, w, h } = (await hush.state()).sidebar.card;
      await hush.click(x + w / 2, y + h * 0.75);
      await hush.waitFor("the frames swapped", s => s.page?.title === "Swapped");

      const stale = await reader.tool("execute", { task: lent, code: `const said = await ref("${old}").click({ timeout: 2000 }).then(() => "clicked", error => error.message); return [said, await page.evaluate(() => clicked)]` });
      // Only an agent that starts anew shows the whole page.
      expect(stale.text).toContain("\nsnapshot:\n");
      const ran = await second.tool("execute", { task: lent, code: `const shown = await snapshot(), refs = shown.match(/(?<=\\[ref=)\\w+/g);
        await ref(/button "Keep draft" \\[ref=(\\w+)\\]/.exec(shown)[1]).click({ timeout: 2000 });
        return { twice: refs.filter((ref, n) => refs.indexOf(ref) !== n), clicked: await page.evaluate(() => clicked) }` });
      expect({ stale: valueOf(stale), ran: valueOf(ran) }).toEqual({
        stale: [`locator.click: the ref ${old} isn't from a current snapshot of this page, so take a new snapshot`, []], ran: { twice: [], clicked: ["Keep draft"] } });
    });
  } finally {
    reader.kill();
    second.kill();
  }
});

test.each(["a task's page", "a lent tab"])("on %s a question about a ref whose page left says it isn't there, and that it is after a step back", async kind => {
  await onLentSite({ "/": `<title>Shown</title><a href="/next">Next</a><iframe src="/frame?Inside"></iframe>`, "/next": "<title>Next</title>" }, async (lent, url) => {
    const name = kind === "a lent tab" ? lent : "asks";
    if (name === "asks") expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"], url })).isError).toBe(false);
    const ran = await mcp.tool("execute", { task: name, code: `const shown = await snapshot(), refs = [/link "Next" \\[ref=(\\w+)\\]/, /button "Inside" \\[ref=(\\w+)\\]/].map(line => line.exec(shown)[1]);
      const asked = () => Promise.all(refs.map(async one => [await ref(one).isVisible(), await ref(one).count()]));
      const before = await asked();
      await ref(refs[0]).click();
      for (const one of refs) await ref(one).waitFor({ state: "hidden", timeout: 5000 });
      const gone = await asked();
      await page.goBack();
      return { before, gone, back: await asked(), never: await ref("zzzze1").isVisible().catch(error => error.message) }` });
    expect(ran.isError, ran.text).toBe(false);
    const there = [[true, 1], [true, 1]];
    expect(valueOf(ran)).toEqual({ before: there, gone: [[false, 0], [false, 0]], back: there, never: "the ref zzzze1 isn't from a current snapshot of this page, so take a new snapshot" });
    if (name === "asks") await mcp.tool("task_end", { task: name });
  });
});

test("a step on a lent tab leaves no listener behind, and says how many calls were still running when its code ended", async () => {
  await onLentSite({ "/": "<title>Shown</title>" }, async (lent, url) => {
    const step = (code: string) => mcp.tool("execute", { task: lent, code });
    expect((await step(`page.on("load", () => page.evaluate(() => { window.left = 1; })); return 1`)).text).toStartWith("value: 1\n");
    const next = await step(`await page.goto("${url}"); await page.waitForLoadState(); return await page.evaluate(() => window.left ?? "nothing")`);
    const hung = await step("void page.evaluate(() => new Promise(() => {})).catch(() => {}); return 1");
    expect({ left: next.text.split("\n")[0], stopped: hung.text.split("\n").filter(line => /still running|couldn't be read/.test(line)) }).toEqual({
      left: "value: nothing", stopped: ["  1 call was still running when the code ended. Nothing more is sent to the page for it, but what the page already got can still finish"] });
    expect(hung.text).toStartWith("value: 1\n");
  });
});

test("a lent tab names the data loads that failed while Claude read it, and none from before, and an unwatched tab has no load delegate", async () => {
  await hush.newTab(fixtures.url("/due"));
  const title = (s: any) => s.page?.url?.endsWith("/due") ? s.page.title : "";
  await hush.waitFor("the first ask failed", s => title(s) === "Due: 1 failed");
  const tab = (await hush.state()).tabs.general.open.find((t: any) => t.url.endsWith("/due")).id;
  expect((await hush.call("debug.agentLeft", { tab }) as any).network).toBe(false);
  await hush.key("l", "cmd", "shift");
  const lent = (await hush.waitFor("the lend", s => s.lends.length === 1)).lends[0].name;
  const first = await mcp.tool("snapshot", { task: lent });
  expect(first.isError).toBe(false);
  expect(first.text).toContain('button "Ask again"');
  expect(first.text).not.toContain("failed loads");
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
  await hush.waitFor("the second ask failed", s => title(s) === "Due: 2 failed");
  const second = await mcp.tool("snapshot", { task: lent });
  expect(second.text).toMatch(/^page \S+\nfailed loads: GET \/down 503 \(\d+ s ago\), so what the page shows may be missing data\n/);
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend gone", s => s.lends.length === 0);
  await hush.key("w", "cmd");
});
