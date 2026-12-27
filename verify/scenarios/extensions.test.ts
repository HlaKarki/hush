import { afterAll, beforeAll, expect, test } from "bun:test";
import { dlopen } from "bun:ffi";
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright";
import { chromeID, crx2, crx3, packKey, zipFolder } from "../lib/crx";
import { Hush, expectQuit, macprobe, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S33 extensions: an extension's icon shows under the address field, its popup opens under the icon and closes the
// way Chrome's does, Unpin moves it into the puzzle list, an optional permission asks on the shown tab, and removing
// it asks the user first. Its key opens its popup once Hush's menu and the page pass the key on. An Add ask has an All Spaces switch, a Remove always leaves every Space, and a shared extension reaches each Space when
// the user shares it or when the Space's profile loads. The Web Store's Add button
// needs the network, so the fixture goes in unpacked. The extension
// reaches a desktop app's helper through the manifest the app left in Chrome's folder.
const fixtures = serveFixtures();
// WebKit has no extension page of its own, so Hush serves its list at its own address.
const listPage = "hush://extensions";
const folder = join(import.meta.dir, "../lib/extension");
// The engine reads helper manifests from Chrome's folder in the home folder, so the instance gets a home of its own.
const home = join(runDir, "home");
const hosts = join(home, "Library/Application Support/Google/Chrome/NativeMessagingHosts");
let hush: Hush;
let id = "";
let manager: Page;

// A test instance never reaches the Chrome Web Store, so this server answers in its place: a redirect to a packed file
// the way Google answers, or whatever a test sets for an id.
type StoreAnswer = { file: string } | { status: number } | { body: string } | { redirect: string };
const storeAnswers = new Map<string, StoreAnswer>();
const storeAsks: { query: URLSearchParams; agent: string | null; cookie: string | null }[] = [];
// The update check, answered the way Google answers it: a newer version by its number, no update, or an id it doesn't know.
const storeVersions = new Map<string, string>();
const updateAsks: { asked: string[]; agent: string | null; cookie: string | null }[] = [];
let updateStatus = 200;
const updateAnswer = (asked: string[]) => {
  const apps = asked.map(x => {
    const [, id, held] = /^id=([a-p]{32})&v=([0-9.]+)&uc$/.exec(x) ?? [];
    const version = storeVersions.get(id ?? "");
    if (!version) return `<app appid="${id}" status="error-unknownApplication"/>`;
    const check = version === held ? `status="noupdate"`
      : `codebase="https://example.invalid/never/${id}.crx" hash_sha256="0" protected="0" size="1" status="ok" version="${version}"`;
    return `<app appid="${id}" cohort="1::" cohortname="" status="ok"><updatecheck _esbAllowlist="true" ${check}/></app>`;
  });
  return `<?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0" server="prod">`
    + `<daystart elapsed_days="7264" elapsed_seconds="100"/>${apps.join("")}</gupdate>`;
};
// The page names every key it hears in its title and keeps the first Cmd+Shift+Y for itself, so a test reads who got each key.
const keysPage = `<!doctype html><title>Keys</title><p>keys<script>
let kept = false;
const heard = [];
addEventListener("keydown", e => {
  if (["Shift", "Alt", "Meta", "Control"].includes(e.key)) return;
  const name = (e.metaKey ? "cmd+" : "") + (e.altKey ? "opt+" : "") + (e.shiftKey ? "shift+" : "") + e.code;
  if (name === "cmd+shift+KeyY" && !kept) { kept = true; e.preventDefault(); heard.push(name + " kept"); } else heard.push(name);
  document.title = "Keys " + heard.join(",");
});
requestAnimationFrame(() => requestAnimationFrame(() => { document.title = "Keys ready"; }));
</script>`;
// The fixture's content script puts a frame of the extension's own page here, and the page's title says what the frame told it.
const framedPage = `<!doctype html><title>Framed</title><p>framed<script>addEventListener("message", e => { document.title = "Framed " + e.data; });</script>`;
const store = Bun.serve({
  hostname: "127.0.0.1",
  port: 0,
  fetch(request) {
    const url = new URL(request.url);
    if (url.pathname.startsWith("/files/")) return new Response(Bun.file(decodeURIComponent(url.pathname.slice(7))), { headers: { "content-type": "application/x-chrome-extension" } });
    // The store's item pages, which a test instance takes for the real ones under its own store's address.
    if (url.pathname.startsWith("/store/detail/")) {
      return new Response(`<!doctype html><title>${url.pathname.split("/")[3]}, a stand-in store page</title><h1>A stand-in store page</h1>`,
        { headers: { "content-type": "text/html" } });
    }
    if (url.pathname === "/keys") return new Response(keysPage, { headers: { "content-type": "text/html" } });
    if (url.pathname === "/framed") return new Response(framedPage, { headers: { "content-type": "text/html" } });
    if (url.pathname !== "/store/crx") return new Response("no such page", { status: 500 });
    if (url.searchParams.get("response") === "updatecheck") {
      const asked = url.searchParams.getAll("x");
      updateAsks.push({ asked, agent: request.headers.get("user-agent"), cookie: request.headers.get("cookie") });
      if (updateStatus !== 200) return new Response(null, { status: updateStatus });
      return new Response(updateAnswer(asked), { headers: { "content-type": "text/xml" } });
    }
    storeAsks.push({ query: url.searchParams, agent: request.headers.get("user-agent"), cookie: request.headers.get("cookie") });
    const answer = storeAnswers.get(/^id=([a-p]{32})&uc$/.exec(url.searchParams.get("x") ?? "")?.[1] ?? "");
    if (!answer) return new Response("<html>no such extension</html>", { status: 404, headers: { "content-type": "text/html" } });
    if ("status" in answer) return new Response(null, { status: answer.status });
    if ("body" in answer) return new Response(answer.body, { headers: { "content-type": "text/html" } });
    return Response.redirect("redirect" in answer ? answer.redirect : `${url.origin}/files/${encodeURIComponent(answer.file)}`, 302);
  },
});
// One mapped host keeps every other host off WebKit's local proxy, so only an extension page's ask for that host reaches it.
const launchArgs = ["--hush-url", fixtures.url("/hello"), "--hush-store", `http://127.0.0.1:${store.port}/store/`,
  "--host-resolver-rules=MAP ext-map.test 127.0.0.1"];
// A shell takes a variable with this name as its ulimit, so the marker shows up if Hush hands its own environment to one.
const shellMarker = join(runDir, "ulimit-ran");
const launchEnv = { CFFIXED_USER_HOME: home, "BASH_FUNC_ulimit%%": `() { : > '${shellMarker}'; }` };

beforeAll(async () => {
  // Every run on one run folder shares this home, so an earlier build's extension data there can't pass for this run's.
  rmSync(join(home, "Library/WebKit"), { recursive: true, force: true });
  mkdirSync(hosts, { recursive: true });
  // A macOS whose shell stops importing functions would pass the marker checks for nothing, so this proves the trick still works.
  Bun.spawnSync(["/bin/sh", "-c", "ulimit -f 1"], { env: launchEnv });
  expect(existsSync(shellMarker)).toBe(true);
  rmSync(shellMarker);
  hush = await Hush.launch("extensions", { args: launchArgs, env: launchEnv });
  await hush.waitFor("the start page", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  void store.stop(true);
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const action = (s: any) => s.extensions.actions.find((a: any) => a.id === id);
// The puzzle button opens a list, and a click on an extension's row runs it the way a click on its toolbar button does.
const fromList = async (name = "Hush Verify Action") => {
  await hush.click(...center((await hush.state()).extensions.more));
  const opened = await hush.waitFor("the puzzle list", s => s.extensions.list?.rows.some((r: any) => r.name === name));
  await hush.click(...center(opened.extensions.list.rows.find((r: any) => r.name === name).frame));
};
const closes = () => hush.log().match(/extension popup closed: [a-z ]+/g) ?? [];

// WebKit has no chrome.management or Developer mode, so Hush's own extension list answers what Chromium's page does.
const list = (verb: string) => manager.evaluate(([verb, id]) =>
  (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb, id }), [verb, id]);
// The uninstall call waits for the user's answer, so a test doesn't wait on it.
const remove = () => void list("remove");
const post = (body: Record<string, unknown>) => manager.evaluate(body =>
  (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage(body), body);
const granted = (): Promise<string[]> => list("permissions");
// WebKit knows no bookmarks or topSites permission, so the popup's c key and the pop-up window ask for ones it has.
const optional = {
  key: "c", popup: "clipboardWrite", popupLine: "Modify data you copy and paste",
  window: "webNavigation", windowLine: "Read your browsing history",
};
// An Add ask starts with All Spaces on, so a test for one Space turns the switch off before its yes.
const allowHere = async (ask: any) => {
  if (ask.permission.everywhere?.on) {
    await hush.click(...center(ask.permission.everywhere.frame));
    ask = await hush.waitFor("the switch off", s => s.permission?.everywhere?.on === false);
  }
  await hush.click(...center(ask.permission.allow));
};
const askToAdd = () => hush.call("debug.extensionAsk", { path: folder, name: "Hush Verify" });
// The file always carries `developer` and each extension's `later`, so the checks read only `later` when it is off, and Developer options has its own check.
const shares = () => {
  const file = JSON.parse(readFileSync(join(hush.dir, "extensions.json"), "utf8"));
  delete file.developer;
  for (const one of file.shared) if (one.later === true) delete one.later;
  return file;
};
const until = async (what: string, test: () => boolean | Promise<boolean>, tries = 80) => {
  for (let i = 0; i < tries; i++) {
    if (await test()) return;
    await Bun.sleep(100);
  }
  throw new Error(`timed out waiting for ${what}`);
};
// Reading a Space's extensions loads its profile, the way opening the Space does.
const has = async (space: string) => (await hush.call("debug.extensions", { space })).list.some((e: any) => e.id === id);
// WebKit keeps a profile's data for an extension in a folder named by its id beside the profile's store.
const dataOf = (space: string) => join(hush.dir, "User Data", JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === space).profile, "WebExtensions", id);
const spaceHas = (space: string, want: boolean) => until(`${space} ${want ? "to get" : "to lose"} the extension`, async () => await has(space) === want);

// The popup's field takes focus a moment after the popup shows, so this waits for the title the fixture sets then.
const openPopup = async (click: () => Promise<unknown>) => {
  await click();
  return hush.waitFor("the popup", s => s.extensions.popup?.id === id && s.extensions.popup.size.w === 220 && s.extensions.popup.focused
    && s.extensions.popup.title === "Ready");
};

test("an unpacked extension shows its icon in the row, and its content script runs in the user's tabs", async () => {
  await hush.newTab(listPage);
  manager = await hush.waitForPage(listPage, p => p.url().includes("://extensions"), 8000);
  await manager.waitForLoadState();
  await hush.waitFor("the list at its own address", s => s.page?.url === listPage && s.address === listPage);
  // The engine trapped on a folder named through a link, so the fixture goes in through one.
  const linked = join(runDir, "extension-link");
  rmSync(linked, { force: true });
  symlinkSync(folder, linked);
  const installed = await hush.call("debug.extension", { path: linked });
  expect(installed.ok).toBe(true);
  id = installed.id;
  expect(await has("general")).toBe(true);
  const shown = await hush.waitFor("the icon", s => action(s)?.shown);
  expect(action(shown)).toMatchObject({ name: "Hush Verify Action", tooltip: "Hush Verify Action", pinned: 0, enabled: true, icon: true });
  // The icons sit in the toolbar between the address and Ask Claude.
  const bar = shown.extensions.bar, tools = shown.toolbar;
  expect(bar).toEqual({ x: tools.ask.frame.x - 6 - 60, y: 7, w: 60, h: 32 });
  expect(tools.pill.x + tools.pill.w).toBe(bar.x - 6);
  expect(action(shown).frame).toEqual({ x: bar.x, y: 9, w: 28, h: 28 });
  expect(shown.extensions.more).toEqual({ x: bar.x + 32, y: 9, w: 28, h: 28 });

  await hush.newTab(fixtures.url("/second"));
  const second = await hush.waitForPage("the second page", p => p.url().endsWith("/second"));
  await second.waitForFunction(() => document.documentElement.dataset.hushExt === "ran");
  await hush.capture("extension-row");
});

test("an extension's own page in a frame over a site loads, draws, takes a click and reaches the worker", async () => {
  await hush.newTab(`http://127.0.0.1:${store.port}/framed`);
  const s = await hush.waitFor("the frame drawn", s => s.page?.title?.startsWith("Framed ") && !s.page.loading, 8000);
  expect(s.page.title).toBe("Framed drawn");
  const shot = await hush.capture("extension-frame");
  const k = readFileSync(shot).readUInt32BE(16) / s.window.frame.w, pane = s.panes[0].frame;
  const at = (x: number, y: number): number[] => macprobe("pixel", shot, String(Math.round((pane.x + x) * k)), String(Math.round((pane.y + y) * k))).rgb;
  // The capture's color profile moves the frame's rgb(0, 170, 110) to about 0, 181, 129, so the check reads a green over a white page.
  const green = ([r, g, b]: number[]) => r < 60 && g > 140 && g - b > 30;
  // The frame sits 40 pt in from the page's top left, 200 by 120, so its middle is 140, 100 and the page shows at 300, 100.
  const inside = at(140, 100), outside = at(300, 100);
  expect({ inside, green: green(inside) }).toMatchObject({ green: true });
  expect({ outside, green: green(outside) }).toMatchObject({ green: false });
  await hush.click(pane.x + 140, pane.y + 100);
  await hush.waitFor("the worker's answer", s => s.page?.title === "Framed clicked pong" || s.page?.title?.startsWith("Framed failed"), 8000)
    .catch(() => {});
  expect((await hush.state()).page.title).toBe("Framed clicked pong");
  await hush.key("w", "cmd");
});

test("the popup opens under its icon with focus, and its icon, a page click and its own close each close it", async () => {
  const icon = () => hush.state().then(s => center(action(s).frame));
  const opened = await openPopup(async () => hush.click(...(await icon())));
  const frame = action(opened).frame;
  expect(opened.extensions.popup).toMatchObject({ url: `chrome-extension://${id}/popup.html`, size: { w: 220, h: 120 } });
  // The icon is near the window's right edge, so the popup hangs from the icon's right edge.
  expect(opened.extensions.popup.frame).toMatchObject({ x: frame.x + frame.w - 220, w: 220, h: 120 });
  expect(opened.extensions.popup.frame.y).toBeGreaterThan(frame.y + frame.h);
  expect(action(opened).lit).toBe(true);
  await hush.type("hi");
  await hush.waitFor("typed keys in the popup", s => s.extensions.popup?.title === "hi");
  const read = await hush.call("debug.eval", { popup: true, js: "return [location.href, document.title]" });
  await hush.capture("extension-popup");

  await hush.click(...(await icon()));
  await hush.waitFor("the popup gone", s => s.extensions.popup === null && !action(s).lit);
  await openPopup(async () => hush.click(...(await icon())));
  await Bun.sleep(2000);
  expect((await hush.state()).extensions.popup?.id).toBe(id);

  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
  const clicked = await hush.waitFor("the popup gone", s => s.extensions.popup === null);
  expect(clicked.responder.inPage).toBe(true);

  await openPopup(async () => hush.click(...(await icon())));
  await hush.type("x");
  const closed = await hush.waitFor("the popup closed itself", s => s.extensions.popup === null);
  expect(closed.responder.inPage).toBe(true);
  expect(closes()).toEqual(["extension popup closed: same icon", "extension popup closed: click outside",
    "extension popup closed: the popup closed itself"]);
  // The read is checked once the popup has closed, so a wrong read leaves no popup open for the next test.
  expect(read.value).toEqual([`chrome-extension://${id}/popup.html`, "hi"]);
});

test("Manage opens its page, Unpin moves it into the puzzle list, and the puzzle list runs it", async () => {
  const pinned = await hush.state();
  await hush.menu(...center(action(pinned).frame), "Manage Extension");
  await hush.waitFor("its page", s => s.page?.url?.includes(`extensions/?id=${id}`));
  await hush.key("w", "cmd");

  await hush.menu(...center(action(pinned).frame), "Unpin");
  const unpinned = await hush.waitFor("the icon in the puzzle list", s => action(s)?.pinned === null && s.extensions.more);
  expect(action(unpinned).shown).toBe(false);
  await hush.click(...center(unpinned.extensions.more));
  const listed = await hush.waitFor("the puzzle list", s => s.extensions.list);
  expect(listed.extensions.list.rows.map((r: any) => [r.name, r.note, r.pinned])).toEqual([["Hush Verify Action", "", false]]);
  await hush.click(...center(listed.extensions.list.rows[0].frame));
  await hush.waitFor("the list closed", s => s.extensions.list === null);
  // The popup's size comes after its first frame, so the wait takes the placed one.
  const opened = await hush.waitFor("the popup", s => s.extensions.popup?.id === id && s.extensions.popup.focused && s.extensions.popup.frame.w === 220);
  expect(opened.extensions.popup.frame.x).toBe(unpinned.extensions.more.x + unpinned.extensions.more.w - 220);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);
  expect(closes().at(-1)).toBe("extension popup closed: escape");
});

test("another Space shows its own empty row and closes the popup", async () => {
  await fromList();
  await hush.waitFor("the popup", s => s.extensions.popup?.id === id);
  await hush.key("2", "ctrl");
  const campus = await hush.waitFor("Campus", s => s.space === "campus" && s.extensions.popup === null);
  expect(campus.extensions.bar.w).toBe(28);
  expect(campus.extensions.actions).toEqual([]);
  await hush.key("1", "ctrl");
  await hush.waitFor("General's row back", s => s.space === "general" && action(s) && s.extensions.more);
  expect(closes().at(-1)).toBe("extension popup closed: space switch");
});

test("a tab's load reaches an extension's tabs.onUpdated as loading and then complete", async () => {
  const started = await hush.call("task.start", { name: "updates", space: "general", allow: ["*"] });
  const agent = await hush.pageFor(started.targetIDs[0]);
  await agent.goto(`chrome-extension://${id}/popup.html`);
  await agent.evaluate(() => {
    const seen: [number, string][] = (globalThis as any).seen = [];
    (globalThis as any).chrome.tabs.onUpdated.addListener((tab: number, change: any) => { if (change.status) seen.push([tab, change.status]); });
  });
  await hush.newTab(fixtures.url("/second") + "?updates");
  const statuses = async () => {
    const seen: [number, string][] = await agent.evaluate(() => (globalThis as any).seen);
    const tab = seen.find(([, status]) => status === "complete")?.[0];
    return seen.filter(([of]) => of === tab).map(([, status]) => status);
  };
  // A missed update fails here alone, so the task and the tab go either way and the later tests start as they would.
  try {
    await until("the load's complete", async () => (await statuses()).includes("complete"));
    const heard = await statuses();
    expect([heard[0], heard.at(-1)]).toEqual(["loading", "complete"]);
  } finally {
    await hush.call("task.end", { name: "updates" });
    await hush.key("w", "cmd");
    await hush.waitFor("the tab closed", s => !s.tabs.general.open.some((t: any) => t.url?.endsWith("?updates")));
  }
});

test("an extension's tabs.setZoom and getZoom go through the site zoom, so the badge and a second tab on the host follow", async () => {
  const started = await hush.call("task.start", { name: "zoomer", space: "general", allow: ["*"] });
  const agent = await hush.pageFor(started.targetIDs[0]);
  await agent.goto(`chrome-extension://${id}/popup.html`);
  const tabOf = (tail: string) => agent.evaluate(tail => new Promise<number>(done => (globalThis as any).chrome.tabs.query({}, (all: any[]) => done(all.find(t => t.url?.endsWith(tail))?.id)))
    , tail);
  const zoomOf = (tab: number) => agent.evaluate(tab => new Promise<number>(done => (globalThis as any).chrome.tabs.getZoom(tab, done)), tab);
  try {
    await hush.newTab(fixtures.url("/second") + "?zoomA");
    await hush.waitFor("the first tab", s => s.page?.url?.endsWith("?zoomA") && !s.page.loading);
    await hush.newTab(fixtures.url("/second") + "?zoomB");
    await hush.waitFor("the second tab", s => s.page?.url?.endsWith("?zoomB") && !s.page.loading);
    const [a, b] = [await tabOf("?zoomA"), await tabOf("?zoomB")];
    expect(typeof a).toBe("number");
    await agent.evaluate(tab => new Promise<void>(done => (globalThis as any).chrome.tabs.setZoom(tab, 1.25, done)), a);
    const zoomed = await hush.waitFor("125% in the shown tab with its badge", s => Math.abs(s.page.zoom - 1.25) < 0.001 && s.toolbar.zoom.text === "125%");
    expect(zoomed.toolbar.zoom.shown).toBe(true);
    expect(Math.abs((await zoomOf(a)) - 1.25)).toBeLessThan(0.001);
    expect(Math.abs((await zoomOf(b)) - 1.25)).toBeLessThan(0.001);
    await agent.evaluate(tab => new Promise<void>(done => (globalThis as any).chrome.tabs.setZoom(tab, 99, done)), b);
    await hush.waitFor("the largest step", s => Math.abs(s.page.zoom - 5) < 0.001);
  } finally {
    const a = await tabOf("?zoomA").catch(() => undefined);
    if (a !== undefined) await agent.evaluate(tab => new Promise<void>(done => (globalThis as any).chrome.tabs.setZoom(tab, 1, done)), a);
    await hush.waitFor("zoom back at 100%", s => Math.abs(s.page.zoom - 1) < 0.001 && !s.toolbar.zoom.shown);
    await hush.call("task.end", { name: "zoomer" });
    for (const tail of ["?zoomB", "?zoomA"]) {
      await hush.key("w", "cmd");
      await hush.waitFor("the tab closed", s => !s.tabs.general.open.some((t: any) => t.url?.endsWith(tail)));
    }
  }
});

test("an optional permission asks on the shown tab, and Allow grants it after the click closes the popup", async () => {
  const request = `new Promise(done => chrome.permissions.request({ permissions: ['${optional.popup}'] }, done))`;
  const state = await hush.state();
  const plain = state.tabs.general.open.find((t: any) => t.url?.endsWith("/second"));
  await hush.click(...center(row(state, plain.id).frame));
  await hush.waitFor("a plain page in front", s => s.page?.url?.endsWith("/second") && s.engineFront === "general");

  // The engine can name the user's window for a task page's ask, so this checks the ask is turned down anyway.
  const started = await hush.call("task.start", { name: "asker", space: "general", allow: ["*"] });
  const agent = await hush.pageFor(started.targetIDs[0]);
  await agent.goto(`chrome-extension://${id}/popup.html`);
  expect(await agent.evaluate(request)).toBe(false);
  expect((await hush.state()).permission).toBeNull();
  expect(hush.log()).toContain("extension permission ask from Hush Verify turned down: the user isn't in the extension");
  // cookies warns for nothing in Chrome's rules, so the engine grants it with no ask, even to a task page.
  const cookies = (call: string) => agent.evaluate(`new Promise(done => chrome.permissions.${call}({ permissions: ['cookies'] }, done))`);
  expect(await cookies("request")).toBe(true);
  expect((await hush.state()).permission).toBeNull();
  expect(await cookies("remove")).toBe(true);
  // The Space's browser sits on a window that never shows, so this checks an extension still reads the window the user sees as the focused one.
  const seen = await agent.evaluate("chrome.windows.getLastFocused().then(w => ({ focused: w.focused, size: [w.width, w.height] }))");
  expect(seen).toEqual({ focused: true, size: [state.window.frame.w, state.window.frame.h] });
  await hush.call("task.end", { name: "asker" });

  const ask = async () => {
    await openPopup(fromList);
    await hush.type(optional.key);
    return hush.waitFor("the permission prompt", s => s.permission !== null);
  };
  // The extension asks from its own popup, so a click the user just made in the page doesn't pull the prompt off the top left.
  const page = (await hush.state()).sidebar.card;
  await hush.click(page.x + page.w - 40, page.y + page.h - 40);
  const asked = await ask();
  expect(asked.permission).toMatchObject({ title: "“Hush Verify” wants to", lines: [optional.popupLine],
    buttons: ["Don't Allow", "Allow"] });
  expect([asked.permission.frame.x - page.x, asked.permission.frame.y - page.y]).toEqual([10, 10]);
  await hush.capture("extension-grant");
  await hush.click(...center(asked.permission.deny));
  await hush.waitFor("the prompt and popup gone", s => s.permission === null && s.extensions.popup === null);
  expect(await granted()).toEqual(["nativeMessaging"]);

  const again = await ask();
  await hush.click(...center(again.permission.allow));
  await hush.waitFor("the prompt and popup gone", s => s.permission === null && s.extensions.popup === null);
  const end = performance.now() + 3000;
  while ((await granted()).length < 2 && performance.now() < end) await Bun.sleep(50);
  expect((await granted()).sort()).toEqual([optional.popup, "nativeMessaging"].sort());
  expect(hush.log()).toContain("extension not granted: Hush Verify");
  expect(hush.log()).toContain("extension granted: Hush Verify");
});

test("an ask from the extension's own pop-up window shows in that window, and Allow grants it", async () => {
  await openPopup(fromList);
  await hush.type("w");
  const out = await hush.waitFor("the extension's pop-up window", s => s.popups.length === 1 && s.extensions.popup === null);
  const popout = await hush.waitForPage("the pop-up window's page", p => p.url().endsWith("popup.html?out"));
  // lsof can miss a short connection, so the proxy's own log line is what shows an extension page's request went through it.
  const port = new URL(fixtures.url("/")).port;
  const mapped = () => [...hush.log().matchAll(/ hostmap: (.*)$/gm)].map(m => m[1]);
  const before = mapped().length;
  const sent = await popout.evaluate(url => fetch(url, { mode: "no-cors" }).then(() => "sent", () => "failed"), `http://ext-map.test:${port}/hello`);
  expect(sent).toBe("sent");
  expect(mapped().slice(before)).toContain(`ext-map.test:${port}`);
  // The line holds the host and port alone, so no path or query ever reaches hush.log.
  expect(mapped().every(line => /^[a-z0-9.-]+:\d+$/.test(line!))).toBe(true);
  const request = () => popout.evaluate(permission => new Promise(done =>
    (globalThis as any).chrome.permissions.request({ permissions: [permission] }, done)), optional.window);
  const prompt = (s: any) => s.popups[0]?.permission;
  const click = (frame: any) => hush.popup().click(...center(frame));

  // The engine names the window the user used last, so a click puts the user in the pop-up window as the Continue click did.
  await hush.popup().click(200, 100);
  let answer = request();
  const asked = await hush.waitFor("the prompt in the pop-up window", s => prompt(s));
  expect(asked.permission).toBeNull();
  expect(prompt(asked)).toMatchObject({ title: "“Hush Verify” wants to", lines: [optional.windowLine],
    buttons: ["Don't Allow", "Allow"] });
  // The window opened smaller than the prompt, so it grew to hold the prompt with its 10 pt margin.
  const { frame } = prompt(asked);
  expect([frame.x, frame.y]).toEqual([10, 10]);
  expect(asked.popups[0].size.w).toBeGreaterThan(out.popups[0].size.w);
  expect(asked.popups[0].size.w).toBeGreaterThanOrEqual(frame.x + frame.w + 10);
  expect(asked.popups[0].size.h).toBeGreaterThanOrEqual(frame.y + frame.h + 10);
  await hush.popup().capture("popout-grant");
  await click(prompt(asked).deny);
  expect(await answer).toBe(false);
  await hush.waitFor("the prompt gone", s => !prompt(s));

  answer = request();
  const again = await hush.waitFor("the prompt again", s => prompt(s));
  await click(prompt(again).allow);
  expect(await answer).toBe(true);
  expect(await granted()).toContain(optional.window);
  await popout.evaluate(() => window.close());
  await hush.waitFor("the pop-up window gone", s => s.popups.length === 0);
});

// Bitwarden closes its passkey window with tabs.query on the window's address and then windows.remove, and a no-op there left the window open.
test("an extension closes its own pop-up window with windows.remove or tabs.remove, and a Space's window refuses", async () => {
  const started = await hush.call("task.start", { name: "closer", space: "general", allow: ["*"] });
  const agent = await hush.pageFor(started.targetIDs[0]);
  await agent.goto(`chrome-extension://${id}/popup.html`);
  const run = (close: string) => agent.evaluate(async ([id, close]) => {
    const c = (globalThis as any).chrome;
    const removed: number[] = [];
    c.windows.onRemoved.addListener((windowId: number) => removed.push(windowId));
    const created = await new Promise<any>(done => c.windows.create({ url: "popup.html?singleActionPopout=fido2_abc", type: "popup", width: 260, height: 140 }, done));
    await new Promise(done => setTimeout(done, 500));
    const tabs: any[] = await new Promise(done => c.tabs.query({ url: `chrome-extension://${id}/popup.html*` }, done));
    const hit = tabs.find(t => t.url?.includes("singleActionPopout=fido2_abc"));
    const error = await new Promise(done => {
      const back = () => done(c.runtime.lastError?.message ?? null);
      if (close === "window") c.windows.remove(hit.windowId, back); else c.tabs.remove(hit.id, back);
    });
    await new Promise(done => setTimeout(done, 500));
    return { windowId: created.id, found: hit?.windowId, error, removed };
  }, [id, close] as const);
  for (const close of ["window", "tab"]) {
    const result = await run(close);
    expect(result).toMatchObject({ found: result.windowId, error: null, removed: [result.windowId] });
    await hush.waitFor("the pop-up window gone", s => s.popups.length === 0);
  }
  const main = await agent.evaluate(() => new Promise<string | null>(done => {
    const c = (globalThis as any).chrome;
    c.windows.getAll({ windowTypes: ["normal"] }, (all: any[]) => c.windows.remove(all[0].id, () => done(c.runtime.lastError?.message ?? null)));
  }));
  expect(main).toContain("Invalid call to windows.remove()");
  await hush.call("task.end", { name: "closer" });
});

test("a relaunch keeps a granted permission with no ask, and one the user took back and then turned down stays off", async () => {
  const started = await hush.call("task.start", { name: "keeper", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(`chrome-extension://${id}/popup.html`);
  expect(await page.evaluate(name => (globalThis as any).chrome.permissions.remove({ permissions: [name] }), optional.window)).toBe(true);
  await hush.call("task.end", { name: "keeper" });
  await openPopup(fromList);
  await hush.type("w");
  const popout = await hush.waitForPage("the pop-up window's page", p => p.url().endsWith("popup.html?out"));
  await hush.popup().click(200, 100);
  const answer = popout.evaluate(name => new Promise(done =>
    (globalThis as any).chrome.permissions.request({ permissions: [name] }, done)), optional.window);
  const asked = await hush.waitFor("the prompt in the pop-up window", s => s.popups[0]?.permission);
  await hush.popup().click(...center(asked.popups[0].permission.deny));
  expect(await answer).toBe(false);
  await popout.evaluate(() => window.close());
  await hush.waitFor("the pop-up window gone", s => s.popups.length === 0);
  expect((await granted()).sort()).toEqual([optional.popup, "nativeMessaging"].sort());

  await relaunch();
  await listInFront();
  await until("the extension back", async () => (await granted()).includes("nativeMessaging"));
  expect((await granted()).sort()).toEqual([optional.popup, "nativeMessaging"].sort());
  const again = await hush.call("task.start", { name: "keeper", space: "general", allow: ["*"] });
  const back = await hush.pageFor(again.targetIDs[0]);
  await back.goto(`chrome-extension://${id}/popup.html`);
  // A task page's ask is turned down, so a true here can only come from the grant the relaunch kept.
  expect(await back.evaluate(name => (globalThis as any).chrome.permissions.request({ permissions: [name] }), optional.popup)).toBe(true);
  expect(await back.evaluate(name => (globalThis as any).chrome.permissions.contains({ permissions: [name] }), optional.window)).toBe(false);
  expect((await hush.state()).permission).toBeNull();
  await hush.call("task.end", { name: "keeper" });
});

const grantsFile = () => readdirSync(join(hush.dir, "User Data")).map(profile => join(hush.dir, "User Data", profile, "web-extension-grants.json"))
  .find(file => existsSync(file) && readFileSync(file, "utf8").includes(id))!;
const grantsAside = () => grantsFile().replace(/\.json$/, ".broken.json");
let keptGrants: any;
const grantsBack = async () => {
  await listInFront();
  await until("the extension back", async () => (await granted()).includes("nativeMessaging"));
  return (await granted()).sort();
};

test("a saved grants record Hush can't read costs only its own extension", async () => {
  const file = grantsFile();
  keptGrants = JSON.parse(readFileSync(file, "utf8"));
  const other = "b".repeat(32);
  await relaunch(() => writeFileSync(file, JSON.stringify({ [id]: keptGrants[id], [other]: "not a record" })));
  expect(await grantsBack()).toEqual([optional.popup, "nativeMessaging"].sort());
  expect(hush.log()).toContain("extensions: the saved grants of 1 of 2 extensions were unreadable, so a copy moved aside");
  expect(JSON.parse(readFileSync(grantsAside(), "utf8"))[other]).toBe("not a record");
  expect(Object.keys(JSON.parse(readFileSync(file, "utf8")))).toEqual([id]);
});

test("an extension whose saved grants Hush can't read gets only what its manifest requires", async () => {
  const file = grantsFile();
  await relaunch(() => writeFileSync(file, JSON.stringify({ [id]: { permissions: { granted: 7 } } })));
  expect(await grantsBack()).toEqual(["nativeMessaging"]);
  expect(JSON.parse(readFileSync(grantsAside(), "utf8"))[id]).toEqual({ permissions: { granted: 7 } });
  expect(Object.keys(JSON.parse(readFileSync(file, "utf8"))[id].permissions.granted)).toEqual(["nativeMessaging"]);
});

// Foundation writes a grant's date as seconds from 2001.
const since2001 = (ms: number) => ms / 1000 - 978_307_200;

test("a grant whose time ran out while Hush was closed stays off after a relaunch", async () => {
  const file = grantsFile();
  const mine = keptGrants[id];
  const ran = since2001(Date.now() - 60_000);
  await relaunch(() => writeFileSync(file, JSON.stringify({ [id]: { ...mine, permissions: { ...mine.permissions, granted: { ...mine.permissions.granted, [optional.window]: ran } } } })));
  expect(await grantsBack()).toEqual([optional.popup, "nativeMessaging"].sort());
  expect(Object.keys(JSON.parse(readFileSync(grantsFile(), "utf8"))[id].permissions.granted).sort()).toEqual([optional.popup, "nativeMessaging"].sort());
});

test("a grants file Hush can't read at all moves aside, and each extension gets only what its manifest requires", async () => {
  const file = grantsFile();
  const cut = JSON.stringify(keptGrants).slice(0, -1);
  await relaunch(() => writeFileSync(file, cut));
  expect(await grantsBack()).toEqual(["nativeMessaging"]);
  expect(readFileSync(grantsAside(), "utf8")).toBe(cut);
  expect(hush.log()).toContain("extensions: the saved grants were unreadable, so they moved aside");
});

test("a grants file Hush can't open moves aside whole, and each extension gets only what its manifest requires", async () => {
  const file = grantsFile();
  const aside = file.replace(/\.json$/, ".broken.json");
  const whole = JSON.stringify(keptGrants);
  await relaunch(() => {
    rmSync(aside, { force: true });
    writeFileSync(file, whole);
    chmodSync(file, 0o000);
  });
  expect(await grantsBack()).toEqual(["nativeMessaging"]);
  expect(existsSync(aside)).toBe(true);
  chmodSync(aside, 0o644);
  expect(readFileSync(aside, "utf8")).toBe(whole);
  expect(hush.log()).toMatch(/extensions: the saved grants couldn't be opened \(\d+\), so they moved aside and each extension gets only what its manifest requires/);
});

test("a grants file whose unreadable record can't be copied aside keeps its bytes, and no grant change writes it this launch", async () => {
  const file = grantsFile();
  const aside = grantsAside();
  const before = readFileSync(file);
  const whole = JSON.stringify({ [id]: keptGrants[id], ["b".repeat(32)]: "not a record" });
  // A folder Hush can't empty stands where the copy goes, so the copy fails.
  await relaunch(() => {
    writeFileSync(file, whole);
    rmSync(aside, { recursive: true, force: true });
    mkdirSync(aside);
    writeFileSync(join(aside, "held"), "");
    chmodSync(aside, 0o555);
  });
  try {
    expect(await grantsBack()).toEqual([optional.popup, "nativeMessaging"].sort());
    expect(readFileSync(file, "utf8")).toBe(whole);
    expect(hush.log()).toMatch(/extensions: the saved grants of 1 of 2 extensions were unreadable and couldn't be copied aside \(\d+\), so Hush saves no grants this launch/);
    const started = await hush.call("task.start", { name: "stopped", space: "general", allow: ["*"] });
    const page = await hush.pageFor(started.targetIDs[0]);
    await page.goto(`chrome-extension://${id}/popup.html`);
    expect(await page.evaluate(name => (globalThis as any).chrome.permissions.remove({ permissions: [name] }), optional.popup)).toBe(true);
    await hush.call("task.end", { name: "stopped" });
    expect(await granted()).toEqual(["nativeMessaging"]);
    expect(readFileSync(file, "utf8")).toBe(whole);
  } finally {
    chmodSync(aside, 0o755);
    rmSync(aside, { recursive: true, force: true });
    writeFileSync(file, before);
  }
});

const helper = join(runDir, "native-helper.sh"), helperLoop = join(runDir, "native-helper.pl"), helperEnv = join(runDir, "helper-env.txt");
const helperPids = () => Bun.spawnSync(["pgrep", "-f", helperLoop]).stdout.toString().trim().split("\n").filter(Boolean).map(Number);
const helpers = () => helperPids().length;
// macOS checks file access against the app that answers for a process, so a helper that answers for itself can't use Hush's.
const { responsibility_get_pid_responsible_for_pid: responsible } = dlopen("/usr/lib/libSystem.B.dylib", {
  responsibility_get_pid_responsible_for_pid: { args: ["i32"], returns: "i32" },
}).symbols;

test("the extension reaches a desktop app's helper, which answers for itself and gets none of Hush's own environment, through the manifest the app left in Chrome's folder", async () => {
  // Many apps' helpers are shell scripts, so this one starts in a shell, which would run a planted ulimit.
  writeFileSync(helper, `#!/bin/sh\nulimit > /dev/null\n/usr/bin/env > '${helperEnv}'\nexec /usr/bin/perl '${helperLoop}' "$@"\n`);
  chmodSync(helper, 0o755);
  writeFileSync(helperLoop, `
binmode STDIN; binmode STDOUT; $| = 1;
while (read(STDIN, my $size, 4) == 4) {
  read(STDIN, my $message, unpack("V", $size));
  my $reply = '{"echo":' . $message . ',"origin":"' . $ARGV[0] . '"}';
  print pack("V", length $reply), $reply;
}
`);
  const manifest = (name: string, origin: string, path = helper) => writeFileSync(join(hosts, `${name}.json`),
    JSON.stringify({ name, description: "S33's helper", path, type: "stdio", allowed_origins: [origin] }));
  manifest("dev.hla.hushverify", `chrome-extension://${id}/`);
  manifest("dev.hla.other", "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/");

  const started = await hush.call("task.start", { name: "native", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(`chrome-extension://${id}/popup.html`);
  const send = (name: string) => page.evaluate(name => new Promise(done => {
    const chrome = (globalThis as any).chrome;
    chrome.runtime.sendNativeMessage(name, { text: "hi" }, (reply: any) => done(reply ?? chrome.runtime.lastError?.message));
  }), name);
  expect(await send("dev.hla.hushverify")).toEqual({ echo: { text: "hi" }, origin: `chrome-extension://${id}/` });
  // The helper's shell ran nothing planted in Hush, and Hush named every variable it got. The shell adds PWD, SHLVL and _.
  expect(existsSync(shellMarker)).toBe(false);
  const given = readFileSync(helperEnv, "utf8").trim().split("\n");
  expect(given.map(line => line.split("=")[0]!).filter(name => !["PWD", "SHLVL", "_"].includes(name)).sort())
    .toEqual(["HOME", "LOGNAME", "PATH", "SHELL", "TMPDIR", "USER"]);
  expect(given).toContain(`HOME=${home}`);
  // A helper its app gave to another extension stays out of reach, and so does one no app left a manifest for.
  // WebKit puts the name of the call before the reason, and the reason is Chromium's own sentence.
  const refused = (why: string) => `Invalid call to runtime.sendNativeMessage(). ${why}`;
  expect(await send("dev.hla.other")).toBe(refused("Access to the specified native messaging host is forbidden."));
  expect(await send("dev.hla.nothing")).toBe(refused("Specified native messaging host not found."));
  // macOS can't run a text file that names no interpreter. The log tells it from a helper that was killed and one that just left.
  for (const [kind, script] of [["unrunnable", "echo no interpreter\n"], ["killed", "#!/bin/sh\nkill -9 $$\n"], ["quiet", "#!/bin/sh\nexit 0\n"]] as const) {
    const path = join(runDir, `native-${kind}.sh`);
    writeFileSync(path, script);
    chmodSync(path, 0o755);
    manifest(`dev.hla.${kind}`, `chrome-extension://${id}/`, path);
  }
  // WebKit collects a page's port that only its listeners hold, so the page keeps it in a global.
  const closed = (kind: string) => page.evaluate(name => new Promise<void>(done => {
    const port = (globalThis as any).chrome.runtime.connectNative(name);
    (globalThis as any).held = port;
    port.onDisconnect.addListener(() => done());
  }), `dev.hla.${kind}`);
  await closed("quiet");
  for (let i = 0; i < 3; i++) expect(await send("dev.hla.unrunnable")).toBe(refused("Error when communicating with the native messaging host."));
  await closed("unrunnable");
  await closed("killed");
  // A send is answered before its helper is counted out and logged, so the count and the order of these lines can vary.
  const failed = () => [...hush.log().matchAll(/native messaging: helper \d+ ended, since (macOS .*|signal .*), \d+ running/g)].map(line => line[1]).sort();
  await until("the log to name each helper that never spoke", () => failed().length >= 5);
  expect(failed()).toEqual([...Array(4).fill("macOS refused to run it"), "signal 9 ended it before it spoke"]);
  // A port's helper ends with the port: its disconnect, its page leaving, and (in the next test) its extension's removal.
  const open = () => page.evaluate(() => new Promise(done => {
    const port = (globalThis as any).chrome.runtime.connectNative("dev.hla.hushverify");
    port.onMessage.addListener((m: any) => { (globalThis as any).held = port; done(m); });
    port.postMessage({ n: 1 });
  }));
  expect(await open()).toMatchObject({ echo: { n: 1 } });
  expect(helpers()).toBe(1);
  const pid = helperPids()[0]!;
  expect(responsible(pid)).toBe(pid);
  await page.evaluate(() => (globalThis as any).held.disconnect());
  await until("the disconnected port's helper gone", async () => helpers() === 0);
  await open();
  await page.goto(fixtures.url("/hello"));
  await until("the left page's helper gone", async () => helpers() === 0);
  await page.goto(`chrome-extension://${id}/popup.html`);
  expect(await page.evaluate(() => new Promise(done => (globalThis as any).chrome.runtime.sendMessage({ native: true }, done))))
    .toMatchObject({ m: { echo: { w: 1 } } });
  expect(helpers()).toBe(1);
  await hush.call("task.end", { name: "native" });
});

test("removing it asks first, Cancel keeps it and Remove takes the row away", async () => {
  const state = await hush.state();
  const tab = state.tabs.general.open.find((t: any) => t.url?.includes("://extensions"));
  await hush.click(...center(row(state, tab.id).frame));
  await hush.waitFor("chrome://extensions in front", s => s.page?.url?.includes("://extensions"));
  remove();
  const asked = await hush.waitFor("the remove prompt", s => s.permission !== null);
  expect(asked.permission).toMatchObject({ title: "Remove “Hush Verify”?", lines: ["It leaves every Space.", "Its data is deleted."], buttons: ["Cancel", "Remove"] });
  expect(asked.permission.everywhere).toBeNull();
  // No click in the page led to this ask, and the click on the sidebar row doesn't count, so it takes the top left.
  const card = asked.sidebar.card;
  expect([asked.permission.frame.x - card.x, asked.permission.frame.y - card.y]).toEqual([10, 10]);
  await hush.click(...center(asked.permission.deny));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  await Bun.sleep(500);
  expect(action(await hush.state())).toBeTruthy();

  // The user's own click on the page's Remove button asks the same way, and that prompt shows right under the click.
  await toDetail(id);
  await manager.evaluate(() => document.querySelector('[data-key="remove"]')!.scrollIntoView({ block: "center" }));
  const box = await manager.evaluate(() => {
    const at = document.querySelector('[data-key="remove"]')!.getBoundingClientRect();
    return { x: at.x, y: at.y, width: at.width, height: at.height };
  });
  const click = [card.x + box.x + box.width / 2, card.y + box.y + box.height / 2] as const;
  await hush.click(...click);
  const again = await hush.waitFor("the remove prompt", s => s.permission !== null);
  const beside = again.permission.frame;
  expect(beside.y).toBeCloseTo(click[1] + 12, 0);
  expect(beside.x + beside.w / 2).toBeCloseTo(click[0], 0);
  expect(beside.x).toBeGreaterThanOrEqual(card.x + 10);
  expect(beside.x + beside.w).toBeLessThanOrEqual(card.x + card.w - 10);
  await hush.capture("extension-remove");
  await hush.click(...center(again.permission.allow));
  const gone = await hush.waitFor("the row gone", s => s.extensions.actions.length === 0 && s.extensions.bar?.w === 28);
  await until("the list back", () => manager.evaluate(() => !new URLSearchParams(location.search).has("id")));
  expect(gone.permission).toBeNull();
  expect(hush.log()).toContain("extension not removed: Hush Verify");
  expect(hush.log()).toContain("extension removed: Hush Verify");
  // WebKit frees the worker's port with no disconnect when the extension goes, and the helper goes with it.
  await until("the removed extension's helper gone", async () => helpers() === 0);
});

test("an Add ask starts with All Spaces on, and with it on each Space gets the extension, now or when it loads", async () => {
  await askToAdd();
  const asked = await hush.waitFor("the add prompt", s => s.permission?.title === "Add “Hush Verify”?");
  expect(asked.permission).toMatchObject({ lines: [], buttons: ["Cancel", "Add Extension"], everywhere: { on: true } });
  const toggle = asked.permission.everywhere.frame, panel = asked.permission.frame;
  expect(toggle.x + toggle.w).toBeLessThanOrEqual(panel.x + panel.w - 10);
  expect(toggle.y + toggle.h).toBeLessThan(asked.permission.allow.y);
  const on = asked;
  // The switch's knob slides over, so the picture waits for it to land.
  await Bun.sleep(600);
  await hush.capture("extension-add-all-spaces");
  expect(on.spaces.find((s: any) => s.id === "office").loaded).toBe(false);
  await hush.click(...center(on.permission.allow));
  const added = await hush.waitFor("the icon and the toast", s => action(s)?.shown && s.toast.text === "Added Hush Verify to all Spaces");
  expect(added.permission).toBeNull();
  // Campus's profile loaded in the Space switch above, so it gets the extension at once.
  await spaceHas("campus", true);
  // Office loads for this read, and a profile's load installs what the user shares.
  await spaceHas("office", true);
  expect(shares()).toEqual({ removals: {}, shared: [{ id, name: "Hush Verify", path: folder, except: [] }] });
  expect(hush.log()).toContain("extension added in all Spaces: Hush Verify");
});

test("the icon's menu has no All Spaces item, pin puts the icon back, and detail names each Space with its switch", async () => {
  const icon = center(action(await hush.state()).frame);
  const menu = await hush.menu(...icon, "Unpin");
  expect(menu.items).toEqual(["Unpin", "Manage Extension"]);
  await hush.waitFor("the icon in the puzzle list", s => action(s)?.pinned === null && s.extensions.more);
  expect(await post({ verb: "pin", id, on: true })).toEqual({ ok: true });
  await hush.waitFor("the icon back in the row", s => action(s)?.shown === true);

  // Personal's profile loads for this read, and its load installs what the user shares.
  await spaceHas("personal", true);
  const detail = await post({ verb: "detail", id });
  expect(detail).toMatchObject({ ok: true, later: true });
  expect(detail.spaces.map((line: any) => [line.space, line.on, line.can])).toEqual([["general", true, true], ["campus", true, true], ["office", true, true], ["personal", true, true]]);
});

test("Off closes the popup and takes the button away, and On brings both back", async () => {
  const icon = center(action(await hush.state()).frame);
  await openPopup(() => hush.click(...icon));
  expect(await post({ verb: "toggle", id, on: false })).toEqual({ ok: true });
  const off = await hush.waitFor("the popup closed and the button gone", s => s.extensions.popup === null && !action(s));
  expect(off.extensions.bar.w).toBe(28);
  expect((await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === id)).toMatchObject({ enabled: false, running: null });
  expect((await post({ verb: "list" })).rows.find((row: any) => row.id === id)).toMatchObject({ on: false, update: null });
  expect(hush.log()).toContain(`extension off: ${id}`);
  expect(await post({ verb: "toggle", id, on: true })).toEqual({ ok: true });
  await hush.waitFor("the button back", s => action(s)?.shown === true);
  expect((await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === id)).toMatchObject({ enabled: true });
  expect(shares().shared).toMatchObject([{ id, except: [] }]);
});

test("an extension's own page in a tab closes when it goes off, and its stored value is still there when it comes back", async () => {
  const kept = join(runDir, "kept-extension");
  mkdirSync(kept, { recursive: true });
  writeFileSync(join(kept, "manifest.json"), JSON.stringify({
    manifest_version: 3, name: "Hush Kept", version: "1.0", permissions: ["storage"],
    action: { default_title: "Hush Kept" }, background: { service_worker: "background.js" },
  }));
  writeFileSync(join(kept, "background.js"), "\n");
  writeFileSync(join(kept, "page.html"), "<!doctype html><title>Kept Page</title><p>kept</p>\n");
  expect((await hush.call("debug.extension", { path: kept })).ok).toBe(true);
  const made = (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.name === "Hush Kept").id as string;

  await hush.newTab(`chrome-extension://${made}/page.html`);
  const own = await hush.waitForPage("its own page", p => p.url() === `chrome-extension://${made}/page.html`);
  await own.evaluate(() => (globalThis as any).chrome.storage.local.set({ kept: "yes" }));
  const tabs = (s: any) => s.tabs.general.open.filter((t: any) => t.url?.startsWith(`chrome-extension://${made}/`));
  await hush.waitFor("its page in a tab", s => tabs(s).length === 1);

  await listInFront();
  expect(await post({ verb: "toggle", id: made, on: false })).toEqual({ ok: true });
  const gone = await hush.waitFor("its page closed", s => tabs(s).length === 0);
  expect(gone.extensions.actions.some((a: any) => a.id === made)).toBe(false);
  expect(await post({ verb: "toggle", id: made, on: true })).toEqual({ ok: true });
  await hush.waitFor("its button back", s => s.extensions.actions.some((a: any) => a.id === made));

  const started = await hush.call("task.start", { name: "kept", space: "general", allow: ["*"] });
  const reader = await hush.pageFor(started.targetIDs[0]);
  await reader.goto(`chrome-extension://${made}/page.html`);
  expect(await reader.evaluate(() => (globalThis as any).chrome.storage.local.get("kept"))).toEqual({ kept: "yes" });
  await hush.call("task.end", { name: "kept" });

  await listInFront();
  void post({ verb: "remove", id: made });
  const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Kept”?");
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the row gone", s => !s.extensions.actions.some((a: any) => a.id === made) && s.permission === null);
});

test("a Space made later gets a shared extension only while Later is on, and a Space's switch installs it there or stops it", async () => {
  expect((await post({ verb: "detail", id })).later).toBe(true);
  await hush.call("space.create", { name: "Fresh", from: "new" });
  await spaceHas("fresh", true);

  expect(await post({ verb: "later", id, on: false })).toEqual({ ok: true });
  expect((await post({ verb: "detail", id })).later).toBe(false);
  await hush.call("space.create", { name: "Plain", from: "new" });
  await spaceHas("plain", false);
  const lineOf = async (space: string) => (await post({ verb: "detail", id })).spaces.find((line: any) => line.space === space);
  expect(await lineOf("plain")).toMatchObject({ names: ["Plain"], on: false, can: true });

  expect(await post({ verb: "group", id, space: "plain", on: true })).toEqual({ ok: true });
  await spaceHas("plain", true);
  expect(await lineOf("plain")).toMatchObject({ on: true });
  expect(await post({ verb: "group", id, space: "plain", on: false })).toEqual({ ok: true });
  expect((await hush.call("debug.extensions", { space: "plain" })).list.find((e: any) => e.id === id)).toMatchObject({ enabled: false, running: null });
  expect(await lineOf("plain")).toMatchObject({ on: false });
  expect(await lineOf("fresh")).toMatchObject({ on: true });

  expect(await post({ verb: "later", id, on: true })).toEqual({ ok: true });
  expect((await post({ verb: "detail", id })).later).toBe(true);
  expect((await post({ verb: "group", id, space: "office", on: false })).ok).toBe(true);
  expect((await hush.call("debug.extensions", { space: "office" })).list.find((e: any) => e.id === id)).toMatchObject({ enabled: false, running: null });
  expect(await post({ verb: "group", id: "a".repeat(32), space: "plain", on: true })).toMatchObject({ ok: false });
});

test("each Space's profile keeps its own grants, so a grant in one never reaches a profile with none saved", async () => {
  const profileOf = (space: string) => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === space).profile;
  const grantsOf = (space: string) => join(hush.dir, "User Data", profileOf(space), "web-extension-grants.json");
  expect(profileOf("campus")).not.toBe(profileOf("general"));
  const mine = JSON.parse(readFileSync(grantsOf("general"), "utf8"));
  const record = mine[id];
  await relaunch(() => {
    writeFileSync(grantsOf("general"), JSON.stringify({ ...mine, [id]: { ...record, permissions: { ...record.permissions, granted: { ...record.permissions.granted, [optional.popup]: 63_113_904_000 } } } }));
    rmSync(grantsOf("campus"), { force: true });
  });
  await listInFront();
  await spaceHas("campus", true);
  const holds = async (space: string) => {
    const started = await hush.call("task.start", { name: `grants-${space}`, space, allow: ["*"] });
    const opened = await hush.pageFor(started.targetIDs[0]);
    await opened.goto(`chrome-extension://${id}/popup.html`);
    const held = await opened.evaluate(name => (globalThis as any).chrome.permissions.contains({ permissions: [name] }), optional.popup);
    await hush.call("task.end", { name: `grants-${space}` });
    return held;
  };
  expect([await holds("general"), await holds("campus")]).toEqual([true, false]);
});

test("Remove asks with no switch, and it takes the extension and its data out of every Space, including one that loads later", async () => {
  await relaunch();
  await listInFront();
  await until("General's and Campus's data on the disk", () => existsSync(dataOf("general")) && existsSync(dataOf("campus")));
  remove();
  const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Verify”?");
  expect(asked.permission.everywhere).toBeNull();
  expect(asked.permission.lines).toEqual(["It leaves every Space.", "Its data is deleted."]);
  await hush.capture("extension-remove-shared");
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the row gone and the toast", s => s.extensions.actions.length === 0 && s.permission === null && s.toast.text === "Removed Hush Verify");
  await until("General's data gone", () => !existsSync(dataOf("general")));
  const owing = (): string[] => shares().removals[id] ?? [];
  expect(owing()).toEqual(expect.arrayContaining(["campus", "office", "personal"]));
  expect(owing()).not.toContain("general");
  expect(existsSync(dataOf("office"))).toBe(true);
  await spaceHas("office", false);
  await until("Office's data gone", () => !existsSync(dataOf("office")));
  await until("Office's removal to leave the file", () => !owing().includes("office"));
  expect(owing()).toContain("campus");
  for (const space of ["campus", "fresh", "plain", "personal"]) await spaceHas(space, false);
  await until("every Space's data gone", () => ["general", "campus", "office", "personal"].every(space => !existsSync(dataOf(space))));
  await until("the removals to leave the file", () => Object.keys(shares().removals).length === 0);
  expect(shares()).toEqual({ removals: {}, shared: [] });

  // The two Spaces made for the switches go, so the later tests count the Spaces they were written for.
  for (const [space, name] of [["fresh", "Fresh"], ["plain", "Plain"]]) {
    const button = (s: any) => s.sidebar.spaces.find((b: any) => b.id === space);
    await hush.menu(...center(button(await hush.state()).frame), "Delete Space…");
    await hush.waitFor("the ask", s => s.ask?.title === `Delete ${name}?`);
    await hush.key("delete", "cmd");
    await hush.waitFor(`${name} deleted`, s => !button(s) && !s.ask);
  }
});

// WebKit wrote uBOL's rules database back into its folder after the removal deleted it, so the test writes one there
// while Hush is down and each Space's profile sweeps it when it loads.
test("a removed extension's folder that comes back goes when its profile loads again", async () => {
  const spaces = ["general", "campus", "office", "personal"];
  const listOf = (space: string) => JSON.parse(readFileSync(join(dataOf(space), "../../web-extensions.json"), "utf8"));
  for (const space of spaces) expect(listOf(space).removed).toContain(id);
  await relaunch(() => {
    for (const space of spaces) {
      mkdirSync(dataOf(space), { recursive: true });
      writeFileSync(join(dataOf(space), "DeclarativeNetRequestRules.db"), new Uint8Array(8192));
    }
  });
  await listInFront();
  for (const space of spaces) expect(await has(space)).toBe(false);
  await until("every Space's folder swept", () => spaces.every(space => !existsSync(dataOf(space))));
  for (const space of spaces) expect(listOf(space).removed).toBeUndefined();
  expect(hush.log()).toContain(`extension ${id}'s folder came back after its removal, so this load swept it`);
});

// Packed files: WebKit has no extension store, so Hush takes a .crx or a .zip, unpacks it into the
// Space profile's own folder as Extensions/<id>/<version> and loads that copy. The tests pack their own files from the
// fixture with a key made here, since a test instance never reaches the Chrome Web Store.

const work = join(runDir, "packed");
const key = packKey();
const zipped = chromeID("zip:Hush Zipped");
const file = (name: string, bytes: Uint8Array) => {
  const path = join(work, name);
  writeFileSync(path, bytes);
  return path;
};
const install = (file: string) => hush.call("debug.extension", { file });
const actionOf = (s: any, id: string) => s.extensions.actions.find((a: any) => a.id === id);
const holders = () => readdirSync(join(hush.dir, "User Data")).map(profile => join(hush.dir, "User Data", profile, "Extensions")).filter(dir => existsSync(dir));
// Each copy Hush holds as <id>/<version>, once per profile, and anything else an install or a removal left there by its own name.
const copies = () => holders().flatMap(dir => readdirSync(dir).flatMap(entry =>
  /^[a-p]{32}$/.test(entry) ? readdirSync(join(dir, entry)).map(version => `${entry}/${version}`) : [entry])).sort();
const copiesAre = async (want: string[]) => {
  await until(`the copies to be ${want.join(", ") || "gone"}`, () => copies().join() === [...want].sort().join()).catch(() => {});
  expect(copies()).toEqual([...want].sort());
};
const relaunch = async (meanwhile?: () => void) => {
  const quit = await hush.quit();
  expectQuit(quit);
  meanwhile?.();
  hush = await Hush.launch("extensions", { args: launchArgs, env: launchEnv, dir: hush.dir });
};
// A Remove ask shows on the shown tab only, so the list page the session brought back comes to the front.
const listInFront = async () => {
  const back = await hush.waitFor("the list's tab", s => s.tabs.general?.open.some((t: any) => t.url?.includes("://extensions")));
  await hush.click(...center(row(back, back.tabs.general.open.find((t: any) => t.url?.includes("://extensions")).id).frame));
  await hush.waitFor("chrome://extensions in front", s => s.page?.url?.includes("://extensions") && !s.page.loading);
  manager = await hush.waitForPage("chrome://extensions", p => p.url().includes("://extensions"), 8000);
  await manager.waitForLoadState();
};
const keptFile = (id: string) => join(hush.dir, "extension-files", id);

test("a .crx installs under the id of its key with its icon in the row, runs no shell function from Hush's environment, and the same version again changes nothing", async () => {
  mkdirSync(work, { recursive: true });
  const crx = file("v1.crx", crx3(readFileSync(zipFolder(folder, work, "v1")), key));
  expect(await install(crx)).toEqual({ ok: true, id: key.id, name: "Hush Verify", version: "1.0", outcome: "installed" });
  id = key.id;
  const shown = await hush.waitFor("the icon", s => action(s)?.shown);
  expect(action(shown)).toMatchObject({ name: "Hush Verify Action", pinned: 0, enabled: true, icon: true });
  await copiesAre([`${id}/1.0`]);
  const held = join(holders().find(dir => existsSync(join(dir, id)))!, id, "1.0");
  expect(readdirSync(held).sort()).toEqual(readdirSync(folder).sort());
  // The popup's page comes out of Hush's copy, under the id the key gives.
  const opened = await openPopup(() => hush.click(...center(action(shown).frame)));
  expect(opened.extensions.popup.url).toBe(`chrome-extension://${id}/popup.html`);
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);
  expect(existsSync(shellMarker)).toBe(false);

  const made = statSync(held).ino;
  expect(await install(crx)).toEqual({ ok: true, id, name: "Hush Verify", version: "1.0", outcome: "same" });
  expect(statSync(held).ino).toBe(made);
  // The unpacked file's folder goes off the main thread, so it can still be there when the install answers.
  await copiesAre([`${id}/1.0`]);
  expect(action(await hush.state())).toMatchObject({ pinned: 0, enabled: true });
});

test("a newer version takes the old one's place, and the icon stays where the user put it", async () => {
  await hush.menu(...center(action(await hush.state()).frame), "Unpin");
  await hush.waitFor("the icon in the puzzle list", s => action(s)?.pinned === null);
  const newer = zipFolder(folder, work, "v1.1", { manifest: m => { m.version = "1.1"; m.action.default_title = "Hush Verify Newer"; } });
  expect(await install(file("v1.1.crx", crx3(readFileSync(newer), key)))).toEqual({ ok: true, id, name: "Hush Verify", version: "1.1", outcome: "updated" });
  const updated = await hush.waitFor("the new version's action", s => action(s)?.name === "Hush Verify Newer");
  expect(action(updated)).toMatchObject({ pinned: null, shown: false, enabled: true });
  await copiesAre([`${id}/1.1`]);
});

// Each compile of a block list writes a new file, so a list with the same inode and time after a relaunch wasn't compiled again.
const listFiles = () => readdirSync(join(hush.dir, "User Data")).flatMap(profile => {
  const dir = join(hush.dir, "User Data", profile, "WebExtensions");
  return existsSync(dir) ? readdirSync(dir).map(entry => join(dir, entry, "DeclarativeNetRequestContentRuleList.data")).filter(path => existsSync(path)) : [];
});
const blockLists = () => listFiles().map(path => `${path.slice(hush.dir.length)} ${statSync(path).ino} ${statSync(path).mtimeMs}`).sort();
// WebKit compiles a list again only when this hash of its translated rules changes, so the same hash after a relaunch means it kept the last compile's rules.
const blockHashes = () => listFiles().map(path => Bun.spawnSync(["plutil", "-extract", "LastLoadedDeclarativeNetRequestHash", "raw", join(path, "..", "State.plist")])
  .stdout.toString().trim()).sort();
const blocks = async () => {
  const started = await hush.call("task.start", { name: "blocks", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(fixtures.url("/hello"));
  const answer = await page.evaluate(() => fetch("/hello?hush-blocked").then(r => r.status, () => "blocked"));
  await hush.call("task.end", { name: "blocks" });
  return answer;
};

test("a relaunch loads the extension from Hush's copy, and an extension's block list from its last compile", async () => {
  const rules = join(work, "block-list");
  mkdirSync(rules, { recursive: true });
  writeFileSync(join(rules, "manifest.json"), JSON.stringify({ manifest_version: 3, name: "Hush Block List", version: "1.0",
    permissions: ["declarativeNetRequest"], declarative_net_request: { rule_resources: [{ id: "base", enabled: true, path: "rules.json" }] } }));
  writeFileSync(join(rules, "rules.json"), JSON.stringify([{ id: 1, priority: 1, action: { type: "block" },
    condition: { urlFilter: "hush-blocked", resourceTypes: ["xmlhttprequest"] } }]));
  const blocker = (await hush.call("debug.extension", { path: rules })).id;
  await until("the block list's first compile", () => blockLists().length === 1);
  expect(await blocks()).toBe("blocked");
  const compiled = blockLists();
  const hashed = blockHashes();
  expect(hashed).toEqual([expect.stringMatching(/^[0-9A-F]{40}-\d+$/)]);

  await relaunch();
  const back = await hush.waitFor("the extension back", s => action(s)?.name === "Hush Verify Newer");
  expect(action(back)).toMatchObject({ pinned: null, enabled: true });
  expect(await has("general")).toBe(true);
  expect(copies()).toEqual([`${id}/1.1`]);
  // The Space still has the extension, so the file Hush kept for All Spaces is still there.
  expect(readFileSync(keptFile(id)).equals(readFileSync(join(work, "v1.1.crx")))).toBe(true);
  expect(await blocks()).toBe("blocked");
  expect(blockHashes()).toEqual(hashed);
  expect(blockLists()).toEqual(compiled);
  await listInFront();

  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), blocker).catch(() => {});
  const leaving = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Block List”?");
  await hush.click(...center(leaving.permission.allow));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  await until("the block list gone", async () => !(await hush.call("debug.extensions", { space: "general" })).list.some((x: any) => x.id === blocker));
  expect(await blocks()).toBe(200);
});

test("a .zip with no key gets its id from its name, and one that holds the key in a folder takes the .crx's place", async () => {
  // Finder's Compress leaves a __MACOSX folder beside the files, which stays out of the copy.
  const plain = zipFolder(folder, work, "plain", {
    manifest: m => { m.name = "Hush Zipped"; m.action.default_title = "Hush Zipped Action"; },
    change: copy => { mkdirSync(join(copy, "__MACOSX")); writeFileSync(join(copy, "__MACOSX/._manifest.json"), "fork"); },
  });
  expect(await install(plain)).toEqual({ ok: true, id: zipped, name: "Hush Zipped", version: "1.0", outcome: "installed" });
  const shown = await hush.waitFor("the zip's icon", s => actionOf(s, zipped)?.shown);
  expect(actionOf(shown, zipped)).toMatchObject({ name: "Hush Zipped Action", enabled: true, icon: true });
  const held = join(holders().find(dir => existsSync(join(dir, zipped)))!, zipped, "1.0");
  expect(readdirSync(held).sort()).toEqual(readdirSync(folder).sort());

  const keyed = zipFolder(folder, work, "keyed", { wrap: true, manifest: m => { m.key = key.der.toString("base64"); m.version = "2.0"; } });
  expect(await install(keyed)).toEqual({ ok: true, id, name: "Hush Verify", version: "2.0", outcome: "updated" });
  await hush.waitFor("the keyed zip's action", s => action(s)?.name === "Hush Verify Action");
  await copiesAre([`${id}/2.0`, `${zipped}/1.0`]);
});

test("a cut file, an old CRX2, a link and a missing manifest each fail with their reason and leave nothing behind", async () => {
  const whole = readFileSync(join(work, "v1.crx"));
  const before = copies();
  const refused = async (path: string, error: string, said: string) => {
    expect(await install(path)).toEqual({ ok: false, error, said });
    expect(copies()).toEqual(before);
  };
  await refused(file("cut.crx", whole.subarray(0, 200)), "truncated", "That file is cut short");
  await refused(file("cut-archive.crx", whole.subarray(0, whole.length - 30)), "badArchive", "That file's archive is cut short or damaged");
  await refused(file("old.crx", crx2(readFileSync(join(work, "v1.zip")))), "crx2", "That file uses the old CRX2 format");
  await refused(zipFolder(folder, work, "link", { change: copy => symlinkSync("manifest.json", join(copy, "alias.json")) }),
    "link", "That file holds a link, which Hush won't unpack");
  await refused(zipFolder(folder, work, "bare", { change: copy => rmSync(join(copy, "manifest.json")) }), "noManifest", "That file has no manifest.json");
  await refused(zipFolder(folder, work, "unversioned", { manifest: m => { m.version = "../1"; } }),
    "badVersion", "That file's manifest names no version Chrome would take");
  await refused(zipFolder(folder, work, "nested", { manifest: m => { m.nested = JSON.parse('{"a":'.repeat(500) + "1" + "}".repeat(500)); } }),
    "badManifest", "That file's manifest.json can't be read");
  await refused(file("notes.zip", Buffer.from("not an archive")), "unknownKind", "That file isn't a CRX or a ZIP");
  await refused(join(work, "missing.crx"), "unreadable", "That file can't be read");
  const still = (await hush.call("debug.extensions", { space: "general" })).list.map((e: any) => e.id).sort();
  expect(still).toEqual([id, zipped].sort());
  expect(action(await hush.state())).toMatchObject({ name: "Hush Verify Action", enabled: true });
  // A refused file's log line names the reason and never the file.
  expect(hush.log()).toContain("extension file refused: crx2");
  expect(hush.log()).not.toContain("old.crx");
});

test("Install From File on the list asks for a file and installs it with a toast, and a refused file says why on the page", async () => {
  const note = noteOf;
  await developer(true);
  const pick = async (path: string) => {
    await hush.call("debug.openPanel", { paths: [path] });
    await press(manager, keyed("file"));
  };
  const told = async (said: string, path: string) => {
    const s = await hush.waitFor(`the toast ${said}`, s => s.toast.shown && s.toast.text === said);
    expect(s.savePanels.at(-1)).toMatchObject({ kind: "open", path, multiple: false, folders: false });
    expect(await note()).toBe("");
    return s;
  };
  const newer = zipFolder(folder, work, "plain-1.2", { manifest: m => { m.name = "Hush Zipped"; m.version = "1.2"; m.action.default_title = "Hush Zipped Action"; } });
  await pick(newer);
  expect((await told("Updated Hush Zipped to 1.2", newer)).toast.icon).toBe("checkmark.circle");
  await hush.capture("extension-file-updated");
  await copiesAre([`${id}/2.0`, `${zipped}/1.2`]);
  await pick(newer);
  expect((await told("Hush Zipped 1.2 is already installed", newer)).toast.icon).toBe("info.circle");

  await pick(join(work, "old.crx"));
  await until("the note", async () => await note() !== "");
  expect(await note()).toBe("That file uses the old CRX2 format. Nothing was added.");
  expect((await hush.state()).toast.text).not.toContain("CRX2");
  await lookBoth("extension-file-refused");
  await copiesAre([`${id}/2.0`, `${zipped}/1.2`]);
});

// The Web Store: WebKit has no store, so Hush's list takes a store link or an id, downloads the
// extension's packed file, asks the user with the file's own name and permissions, and installs it the way it installs a picked file.
const storeKey = packKey();
test("Add From Web Store takes a link or an id, asks before anything installs, and says on the page why a download failed", async () => {
  const stored = storeKey.id;
  const zip = zipFolder(folder, work, "stored", { manifest: m => { m.name = "Hush Stored"; m.version = "3.0"; m.action.default_title = "Hush Stored Action"; } });
  const crx = file("stored.crx", crx3(readFileSync(zip), storeKey));
  storeAnswers.set(stored, { file: crx });
  const link = `https://chromewebstore.google.com/detail/hush-stored/${stored}?hl=en`;
  const downloads = join(hush.dir, "store-downloads");
  const before = copies();
  const note = noteOf;
  await developer(true);
  const field = () => manager.evaluate(() => {
    const link = document.querySelector("form.link input") as HTMLInputElement | null;
    return { shown: link !== null, focused: link !== null && document.activeElement === link, text: link?.value ?? "", off: link?.disabled ?? false };
  });
  const open = async () => {
    if (!(await field()).shown) await press(manager, keyed("link"));
    await until("the field", async () => (await field()).shown && (await field()).focused);
  };
  const send = async (text: string) => {
    await open();
    await manager.evaluate(text => { (document.querySelector("form.link input") as HTMLInputElement).value = text; }, text);
    await hush.key("return");
  };
  const asked = () => hush.waitFor("the add prompt", s => s.permission?.title === "Add “Hush Stored”?");
  const here = async () => (await hush.call("debug.extensions", { space: "general" })).list.some((e: any) => e.id === stored);

  expect(await manager.evaluate(() => [...document.querySelectorAll(".hd button, .hd a")].map(b => b.textContent)))
    .toEqual(["Load Unpacked", "Install From File", "Add by Link or ID", "Find Extensions"]);
  expect((await field()).shown).toBe(false);
  await open();
  expect(await manager.evaluate(() => (document.querySelector("form.link input") as HTMLInputElement).placeholder)).toBe("Web Store link or extension ID");
  await lookBoth("extension-store-field");
  // Return on an empty field asks for nothing, and Escape puts the field away.
  await hush.key("return");
  await hush.key("escape");
  await until("the field gone", async () => !(await field()).shown);
  expect(storeAsks).toEqual([]);

  await send(link);
  const first = await asked();
  expect(first.permission).toMatchObject({
    lines: ["Read and change all your data on all websites", "Communicate with cooperating native applications"],
    buttons: ["Cancel", "Add Extension"], everywhere: { on: true },
  });
  // Nothing installs before the answer: the file waits in its own folder and the field waits with it.
  expect(readdirSync(downloads)).toEqual([`${stored}.crx`]);
  expect(await here()).toBe(false);
  expect(copies().filter(copy => /^[a-p]{32}\//.test(copy))).toEqual(before);
  expect(await field()).toMatchObject({ shown: true, off: true });
  await lookBoth("extension-store-ask");
  await hush.click(...center(first.permission.deny));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  await until("the field gone", async () => !(await field()).shown);
  expect(await note()).toBe("");
  expect(await here()).toBe(false);
  await copiesAre(before);
  expect(existsSync(downloads)).toBe(false);
  expect(existsSync(keptFile(stored))).toBe(false);
  expect(hush.log()).toContain(`store extension not added: ${stored}`);
  expect(storeAsks).toHaveLength(1);
  expect(Object.fromEntries(storeAsks[0].query)).toMatchObject({ response: "redirect", acceptformat: "crx3", x: `id=${stored}&uc` });
  expect(storeAsks[0].query.get("prodversion")).toMatch(/^\d+(\.\d+){3}$/);
  // The request carries no cookie and doesn't name this browser.
  expect(storeAsks[0].cookie).toBeNull();
  expect(storeAsks[0].agent).not.toMatch(/hush/i);

  // A bare id typed into the field asks for the same file.
  await open();
  await hush.type(stored);
  // The page takes each key in its own process, so the last ones land after the call returns.
  await until("the typed id", async () => (await field()).text === stored).catch(() => {});
  expect((await field()).text).toBe(stored);
  await hush.key("return");
  const from = hush.log().length;
  await allowHere(await asked());
  await until("the add", () => hush.log().slice(from).includes(`extension file installed: ${stored} `));
  // Chromium shows a new extension's icon with no toast, so a one-Space add toasts nothing.
  const added = await hush.waitFor("its icon", s => actionOf(s, stored)?.shown);
  expect(added.toast.shown ? added.toast.text : null).toBeNull();
  await copiesAre([...before, `${stored}/3.0`]);
  expect(readFileSync(keptFile(stored)).equals(readFileSync(crx))).toBe(true);
  await until("the row and the field gone", async () => !(await field()).shown
    && await manager.evaluate(() => [...document.querySelectorAll(".row .nm a")].some(n => n.textContent === "Hush Stored")));
  expect(await note()).toBe("");
  expect(existsSync(downloads)).toBe(false);
  expect(shares()).toEqual({ removals: {}, shared: [] });

  // A download that fails says why under the header, keeps the field for another try and installs nothing.
  const [none, page, other, away] = ["none", "page", "other", "away"].map(name => chromeID(`store:${name}`));
  storeAnswers.set(none, { status: 204 });
  storeAnswers.set(page, { body: "<!doctype html><title>Sign in</title>" });
  storeAnswers.set(other, { file: crx });
  storeAnswers.set(away, { redirect: `http://localhost:${store.port}/files/${encodeURIComponent(crx)}` });
  const toast = (await hush.state()).toast.text;
  const refused = async (text: string, said: string) => {
    await send(text);
    await until(`the note ${said}`, async () => await note() === `${said}. Nothing was added.` && !(await field()).off);
    expect(await field()).toMatchObject({ shown: true, focused: true, text });
    const s = await hush.state();
    expect(s.permission).toBeNull();
    expect(s.toast.text).toBe(toast);
    expect(existsSync(downloads)).toBe(false);
  };
  await refused(none, "The Chrome Web Store has no version of that extension for this browser");
  await lookBoth("extension-store-refused");
  await refused(`https://chromewebstore.google.com/detail/a-page/${page}`, "The Chrome Web Store sent something that isn't an extension");
  await refused(chromeID("store:missing"), "The Chrome Web Store has no extension with that ID");
  await refused(other, "The Chrome Web Store sent another extension");
  await refused(away, "The download left its secure connection");
  const sent = storeAsks.length;
  await refused(`https://example.com/detail/hush-stored/${stored}`, "That link isn't to the Chrome Web Store");
  await refused("hush stored", "That isn't a Web Store link or an extension ID");
  // A lent tab is in Claude's hands, so its field starts no download.
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend", s => s.lends.length === 1);
  await send(stored);
  await until("the lent tab's note", async () => await note() === "A tab lent to Claude adds no extensions. Nothing was added.");
  expect((await hush.state()).permission).toBeNull();
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend over", s => s.lends.length === 0);
  expect(storeAsks).toHaveLength(sent);
  await copiesAre([...before, `${stored}/3.0`]);
  // A store line in the log names an id, a reason and a byte count, and never a link or a name.
  const lines = hush.log().match(/store (?:fetch|extension)[^\n]*/g) ?? [];
  for (const line of lines) {
    expect(line).toMatch(/^store (fetch: [a-p]{32} \d+ bytes|fetch failed: [a-p]{32} [A-Za-z0-9]+ after \d+ bytes|extension not added: [a-p]{32}|fetch for [a-p]{32} brought [a-p]{32}, so nothing installs)$/);
  }
  expect(lines).toContain(`store fetch failed: ${none} noVersion after 0 bytes`);
  expect(lines).toContain(`store fetch failed: ${page} notPacked after ${"<!doctype html><title>Sign in</title>".length} bytes`);
  expect(lines).toContain(`store fetch failed: ${away} insecure after 0 bytes`);
  expect(lines).toContain(`store fetch for ${other} brought ${stored}, so nothing installs`);

  // With All Spaces on, the same file goes on to each other Space from the copy Hush kept.
  await send(stored);
  await hush.click(...center((await hush.waitFor("the switch on", s => s.permission?.everywhere?.on === true)).permission.allow));
  await hush.waitFor("the toast", s => s.toast.text === "Added Hush Stored to all Spaces");
  expect(shares().shared).toEqual([{ id: stored, name: "Hush Stored", path: keptFile(stored), except: [] }]);
  const others = ["campus", "office", "personal"];
  const spaceHolds = (space: string, want: boolean) => until(`${space} ${want ? "to get" : "to lose"} the store's extension`,
    async () => (await hush.call("debug.extensions", { space })).list.some((e: any) => e.id === stored) === want);
  await spaceHolds("campus", true);

  // Remove from every Space takes each copy, and the kept file goes with the last one.
  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), stored).catch(() => {});
  const leaving = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Stored”?");
  expect(leaving.permission.everywhere).toBeNull();
  await hush.click(...center(leaving.permission.allow));
  await hush.waitFor("the toast", s => s.toast.text === "Removed Hush Stored" && !actionOf(s, stored));
  for (const space of others) await spaceHolds(space, false);
  await copiesAre(before);
  await until("the kept file gone", () => !existsSync(keptFile(stored)));
  await until("the removals to leave the file", () => Object.keys(shares().removals).length === 0);
  expect(shares()).toEqual({ removals: {}, shared: [] });
  // The other extensions are still installed, so their kept files stay.
  expect(readdirSync(join(hush.dir, "extension-files")).sort()).toEqual([id, zipped].sort());
});

// Add to Hush: the store's own Add button does nothing in WebKit, so on a store item page the address pill
// offers the same add the list's field runs, and Extensions > Add Extension to Hush does what a click on it does.
test("a store item page offers Add to Hush in the address pill, which asks and installs like the list, dims once the extension is here and toasts a failure", async () => {
  const stored = storeKey.id;
  const item = (name: string, id: string) => `http://127.0.0.1:${store.port}/store/detail/${name}/${id}`;
  const offer = (s: any) => s.toolbar.store;
  const command = (r: any) => r?.kind === "command" && r.title === "Add Extension to Hush";
  const typed = async () => {
    await hush.key("t", "cmd");
    await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
    await hush.type("add ext");
    await hush.waitFor("the typed text", s => s.commandBar.text === "add ext" && s.commandBar.rows.length > 0);
  };
  const unlisted = async () => {
    await typed();
    await Bun.sleep(300);
    expect((await hush.state()).commandBar.rows.some(command)).toBe(false);
    await hush.key("escape");
    await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  };
  expect(offer(await hush.state()).shown).toBe(false);
  await hush.newTab(item("hush-stored", stored));
  const landed = await hush.waitFor("the store page", s => s.page?.title === "hush-stored, a stand-in store page" && !s.page.loading);
  const page = landed.tabs.general.active;
  const before = copies();
  const here = async () => (await hush.call("debug.extensions", { space: "general" })).list.some((e: any) => e.id === stored);
  const asked = () => hush.waitFor("the add prompt", s => s.permission?.title === "Add “Hush Stored”?");
  const ready = await hush.waitFor("the offer", s => offer(s).shown && offer(s).enabled);
  expect(offer(ready)).toMatchObject({ title: "Add to Hush", label: "Add this extension to Hush", compact: false });
  // It ends the address pill, the way the zoom badge does.
  const at = offer(ready).frame, pill = ready.toolbar.pill;
  expect(at).toMatchObject({ x: pill.x + pill.w - 6 - at.w, y: pill.y + 5, h: 20 });
  expect(ready.toolbar.field.x + ready.toolbar.field.w).toBe(at.x - 8);
  expect(ready.tips).toContainEqual(["Add to Hush", "Add this extension to Hush"]);
  await lookBoth("extension-offer");

  const sent = storeAsks.length;
  await hush.click(...center(at));
  const first = await asked();
  expect(first.permission).toMatchObject({
    lines: ["Read and change all your data on all websites", "Communicate with cooperating native applications"],
    buttons: ["Cancel", "Add Extension"], everywhere: { on: true },
  });
  // The offer keeps its place and dims while the add runs, and a click on it starts no second download.
  expect(offer(first)).toMatchObject({ shown: true, enabled: false, title: "Add to Hush", label: "Hush is adding an extension", frame: at });
  await hush.click(...center(at));
  await lookBoth("extension-offer-asking");
  expect(storeAsks).toHaveLength(sent + 1);
  expect(await here()).toBe(false);
  await hush.click(...center(first.permission.deny));
  const back = await hush.waitFor("the offer back", s => s.permission === null && offer(s).enabled);
  expect(offer(back)).toMatchObject({ title: "Add to Hush", frame: at });
  expect(await here()).toBe(false);
  await copiesAre(before);

  await hush.click(...center(at));
  await allowHere(await asked());
  const added = await hush.waitFor("the offer spent", s => offer(s).title === "Added to Hush" && !offer(s).enabled);
  expect(offer(added)).toMatchObject({ shown: true, title: "Added to Hush", label: "This extension is already in this Space" });
  expect(added.tips).toContainEqual(["Added to Hush", "This extension is already in this Space"]);
  await hush.waitFor("its icon", s => actionOf(s, stored)?.shown);
  await copiesAre([...before, `${stored}/3.0`]);
  await lookBoth("extension-offer-added");
  // The extension is here, so a click on the dim offer and the command both do nothing.
  await hush.click(...center(offer(await hush.state()).frame));
  await unlisted();
  expect(storeAsks).toHaveLength(sent + 2);
  expect((await hush.state()).permission).toBeNull();

  // A download that fails says why in a toast, since a store page has no line of its own for it.
  const gone = chromeID("store:offer");
  await hush.newTab(item("gone", gone));
  const other = await hush.waitFor("the second store page", s => s.page?.title === "gone, a stand-in store page" && offer(s).shown && offer(s).enabled);
  await hush.click(...center(offer(other).frame));
  const failed = await hush.waitFor("the failure's toast", s => s.toast.shown && s.toast.text === "The Chrome Web Store has no extension with that ID. Nothing was added.");
  expect(failed.toast.icon).toBe("exclamationmark.triangle");
  expect(failed.permission).toBeNull();
  await lookBoth("extension-offer-failed");
  await hush.waitFor("the offer back", s => offer(s).enabled);
  // The command does what the click does.
  storeAnswers.set(gone, { status: 204 });
  await typed();
  let bar = await hush.waitFor("the command", s => s.commandBar.rows.some(command));
  expect(bar.commandBar.rows.find(command).detail).toBe("Extensions");
  for (let i = 0; i < 8 && !command(bar.commandBar.rows[bar.commandBar.selected]); i++) {
    await hush.key("down");
    bar = await hush.state();
  }
  await hush.key("return");
  await hush.waitFor("the command's toast", s => s.toast.shown && s.toast.text === "The Chrome Web Store has no version of that extension for this browser. Nothing was added.");
  expect(hush.log()).toContain(`store fetch failed: ${gone} noVersion after 0 bytes`);

  // A lent tab is in Claude's hands, so it gets no offer and no command.
  await hush.waitFor("the offer back", s => offer(s).enabled);
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend", s => s.lends.length === 1 && !offer(s).shown);
  await unlisted();
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend over", s => s.lends.length === 0 && offer(s).shown && offer(s).enabled);
  // A page under the store that names no extension offers nothing.
  await hush.open(`http://127.0.0.1:${store.port}/store/detail/gone`);
  await hush.waitFor("a page with no id", s => s.page?.url?.endsWith("/store/detail/gone") && !s.page.loading && !offer(s).shown);

  await hush.key("w", "cmd");
  await hush.waitFor("the first store page", s => s.tabs.general.active === page && offer(s).title === "Added to Hush");
  await hush.key("w", "cmd");
  await hush.waitFor("the offer gone", s => s.tabs.general.active !== page && !offer(s).shown);
  await listInFront();
  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), stored).catch(() => {});
  await hush.click(...center((await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Stored”?")).permission.allow));
  await hush.waitFor("its icon gone", s => !actionOf(s, stored) && s.permission === null);
  await copiesAre(before);
  await until("the kept file gone", () => !existsSync(keptFile(stored)));
});

// WebKit never updates an extension, so Hush asks the store which versions exist and takes or holds each one itself.
const updateKey = packKey();
let beforeUpdates: string[] = [];
const updatedFile = (version: string, more: string[] = []) => {
  const zip = zipFolder(folder, work, `updated-${version}`, {
    manifest: m => {
      m.name = "Hush Updated";
      m.version = version;
      m.action.default_title = "Hush Updated Action";
      m.permissions = ["nativeMessaging", "storage", ...more];
    },
    // The first version to run leaves a mark in the extension's storage, and each version writes its own number beside the mark it finds.
    change: copy => writeFileSync(join(copy, "cs.js"), `(async () => {
  const version = chrome.runtime.getManifest().version;
  const had = await chrome.storage.local.get("mark");
  if (!had.mark) await chrome.storage.local.set({ mark: "set by " + version });
  document.documentElement.dataset.hushUpdated = version + ", " + (await chrome.storage.local.get("mark")).mark;
})();
`),
  });
  return file(`updated-${version}.crx`, crx3(readFileSync(zip), updateKey));
};
const updateState = () => JSON.parse(readFileSync(join(hush.dir, "extension-updates.json"), "utf8"));
const updateOthers = ["campus", "office", "personal"];
const spaceHoldsUpdated = (space: string, want: boolean) => until(`${space} ${want ? "to get" : "to lose"} the updated extension`,
  async () => (await hush.call("debug.extensions", { space })).list.some((e: any) => e.id === updateKey.id) === want);
const versionsOf = (id: string) => copies().filter(copy => copy.startsWith(`${id}/`)).map(copy => copy.slice(33));

test("Check Now takes a version that asks for nothing new in every Space with its storage kept, and one that asks for more waits for Update and the user's yes", async () => {
  const upd = updateKey.id;
  const [v10, v11, v12] = [updatedFile("1.0"), updatedFile("1.1"), updatedFile("1.2", ["tabs"])];
  beforeUpdates = copies();
  const note = noteOf;
  // The list verb is what the page draws from, so the row's facts are read from it and the page's own controls are clicked.
  const rowOf = async () => {
    const found = (await post({ verb: "list" })).rows.find((e: any) => e.id === upd);
    return found ? { name: found.name, version: found.version, update: found.update } : null;
  };
  const granted = async () => (await post({ verb: "list" })).rows.find((e: any) => e.id === upd).permissions;
  const check = async () => {
    await toList();
    await press(manager, keyed("check"));
  };
  const buttons = () => manager.evaluate(() => [...document.querySelectorAll(".card .acts button")].map(b => b.textContent));
  // The line under the title reads the engine's last check, so a page that has just loaded says the state the engine is in.
  const statusIs = async (want: RegExp) => {
    let text = "";
    await until(`the status ${want}`, async () => {
      await manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
      text = await manager.evaluate(() => document.querySelector(".sub")?.firstElementChild?.textContent ?? "");
      return want.test(text);
    }).catch(error => { throw new Error(`${error.message}, the page says "${text}"`); });
  };
  let marks = 0;
  const marked = async (want: string) => {
    const tag = `?mark=${++marks}`;
    await hush.newTab(fixtures.url("/second") + tag);
    const page = await hush.waitForPage("the marked page", p => p.url().endsWith(tag));
    await page.waitForFunction(want => document.documentElement.dataset.hushUpdated === want, want, { timeout: 8000 }).catch(() => {});
    expect(await page.evaluate(() => document.documentElement.dataset.hushUpdated)).toBe(want);
    await hush.key("w", "cmd");
    await hush.waitFor("the list in front again", s => s.page?.url?.includes("://extensions"));
  };
  const toastGone = () => hush.waitFor("the toast gone", s => !s.toast.shown);

  // The launch found nothing from the store, so it asked the store nothing.
  expect(updateAsks).toEqual([]);
  storeAnswers.set(upd, { file: v10 });
  storeVersions.set(upd, "1.0");
  manager.evaluate(text => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "store", text }), upd).catch(() => {});
  const add = await hush.waitFor("the add prompt", s => s.permission?.title === "Add “Hush Updated”?");
  await hush.click(...center((await hush.waitFor("the switch on", s => s.permission?.everywhere?.on === true)).permission.allow));
  await hush.waitFor("the toast", s => s.toast.text === "Added Hush Updated to all Spaces");
  for (const space of updateOthers) await spaceHoldsUpdated(space, true);
  await until("a copy in each Space", () => versionsOf(upd).join() === "1.0,1.0,1.0,1.0").catch(() => {});
  expect(versionsOf(upd)).toEqual(["1.0", "1.0", "1.0", "1.0"]);
  await hush.waitFor("its icon", s => actionOf(s, upd)?.shown);
  await marked("1.0, set by 1.0");
  // A file the user installed by hand that names the store as its update address is checked too, and one with no such address never is.
  const linkedKey = packKey(), linked = linkedKey.id;
  const linkedZip = zipFolder(folder, work, "linked", { manifest: m => {
    m.name = "Hush Linked";
    m.version = "5.0";
    m.action.default_title = "Hush Linked Action";
    m.update_url = "https://clients2.google.com/service/update2/crx";
  } });
  expect(await install(file("linked.crx", crx3(readFileSync(linkedZip), linkedKey)))).toMatchObject({ ok: true, id: linked, version: "5.0", outcome: "installed" });
  // A new extension pins before the others, so the place an update has to keep is read after it.
  const place = actionOf(await hush.waitFor("the linked icon", s => actionOf(s, linked)?.shown), upd).pinned;
  expect(await rowOf()).toEqual({ name: "Hush Updated", version: "1.0", update: null });

  // A version that asks for nothing new goes into every Space that holds the extension, with no question.
  storeVersions.set(upd, "1.1");
  storeAnswers.set(upd, { file: v11 });
  let fetched = storeAsks.length;
  await check();
  const done = await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Updated to 1.1");
  expect(done.toast.icon).toBe("checkmark.circle");
  expect(done.permission).toBeNull();
  // Hush deletes an old version's folder in the background, so it can still be there after the toast.
  await until("the old version gone", () => versionsOf(upd).join() === "1.1,1.1,1.1,1.1").catch(() => {});
  expect(versionsOf(upd)).toEqual(["1.1", "1.1", "1.1", "1.1"]);
  expect(readFileSync(keptFile(upd)).equals(readFileSync(v11))).toBe(true);
  expect(storeAsks).toHaveLength(fetched + 1);
  // The check names each store extension's id and version and nothing else, with no cookie and no word of this browser.
  expect(updateAsks).toHaveLength(1);
  expect([...updateAsks[0].asked].sort()).toEqual([`id=${linked}&v=5.0&uc`, `id=${upd}&v=1.0&uc`].sort());
  expect(updateAsks[0].cookie).toBeNull();
  expect(updateAsks[0].agent).not.toMatch(/hush/i);
  expect(updateState()).toMatchObject({ failures: 0, waiting: {}, kept: { [upd]: "1.1" }, approved: {} });
  await statusIs(/^\d+ in General\. All up to date, checked today at /);
  expect(hush.log()).toContain(`extension update check: ${linked} answered error-unknownApplication`);
  // The new version is the same extension: its id, its place in the row and what it stored.
  expect(actionOf(await hush.state(), upd)).toMatchObject({ pinned: place, shown: true, enabled: true });
  await until("the new version in the row", async () => (await rowOf())?.version === "1.1");
  expect(await note()).toBe("");
  await marked("1.1, set by 1.0");
  for (const dir of holders()) {
    const record = JSON.parse(readFileSync(join(dir, "../web-extensions.json"), "utf8")).extensions.find((e: any) => e.id === upd);
    expect(record).toMatchObject({ store: true, pinned: true });
  }

  // A version that asks for more installs nothing: the row says so and offers Update.
  storeVersions.set(upd, "1.2");
  storeAnswers.set(upd, { file: v12 });
  await toastGone();
  fetched = storeAsks.length;
  await check();
  const waits = await hush.waitFor("the waiting toast", s => s.toast.shown && s.toast.text === "1 extension has an update that needs your OK");
  expect(waits.toast.icon).toBe("info.circle");
  expect(waits.permission).toBeNull();
  await statusIs(/^\d+ in General\. 1 update waits for you\.$/);
  await hush.hover(...center(waits.toast.frame));
  await until("the waiting row", async () => (await rowOf())?.update === "1.2");
  expect(await rowOf()).toEqual({ name: "Hush Updated", version: "1.1", update: "1.2" });

  expect(versionsOf(upd)).toEqual(["1.1", "1.1", "1.1", "1.1"]);
  expect(readFileSync(keptFile(upd)).equals(readFileSync(v11))).toBe(true);
  expect(updateState()).toMatchObject({ waiting: { [upd]: "1.2" }, kept: { [upd]: "1.1" }, approved: {} });
  expect(await granted()).not.toContain("tabs");
  // A toast at the top of the page ends above the header's buttons.
  const held = await hush.state(), header = await box(manager, ".hd");
  expect(held.toast).toMatchObject({ shown: true, held: true });
  expect(held.toast.frame.y + held.toast.frame.h).toBeLessThanOrEqual(held.sidebar.card.y + header.y);
  await lookBoth("extension-update-waiting");
  await hush.hover(held.toast.frame.x, held.toast.frame.y + 300);
  await toastGone();
  // The next check finds the same version waiting, so it downloads nothing again.
  await check();
  await hush.waitFor("the waiting toast again", s => s.toast.shown && s.toast.text === "1 extension has an update that needs your OK");
  expect(updateAsks).toHaveLength(3);
  expect(storeAsks).toHaveLength(fetched + 1);

  // Update asks with only the line the new version adds, and Cancel installs nothing.
  await toDetail(upd);
  await until("the update card", async () => (await buttons()).join() === "Keep This Version,Update");
  await press(manager, `[data-update="${upd}"]`);
  const ask = await hush.waitFor("the update prompt", s => s.permission?.title === "Update “Hush Updated”?");
  expect(ask.permission).toMatchObject({ lines: ["Read your browsing history"], buttons: ["Cancel", "Update"], everywhere: null });
  await lookBoth("extension-update-ask");
  await hush.click(...center(ask.permission.deny));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  await until("the Update button back", async () => (await buttons()).join() === "Keep This Version,Update");
  expect(versionsOf(upd)).toEqual(["1.1", "1.1", "1.1", "1.1"]);
  expect(hush.log()).toContain(`extension update turned down: ${upd} 1.2`);
  expect(await note()).toBe("");
  // The user's yes covers every Space that holds the extension.
  await press(manager, `[data-update="${upd}"]`);
  await hush.click(...center((await hush.waitFor("the update prompt", s => s.permission?.title === "Update “Hush Updated”?")).permission.allow));
  await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Updated to 1.2" && s.permission === null);
  await until("the new version in every Space", () => versionsOf(upd).join() === "1.2,1.2,1.2,1.2").catch(() => {});
  expect(versionsOf(upd)).toEqual(["1.2", "1.2", "1.2", "1.2"]);
  expect(readFileSync(keptFile(upd)).equals(readFileSync(v12))).toBe(true);
  expect(updateState()).toMatchObject({ waiting: {}, kept: { [upd]: "1.2" }, approved: { [upd]: "1.2" } });
  await until("the row with no update", async () => (await buttons()).length === 0);
  expect(await rowOf()).toEqual({ name: "Hush Updated", version: "1.2", update: null });
  expect(await granted()).toContain("tabs");
  expect(actionOf(await hush.state(), upd)).toMatchObject({ pinned: place, shown: true });
  await marked("1.2, set by 1.0");

  // A check the store fails says why on the page and counts the failure, so the next one waits longer.
  updateStatus = 500;
  await check();
  await until("the failed check's note", async () => await note() === "Hush couldn't check for updates. The Chrome Web Store answered with error 500.");
  updateStatus = 200;
  expect(updateState()).toMatchObject({ failures: 1, kept: { [upd]: "1.2" } });
  expect(versionsOf(upd)).toEqual(["1.2", "1.2", "1.2", "1.2"]);
  // The note belongs to the check that failed, so a page that draws again says the state instead.
  await toDetail(upd);
  await toList();
  await statusIs(/^\d+ in General\. The last check for updates failed, so try again\.$/);
  // An update's line in the log names ids, versions, codes and byte counts, and never a name or an address.
  const lines = hush.log().match(/extension updat[^\n]*/g) ?? [];
  for (const line of lines) {
    expect(line).toMatch(/^extension (update check: \d+ asked, \d+ bytes|update check: [a-p]{32} answered [A-Za-z0-9-]+|update check failed: [A-Za-z0-9]+ after \d+ bytes|update found: [a-p]{32} [0-9.]+ to [0-9.]+|updated: [a-p]{32} [0-9.]+ to [0-9.]+|update waits for the user: [a-p]{32} [0-9.]+ with \d+ more|update turned down: [a-p]{32} [0-9.]+)$/);
  }
  expect(lines).toContain(`extension update found: ${upd} 1.0 to 1.1`);
  expect(lines).toContain(`extension updated: ${upd} 1.1 to 1.2`);
  expect(lines).toContain(`extension update waits for the user: ${upd} 1.2 with 1 more`);
  expect(lines).toContain("extension update check failed: status500 after 0 bytes");

  // Keep This Version declines the one that waits, so a check leaves it alone until a newer one comes.
  const v51 = file("linked-5.1.crx", crx3(readFileSync(zipFolder(folder, work, "linked-5.1", { manifest: m => {
    m.name = "Hush Linked";
    m.version = "5.1";
    m.action.default_title = "Hush Linked Action";
    m.update_url = "https://clients2.google.com/service/update2/crx";
    m.permissions = ["nativeMessaging", "tabs"];
  } })), linkedKey));
  storeVersions.set(linked, "5.1");
  storeAnswers.set(linked, { file: v51 });
  await check();
  await until("the linked version waiting", () => updateState().waiting[linked] === "5.1");
  await toDetail(linked);
  expect(await buttons()).toEqual(["Keep This Version", "Update"]);
  await press(manager, keyed("keep"));
  await until("the version declined", () => updateState().declined?.[linked] === "5.1" && updateState().waiting[linked] === undefined);
  await until("the card gone", async () => (await buttons()).length === 0);
  expect(((await post({ verb: "list" })).rows.find((e: any) => e.id === linked)).update).toBeNull();
  expect(updateState().waiting).not.toHaveProperty(linked);
  expect(updateState().added ?? {}).not.toHaveProperty(linked);
  await toList();
  await statusIs(/^\d+ in General\. All up to date/);
  const [checks, downloads] = [updateAsks.length, storeAsks.length];
  await check();
  await until("the next check", () => updateAsks.length === checks + 1);
  await statusIs(/^\d+ in General\. All up to date, checked today at /);
  expect(storeAsks).toHaveLength(downloads);
  expect(updateState()).toMatchObject({ waiting: {}, declined: { [linked]: "5.1" } });
  expect(updateState().added ?? {}).not.toHaveProperty(linked);

  // A check while the extension is off asks the store nothing about it, so what it kept must survive for the turn on.
  await post({ verb: "toggle", id: linked, on: false });
  await until("the extension off", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === linked)?.enabled === false);
  const [offAsks, offChecked] = [updateAsks.length, updateState().checked];
  await check();
  await until("the check while off", () => updateAsks.length === offAsks + 1 && updateState().checked !== offChecked);
  expect(updateState()).toMatchObject({ waiting: {}, declined: { [linked]: "5.1" } });
  await post({ verb: "toggle", id: linked, on: true });
  await until("the extension on", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === linked)?.enabled === true);
  const onChecked = updateState().checked;
  await check();
  await until("the check after the turn on", () => updateAsks.length === offAsks + 2 && updateState().checked !== onChecked);
  expect(storeAsks).toHaveLength(downloads);
  expect(updateState()).toMatchObject({ waiting: {}, declined: { [linked]: "5.1" } });
  expect(updateState().added ?? {}).not.toHaveProperty(linked);

  const v52 = file("linked-5.2.crx", crx3(readFileSync(zipFolder(folder, work, "linked-5.2", { manifest: m => {
    m.name = "Hush Linked";
    m.version = "5.2";
    m.action.default_title = "Hush Linked Action";
    m.update_url = "https://clients2.google.com/service/update2/crx";
    m.permissions = ["nativeMessaging", "tabs", "webNavigation", "history"];
  } })), linkedKey));
  storeVersions.set(linked, "5.2");
  storeAnswers.set(linked, { file: v52 });
  await check();
  await until("5.2 waiting", () => updateState().waiting[linked] === "5.2");
  const adds: string[] = updateState().added[linked];
  expect(adds.length).toBeGreaterThan(0);
  expect(updateState().declined[linked]).toBe("5.1");
  await statusIs(/^\d+ in General\. 1 update waits for you\.$/);
  expect(((await post({ verb: "list" })).rows.find((e: any) => e.id === linked)).update).toBe("5.2");
  await toDetail(linked);
  await until("the update card", async () => (await buttons()).join() === "Keep This Version,Update");
  const said = () => manager.evaluate(() => [...document.querySelectorAll(".card small.add")].map(small => small.textContent));
  expect(await said()).toEqual(adds);
  await hush.capture("extension-detail-waiting");
  await press(manager, `[data-update="${linked}"]`);
  const ask52 = await hush.waitFor("the update prompt", s => s.permission?.title === "Update “Hush Linked”?");
  expect(ask52.permission.lines).toEqual(adds);
  await hush.click(...center(ask52.permission.allow));
  await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Linked to 5.2");
  await until("the state clear of the version", () => ["waiting", "added", "declined"].every(key => !(linked in (updateState()[key] ?? {}))));
  expect(updateState()).toMatchObject({ kept: { [linked]: "5.2" }, approved: { [linked]: "5.2" } });
  await until("the card gone", async () => (await buttons()).length === 0);

  // An extension that is off takes no update, so the check leaves it out, and it takes the update once it is on.
  const v53 = file("linked-5.3.crx", crx3(readFileSync(zipFolder(folder, work, "linked-5.3", { manifest: m => {
    m.name = "Hush Linked";
    m.version = "5.3";
    m.action.default_title = "Hush Linked Action";
    m.update_url = "https://clients2.google.com/service/update2/crx";
    m.permissions = ["nativeMessaging", "tabs", "webNavigation", "history"];
  } })), linkedKey));
  storeVersions.set(linked, "5.3");
  storeAnswers.set(linked, { file: v53 });
  const heldOff = storeAsks.length;
  await post({ verb: "toggle", id: linked, on: false });
  await until("the extension off", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === linked)?.enabled === false);
  const asksOff = updateAsks.length;
  await check();
  await until("the check while off", () => updateAsks.length === asksOff + 1);
  expect(updateAsks[asksOff].asked.some(x => x.includes(linked))).toBe(false);
  expect(storeAsks).toHaveLength(heldOff);
  expect(((await post({ verb: "list" })).rows.find((e: any) => e.id === linked)).version).toBe("5.2");
  await post({ verb: "toggle", id: linked, on: true });
  await until("the extension on", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === linked)?.enabled === true);
  await check();
  await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Linked to 5.3");
  expect(((await post({ verb: "list" })).rows.find((e: any) => e.id === linked)).version).toBe("5.3");

  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), linked).catch(() => {});
  await hush.click(...center((await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Linked”?")).permission.allow));
  await hush.waitFor("its icon gone", s => !actionOf(s, linked) && s.permission === null);
  await until("its kept file gone", () => !existsSync(keptFile(linked)));
});

test("a launch a day after the last check takes a new version with no toast, and a Space that opens later takes it from the file Hush kept", async () => {
  const upd = updateKey.id;
  const v13 = updatedFile("1.3", ["tabs"]);
  storeVersions.set(upd, "1.3");
  storeAnswers.set(upd, { file: v13 });
  const [asked, fetched] = [updateAsks.length, storeAsks.length];
  const quit = await hush.quit();
  expectQuit(quit);
  const saved = { ...updateState(), checked: Date.now() / 1000 - 2 * 86400, failures: 0 };
  writeFileSync(join(hush.dir, "extension-updates.json"), JSON.stringify(saved));
  hush = await Hush.launch("extensions", { args: launchArgs, env: launchEnv, dir: hush.dir });
  await hush.waitFor("the extensions back", s => actionOf(s, upd));
  // Only the Space that opened takes the version, and the others still hold the old one on disk.
  await until("the launch's update", () => versionsOf(upd).join() === "1.2,1.2,1.2,1.3").catch(() => {});
  expect(versionsOf(upd)).toEqual(["1.2", "1.2", "1.2", "1.3"]);
  expect(updateAsks).toHaveLength(asked + 1);
  expect(updateAsks[asked].asked).toEqual([`id=${upd}&v=1.2&uc`]);
  expect(storeAsks).toHaveLength(fetched + 1);
  // A Space shows the new version before Hush copies the file it kept, so the file is read once the state names it.
  await until("the check saved", () => updateState().kept[upd] === "1.3");
  expect(readFileSync(keptFile(upd)).equals(readFileSync(v13))).toBe(true);
  expect(updateState()).toMatchObject({ failures: 0, waiting: {}, kept: { [upd]: "1.3" } });
  expect(updateState().checked).toBeGreaterThan(Date.now() / 1000 - 60);
  const quiet = await hush.state();
  expect(quiet.toast.shown).toBe(false);
  expect(quiet.toast.text).not.toContain("Updated");
  expect(quiet.permission).toBeNull();

  // Campus's profile loads for this read, and its copy takes the kept file with no second download.
  await spaceHoldsUpdated("campus", true);
  await until("Campus's update", () => versionsOf(upd).join() === "1.2,1.2,1.3,1.3").catch(() => {});
  expect(versionsOf(upd)).toEqual(["1.2", "1.2", "1.3", "1.3"]);
  expect(storeAsks).toHaveLength(fetched + 1);
  expect(updateAsks).toHaveLength(asked + 1);

  await listInFront();
  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), upd).catch(() => {});
  const leaving = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Updated”?");
  expect(leaving.permission.everywhere).toBeNull();
  await hush.click(...center(leaving.permission.allow));
  await hush.waitFor("the toast", s => s.toast.text === "Removed Hush Updated" && !actionOf(s, upd));
  for (const space of updateOthers) await spaceHoldsUpdated(space, false);
  await copiesAre(beforeUpdates);
  await until("the kept file gone", () => !existsSync(keptFile(upd)));
  await until("the removals to leave the file", () => Object.keys(shares().removals).length === 0);
  expect(readdirSync(join(hush.dir, "extension-files")).sort()).toEqual([id, zipped].sort());
});

test("after a relaunch a Space turned on still gets a packed extension from the file Hush kept, and the last Remove deletes Hush's copies and that file", async () => {
  // A relaunch forgets which file each extension came from, so turning a Space on finds the kept file by the extension's id.
  await relaunch();
  await hush.waitFor("the extensions back", s => action(s) && actionOf(s, zipped));
  await listInFront();
  expect(await post({ verb: "later", id, on: true })).toEqual({ ok: true });
  expect(await post({ verb: "group", id, space: "campus", on: true })).toEqual({ ok: true });
  const kept = keptFile(id);
  expect(shares().shared).toMatchObject([{ id, name: "Hush Verify", path: kept }]);
  expect(readFileSync(kept).equals(readFileSync(join(work, "keyed.zip")))).toBe(true);
  await spaceHas("campus", true);
  await copiesAre([`${id}/2.0`, `${id}/2.0`, `${zipped}/1.2`]);

  // A new version here reaches the other Space that holds the shared extension.
  const last = zipFolder(folder, work, "v2.1", { manifest: m => { m.version = "2.1"; } });
  expect(await install(file("v2.1.crx", crx3(readFileSync(last), key)))).toMatchObject({ ok: true, id, version: "2.1", outcome: "updated" });
  await copiesAre([`${id}/2.1`, `${id}/2.1`, `${zipped}/1.2`]);
  expect(readFileSync(kept).equals(readFileSync(join(work, "v2.1.crx")))).toBe(true);
  expect(await has("campus")).toBe(true);

  remove();
  const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Verify”?");
  expect(asked.permission.everywhere).toBeNull();
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the toast", s => s.toast.text === "Removed Hush Verify" && !action(s));
  for (const space of ["campus", "office", "personal"]) await spaceHas(space, false);
  await copiesAre([`${zipped}/1.2`]);
  await until("the removals to leave the file", () => Object.keys(shares().removals).length === 0);
  expect(shares()).toEqual({ removals: {}, shared: [] });
  await until("the kept file gone", () => !existsSync(kept));
  expect(existsSync(keptFile(zipped))).toBe(true);

  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), zipped).catch(() => {});
  const second = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Zipped”?");
  expect(second.permission.everywhere).toBeNull();
  await hush.click(...center(second.permission.allow));
  await hush.waitFor("the row gone", s => s.extensions.actions.length === 0 && s.permission === null);
  await copiesAre([]);
  await until("no kept file", () => readdirSync(join(hush.dir, "extension-files")).length === 0);
});

// WebKit has no page to load a folder from, so the checks from here on are for Hush's own list.
const own = join(runDir, "loaded");
let loaded = "";
const general = (s: any) => s.tabs.general.open;
const tabOf = (s: any, tab: string) => general(s).find((t: any) => t.id === tab);
const box = (page: Page, selector: string) => page.evaluate(selector => {
  const at = document.querySelector(selector)!.getBoundingClientRect();
  return { x: at.x, y: at.y, w: at.width, h: at.height };
}, selector);
const press = async (page: Page, selector: string) => {
  await page.evaluate(selector => document.querySelector(selector)!.scrollIntoView({ block: "center" }), selector);
  const [at, { sidebar: { card } }] = [await box(page, selector), await hush.state()];
  await hush.click(card.x + at.x + at.w / 2, card.y + at.y + at.h / 2);
};
const keyed = (name: string) => `[data-key="${name}"]`;
const noteOf = () => manager.evaluate(() => document.querySelector(".sub .err")?.textContent ?? "");
const onDetail = () => manager.evaluate(() => new URLSearchParams(location.search).has("id"));
const toList = async () => {
  if (await onDetail()) await press(manager, keyed("back"));
  await until("the list", () => manager.evaluate(() => !new URLSearchParams(location.search).has("id") && document.querySelector(".hd") !== null));
};
const toDetail = async (of: string) => {
  await toList();
  await manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
  await until("its row", () => manager.evaluate(selector => document.querySelector(selector) !== null, keyed(`open:${of}`)));
  await press(manager, keyed(`open:${of}`));
  await until("its detail", () => manager.evaluate(of => new URLSearchParams(location.search).get("id") === of && document.querySelector(".top") !== null, of));
};
const switched = (name: string) => manager.evaluate(selector => document.querySelector(selector)?.getAttribute("aria-checked") === "true", keyed(name));
// Developer options is a real switch on the list, and the buttons that load or install from a file show only with it on.
const developer = async (want: boolean) => {
  await toList();
  if (await switched("developer") !== want) await press(manager, keyed("developer"));
  await until("the developer switch", async () => await switched("developer") === want
    && await manager.evaluate(() => document.querySelector('[data-key="load"]') !== null) === want);
};
const show = async (tab: string) => {
  await hush.click(...center(row(await hush.state(), tab).frame));
  return hush.waitFor("the tab in front", s => s.tabs.general.active === tab);
};
const lookBoth = async (label: string) => {
  for (const name of ["dark", "light"]) {
    await hush.call("debug.appearance", { name });
    await Bun.sleep(300);
    await hush.capture(`${label}-${name}`);
  }
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
};

test("the empty page offers two extensions and the Web Store, and an Add the store can't answer says why under its own list", async () => {
  await developer(false);
  const text = (selector: string) => manager.evaluate(selector => document.querySelector(selector)?.textContent ?? null, selector);
  const shown = (keys: string[]) => manager.evaluate(keys => keys.filter(k => document.querySelector(`[data-key="${k}"]`) !== null), keys);
  expect(await text(".empty h2")).toBe("Extensions add things Hush doesn't do itself");
  expect(await text(".sub")).toBe("None yet.");
  const [bitwarden, ublock] = ["nngceckbapebfimnlniiiahkandclblb", "ddkjiahejlhfcafbddmgiahcphecmpfh"];
  expect(await shown([`add:${bitwarden}`, `add:${ublock}`, "find", "developer", "check", "load", "file", "link"])).toEqual([`add:${bitwarden}`, `add:${ublock}`, "find", "developer"]);
  // The page links to the store's list at the stand-in's address, so a test never links to Google.
  expect(await manager.evaluate(selector => document.querySelector(selector)!.getAttribute("href"), keyed("find"))).toBe(`http://127.0.0.1:${store.port}/store/category/extensions`);
  expect(await switched("developer")).toBe(false);
  const said = () => manager.evaluate(() => document.querySelector(".empty .said")?.textContent ?? "");
  const asks = storeAsks.length;
  await press(manager, keyed(`add:${ublock}`));
  await until("the offer's note", async () => await said() === "The Chrome Web Store has no extension with that ID. Nothing was added.");
  expect(storeAsks).toHaveLength(asks + 1);
  expect(storeAsks[asks].query.get("x")).toBe(`id=${ublock}&uc`);
  expect(await noteOf()).toBe("");
  expect(await text(keyed(`add:${ublock}`))).toBe("Add");
  await hush.capture("extension-empty");
  await press(manager, keyed(`add:${bitwarden}`));
  await until("the second offer's ask", () => storeAsks.length === asks + 2);
  expect(storeAsks[asks + 1].query.get("x")).toBe(`id=${bitwarden}&uc`);
  await until("the second download's end", () => hush.log().includes(`store fetch failed: ${bitwarden}`));
  expect((await hush.state()).permission).toBeNull();
});

test("Load Unpacked asks for a folder and lists the new extension with no reload, and a folder with no manifest says so on the page", async () => {
  const bare = join(runDir, "bare");
  for (const dir of [bare, own]) mkdirSync(dir, { recursive: true });
  writeFileSync(join(own, "manifest.json"), JSON.stringify({
    manifest_version: 3, name: "Loaded Here", version: "1.0", permissions: ["storage"],
    action: { default_title: "Loaded Here" }, background: { service_worker: "background.js" },
    options_ui: { page: "options.html", open_in_tab: true },
  }));
  writeFileSync(join(own, "background.js"), "chrome.storage.local.set({ made: 1 });\n");
  writeFileSync(join(own, "options.html"), "<!doctype html><title>Loaded Options</title><p>Options</p>\n");
  writeFileSync(join(own, "page.html"), `<!doctype html><title>Loaded Page</title><a id="out" href="${fixtures.url("/hello")}">Out</a>\n`);

  const names = () => manager.evaluate(() => [...document.querySelectorAll(".list .row .nm a")].map(n => n.textContent));
  const note = noteOf;
  const panels = async () => (await hush.state()).savePanels;
  const asked = (await panels()).length;
  // The packed tests removed their extensions with a message of their own, so the list draws again as it does on focus.
  await manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
  await developer(true);
  await until("the empty list", async () => (await names()).length === 0);

  // With no folder armed the gate cancels, the way the user's Cancel does.
  await press(manager, keyed("load"));
  await until("the panel's answer", async () => (await panels()).length === asked + 1);
  expect((await panels()).at(-1)).toEqual({ kind: "open", name: null, path: null, multiple: false, folders: true });
  await until("the button back", () => manager.evaluate(() => !(document.querySelector('[data-key="load"]') as HTMLButtonElement).disabled));
  expect(await note()).toBe("");
  expect(await names()).toEqual([]);

  await hush.call("debug.openPanel", { paths: [bare] });
  await press(manager, keyed("load"));
  await until("the note", async () => await note() !== "");
  expect(await note()).toBe("No extension was loaded. That folder has no manifest.json that Hush can read.");
  const refused = await hush.state();
  expect(refused.ask).toBeNull();
  expect(refused.sheet).toBeNull();
  expect(refused.extensions.actions).toEqual([]);
  expect(await names()).toEqual([]);
  await lookBoth("extension-list-note");

  await hush.call("debug.openPanel", { paths: [own] });
  await press(manager, keyed("load"));
  await until("the new row", async () => (await names()).join() === "Loaded Here");
  expect(await note()).toBe("");
  const made = (await hush.call("debug.extensions", { space: "general" })).list;
  expect(made).toMatchObject([{ name: "Loaded Here", enabled: true }]);
  loaded = made[0].id;
  await hush.waitFor("its icon", s => s.extensions.actions.some((a: any) => a.id === loaded && a.shown));
  expect((await panels()).slice(asked).map((p: any) => p.kind)).toEqual(["open", "open", "open"]);
  expect(hush.log()).toContain(`extension installed: ${loaded}`);
  // The user added it to this Space alone, so no other Space gets it.
  expect(shares()).toEqual({ removals: {}, shared: [] });
  expect((await hush.call("debug.extensions", { space: "campus" })).list).toEqual([]);
  await lookBoth("extension-list");
});

test("Options on the list opens the extension's options page in a new tab", async () => {
  const before = await hush.state();
  const list = before.tabs.general.active;
  await toDetail(loaded);
  await press(manager, `[data-options="${loaded}"]`);
  const s = await hush.waitFor("the options page", s => s.page?.title === "Loaded Options" && !s.page.loading);
  expect(general(s)).toHaveLength(general(before).length + 1);
  expect(general(s).at(-1)).toMatchObject({ id: s.tabs.general.active, url: `chrome-extension://${loaded}/options.html`, opener: list });
  expect(tabOf(s, list).url).toContain("://extensions");
  // The extension's own call for its options page opens a tab the same way.
  const options = await hush.waitForPage("the options page", p => p.url().endsWith("/options.html"));
  await options.evaluate(() => void (globalThis as any).chrome.runtime.openOptionsPage());
  const again = await hush.waitFor("a second options tab", s => general(s).length === general(before).length + 2 && s.page?.title === "Loaded Options" && !s.page.loading);
  expect(general(again).at(-1)).toMatchObject({ id: again.tabs.general.active, url: `chrome-extension://${loaded}/options.html` });
  for (const left of [1, 0]) {
    await hush.key("w", "cmd");
    await hush.waitFor("the tab closed", s => general(s).length === general(before).length + left);
  }
  await show(list);
});

// The page's controls are clicked the way a person clicks them, so a switch that only answered a posted message would fail here.
test("a row's switch, a click on its row, each Space's line, Later and the toolbar switch act on the extension", async () => {
  await developer(false);
  const mine = async (space: string) => (await hush.call("debug.extensions", { space })).list.find((e: any) => e.id === loaded);
  const rowClass = () => manager.evaluate(id => document.querySelector(`[data-extension="${id}"]`)?.className ?? null, loaded);
  const said = () => manager.evaluate(id => document.querySelector(`[data-extension="${id}"] .nm small`)?.textContent ?? "", loaded);
  expect(await rowClass()).toBe("row");
  await press(manager, keyed(`toggle:${loaded}`));
  await until("the extension off", async () => (await mine("general"))?.enabled === false);
  expect((await mine("general")).running).toBeNull();
  await until("the row dimmed", async () => await rowClass() === "row off");
  expect(await said()).toBe("Off in General. Its settings are kept.");
  await hush.capture("extension-list-off");
  await press(manager, keyed(`toggle:${loaded}`));
  await until("the extension on", async () => (await mine("general"))?.enabled === true);
  await until("the row back", async () => await rowClass() === "row");

  await toDetail(loaded);
  const detail = () => manager.evaluate(() => ({
    title: document.querySelector("h1")?.textContent, version: document.querySelector(".top small")?.textContent, tab: document.title,
    spaces: [...[...document.querySelectorAll(".sec")].find(sec => sec.querySelector("h2")?.textContent === "Spaces")!.querySelectorAll(".ln")]
      .map(line => line.querySelector("span")!.textContent),
  }));
  expect(await detail()).toEqual({ title: "Loaded Here", version: "Version 1.0, loaded from a folder", tab: "Loaded Here",
    spaces: ["General", "Campus", "Office", "Personal", "Add to Spaces you make later"] });
  await hush.capture("extension-detail");

  expect(await mine("campus")).toBeUndefined();
  await press(manager, keyed("group:campus"));
  await until("Campus to get it", async () => (await mine("campus"))?.enabled === true);
  await until("Campus's switch on", () => switched("group:campus"));
  await press(manager, keyed("group:campus"));
  await until("Campus to turn it off", async () => (await mine("campus"))?.enabled === false);
  await until("Campus's switch off", async () => !(await switched("group:campus")));
  expect((await mine("general")).enabled).toBe(true);

  const later = () => JSON.parse(readFileSync(join(hush.dir, "extensions.json"), "utf8")).shared.find((e: any) => e.id === loaded)?.later ?? null;
  expect(await switched("later")).toBe(false);
  await press(manager, keyed("later"));
  await until("Later on", async () => later() === true && await switched("later"));
  await press(manager, keyed("later"));
  await until("Later off", async () => later() === false && !(await switched("later")));

  // A folder that is gone can't give a Space the extension, so the Space's line says where to add it from.
  const moved = `${own}-moved`;
  renameSync(own, moved);
  await press(manager, keyed("group:office"));
  const lineNote = () => manager.evaluate(selector => document.querySelector(selector)?.closest(".ln")?.querySelector(".said")?.textContent ?? "", keyed("group:office"));
  await until("the Space's refusal", async () => (await lineNote()) === "Add it in that Space from its folder.").catch(async error => {
    renameSync(moved, own);
    throw new Error(`${error.message}, the line says "${await lineNote()}"`);
  });
  renameSync(moved, own);
  expect(await mine("office")).toBeUndefined();
  expect(await switched("group:office")).toBe(false);

  const pinned = async () => actionOf(await hush.state(), loaded)?.pinned;
  expect(await switched("pin")).toBe(true);
  expect(await pinned()).not.toBeNull();
  await press(manager, keyed("pin"));
  await until("the icon in the puzzle list", async () => (await pinned()) === null);
  await until("the switch off", async () => !(await switched("pin")));
  await press(manager, keyed("pin"));
  await until("the icon back", async () => (await pinned()) !== null && (await switched("pin")));
  await toList();
});

test("Developer options shows each id and Reload reads the folder again", async () => {
  await developer(false);
  const ids = () => manager.evaluate(() => [...document.querySelectorAll(".list .row .nm small")].map(small => small.textContent));
  expect((await ids()).join()).not.toContain(loaded);
  await developer(true);
  expect(await ids()).toContain(`${loaded}  1.0`);
  expect(JSON.parse(readFileSync(join(hush.dir, "extensions.json"), "utf8")).developer).toBe(true);
  await hush.capture("extension-list-developer");

  await toDetail(loaded);
  const facts = () => manager.evaluate(() => {
    const section = [...document.querySelectorAll(".sec")].find(sec => sec.querySelector("h2")?.textContent === "For developers")!;
    return Object.fromEntries([...section.querySelectorAll(".ln")].map(line => [line.querySelector("span")!.textContent, [...line.querySelectorAll("code")].map(c => c.textContent).join()]));
  });
  expect(await facts()).toEqual({ ID: loaded, "Loaded from": realpathSync(own), Manifest: "version 3", "Calls Hush doesn't have": "none so far" });
  await hush.capture("extension-detail-developer");

  const manifest = JSON.parse(readFileSync(join(own, "manifest.json"), "utf8"));
  const turns = () => (hush.log().match(new RegExp(`extension (?:off|on): ${loaded}`, "g")) ?? []).length;
  const before = turns();
  writeFileSync(join(own, "manifest.json"), JSON.stringify({ ...manifest, name: "Loaded Again" }));
  await press(manager, keyed("reload"));
  await until("the folder read again", async () => await manager.evaluate(() => document.querySelector("h1")?.textContent) === "Loaded Again");
  expect(turns()).toBe(before + 2);
  writeFileSync(join(own, "manifest.json"), JSON.stringify(manifest));
  await press(manager, keyed("reload"));
  await until("the old name back", async () => await manager.evaluate(() => document.querySelector("h1")?.textContent) === "Loaded Here");
  await hush.waitFor("its icon", s => actionOf(s, loaded)?.shown);

  // Reload is for an extension that is on, so an off one shows no button and the verb answers why it did nothing.
  const reloadShown = () => manager.evaluate(() => document.querySelector('[data-key="reload"]') !== null);
  const enabled = async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === loaded)?.enabled;
  expect(await reloadShown()).toBe(true);
  await press(manager, keyed(`toggle:${loaded}`));
  await until("the extension off", async () => (await enabled()) === false);
  await until("Reload gone", async () => !(await reloadShown()));
  expect(await post({ verb: "reload", id: loaded })).toEqual({ ok: false, note: "Turn it on to reload it." });
  expect(await enabled()).toBe(false);
  await press(manager, keyed(`toggle:${loaded}`));
  await until("the extension on", async () => (await enabled()) === true);
  await until("Reload back", reloadShown);
  await developer(false);
});

test("a tab with history keeps it when an address needs another kind of page, which opens in a new tab, and a new tab takes it in place", async () => {
  const page = `chrome-extension://${loaded}/page.html`;
  const start = await hush.state();
  let count = general(start).length;
  // What a step leaves: one more tab at the end of the open tabs, shown, with the asking tab where it was.
  const beside = async (what: string, from: string, at: string, title: string) => {
    const s = await hush.waitFor(what, s => general(s).length === count + 1 && s.page?.title === title && !s.page.loading);
    count += 1;
    expect(general(s).at(-1).id).toBe(s.tabs.general.active);
    expect(s.tabs.general.active).not.toBe(from);
    expect(tabOf(s, from).url).toBe(at);
    return s.tabs.general.active as string;
  };

  // A tab from the command bar has no history yet, so it shows the extension's page itself.
  await hush.newTab(page);
  let s = await hush.waitFor("the extension's page", s => s.page?.title === "Loaded Page" && !s.page.loading);
  expect(general(s)).toHaveLength(count += 1);
  const extension = s.tabs.general.active;
  expect(tabOf(s, extension).url).toBe(page);

  const shown = await hush.waitForPage("the extension's page", p => p.url() === page);
  await press(shown, "#out");
  const web = await beside("the link's page in a new tab", extension, page, "Hello");
  expect(tabOf(await hush.state(), web).opener).toBe(extension);

  await hush.open(fixtures.url("/second"));
  await hush.waitFor("Second in the same tab", s => s.page?.title === "Second" && !s.page.loading && general(s).length === count);
  // A site can't send its tab to Hush's own pages, the way a Chromium page can't reach chrome://.
  const second = await hush.waitForPage("the Second page", p => p.url() === fixtures.url("/second"));
  await second.evaluate(to => void (location.href = to), listPage);
  await hush.waitFor("the site's move refused", s => hush.log().includes("a hush:// address Hush didn't open was refused")
    && s.page?.url === fixtures.url("/second") && general(s).length === count);
  // chrome://extensions still opens the list, since old links and saved tabs can carry Chrome's name for it.
  await hush.open("chrome://extensions");
  const list = await beside("the list in a new tab", web, fixtures.url("/second"), "Extensions");
  expect(tabOf(await hush.state(), list).url).toBe(listPage);
  // The asking tab still goes back, which a swapped view couldn't.
  await show(web);
  await hush.key("[", "cmd");
  await hush.waitFor("back on Hello", s => s.page?.title === "Hello" && s.tabs.general.active === web);
  await hush.key("]", "cmd");
  await hush.waitFor("forward on Second", s => s.page?.title === "Second" && s.tabs.general.active === web);

  await hush.open(page);
  await beside("the typed extension page in a new tab", web, fixtures.url("/second"), "Loaded Page");

  // The other way round, a web address typed on the list leaves the list's tab alone.
  s = await show(list);
  const listed = tabOf(s, list).url;
  await hush.open(fixtures.url("/hello"));
  await beside("the web page in a new tab", list, listed, "Hello");

  await show(web);
  const icon = center((await hush.state()).extensions.actions.find((a: any) => a.id === loaded).frame);
  await hush.menu(...icon, "Manage Extension");
  const managed = await beside("Manage Extension's tab", web, fixtures.url("/second"), "Loaded Here");
  expect(tabOf(await hush.state(), managed).url).toBe(`${listPage}/?id=${loaded}`);
  await show(web);
  await hush.menu(...icon, "Unpin");
  await hush.click(...center((await hush.waitFor("the puzzle button", s => s.extensions.more)).extensions.more));
  await hush.click(...center((await hush.waitFor("the puzzle list", s => s.extensions.list)).extensions.list.manage));
  const all = await beside("Manage Extensions' tab", web, fixtures.url("/second"), "Extensions");
  expect(tabOf(await hush.state(), all).url).toBe(listPage);
  await show(web);
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("extensions");
  const bar = await hush.waitFor("the Manage Extensions command", s => s.commandBar.rows.some((r: any) => r.kind === "command" && r.title === "Manage Extensions"));
  const at = bar.commandBar.rows.findIndex((r: any) => r.kind === "command" && r.title === "Manage Extensions");
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
  await beside("Extensions > Manage Extensions' tab", web, fixtures.url("/second"), "Extensions");
});

test("deleting a Space clears its extension data at once, its folder goes at the next launch, and every other Space's stays", async () => {
  const saved = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
  // A profile's extension data sits in its folder beside its store, so the box holds it and the folder's delete takes it along.
  const data = (space: string) => join(hush.dir, "User Data", saved().find((s: any) => s.id === space).profile, "WebExtensions");
  // This instance has a home of its own, which is where WebKit would put the data on its own, as Hush did before the box.
  const apps = join(home, "Library/WebKit");
  const outside = () => existsSync(apps) ? readdirSync(apps).filter(name => existsSync(join(apps, name, "WebExtensions"))) : [];

  await hush.key("4", "ctrl");
  await hush.waitFor("Personal shown", s => s.space === "personal");
  expect((await hush.call("debug.extension", { path: own })).ok).toBe(true);
  await until("both Spaces' data on the disk", () => existsSync(join(data("personal"), loaded)) && existsSync(join(data("general"), loaded)));
  expect(outside()).toEqual([]);
  const gone = data("personal");
  const kept = join(data("general"), loaded);

  const button = (s: any) => s.sidebar.spaces.find((b: any) => b.id === "personal");
  // Earlier tests deleted Spaces too, so each line is counted before this delete and read as one more.
  const cleared = "a deleted profile's site and extension data were cleared, and its folder goes at the next launch";
  const wentWith = "a deleted profile's extension data went with it";
  const count = (line: string) => hush.log().split(line).length - 1;
  const [clearedBefore, wentBefore] = [count(cleared), count(wentWith)];
  await hush.menu(...center(button(await hush.state()).frame), "Delete Space…");
  await hush.waitFor("the ask", s => s.ask?.title === "Delete Personal?");
  await hush.key("delete", "cmd");
  await hush.waitFor("Personal deleted", s => !button(s) && !s.ask);
  // WebKit's helpers can write the folder back after a remove, so WebKit clears the data now and the folder waits for the next launch.
  await until("its data cleared", () => count(cleared) === clearedBefore + 1);
  expect(count(wentWith)).toBe(wentBefore + 1);
  expect(existsSync(kept)).toBe(true);

  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("extensions", { dir: hush.dir, args: launchArgs, env: launchEnv });
  await hush.waitFor("the relaunch", s => s.page && !s.page.loading);
  expect(hush.log()).toContain("a deleted profile's files left the disk at launch");
  expect(existsSync(gone)).toBe(false);
  expect(existsSync(kept)).toBe(true);
  expect(outside()).toEqual([]);
});

// Commands: Hush's menu sees a key first and the page next, and only a key both pass on reaches an extension, where
// _execute_action opens the popup and a named command runs nothing.
const keysFolder = join(runDir, "keys-extension");
let keysID = "";
const keysAction = (s: any) => s.extensions.actions.find((a: any) => a.id === keysID);
const heardKeys = (s: any) => (s.page?.title ?? "").replace(/^Keys ?/, "");
// A key's run reaches the toolbar after the page hears it, so a check that nothing ran waits past that.
const settled = async () => {
  await Bun.sleep(1200);
  return hush.state();
};

test("an extension's keys go to the page first, on a tab of the user's", async () => {
  mkdirSync(keysFolder, { recursive: true });
  writeFileSync(join(keysFolder, "manifest.json"), JSON.stringify({
    manifest_version: 3, name: "Hush Keys", version: "1.0",
    action: { default_popup: "popup.html", default_title: "Hush Keys" },
    background: { service_worker: "bg.js" },
    commands: {
      _execute_action: { suggested_key: { default: "Ctrl+Shift+Y" } },
      ping: { suggested_key: { default: "Alt+Shift+J" }, description: "Ping" },
      lend: { suggested_key: { default: "Ctrl+Shift+L" }, description: "Lend clash" },
    },
  }));
  writeFileSync(join(keysFolder, "bg.js"), `chrome.commands.onCommand.addListener(name => chrome.action.setTitle({ title: "Ran " + name }));\n`);
  writeFileSync(join(keysFolder, "popup.html"), `<!doctype html><title>Keys Popup</title><body style="width: 160px; height: 80px">keys popup`);
  const installed = await hush.call("debug.extension", { path: keysFolder });
  expect(installed.ok).toBe(true);
  keysID = installed.id;
  await hush.waitFor("its icon", s => keysAction(s)?.name === "Hush Keys");
  await hush.newTab(`http://127.0.0.1:${store.port}/keys`);
  await hush.waitFor("the keys page", s => s.page?.title === "Keys ready");
  await hush.waitForPage("the keys page", p => p.url().endsWith("/keys"), 8000);
  await hush.key("x");
  const heard = await hush.waitFor("the page to hear x", s => heardKeys(s) === "KeyX");
  expect(heard.responder.inPage).toBe(true);
});

test("Hush's own Cmd+Shift+L lends the tab though the extension asks for it, and the page never hears it", async () => {
  await hush.newTab(`http://127.0.0.1:${store.port}/keys?lend`);
  await hush.waitFor("the lend's own page", s => s.page?.url?.endsWith("/keys?lend") && s.page.title === "Keys ready");
  await hush.waitForPage("the lend's own page", p => p.url().endsWith("/keys?lend"), 8000);
  await hush.key("x");
  await hush.waitFor("the page to hear x", s => heardKeys(s) === "KeyX");
  await hush.key("l", "cmd", "shift");
  const lent = await hush.waitFor("the lend", s => s.lends.length === 1);
  expect(heardKeys(lent)).toBe("KeyX");
  await hush.key("l", "cmd", "shift");
  const back = await hush.waitFor("the lend over", s => s.lends.length === 0);
  expect(heardKeys(back)).toBe("KeyX");
  expect(back.extensions.popup).toBeNull();
  expect(keysAction(back).name).toBe("Hush Keys");
  await hush.key("w", "cmd");
  await hush.waitFor("the keys page again", s => s.page?.url?.endsWith("/keys") && heardKeys(s) === "KeyX");
});

test("a named command's key reaches the page and runs nothing", async () => {
  try {
    await hush.key("j", "opt", "shift");
    await hush.waitFor("the page to hear it", s => heardKeys(s) === "KeyX,opt+shift+KeyJ");
    const after = await settled();
    expect(after.extensions.popup).toBeNull();
    expect(keysAction(after).name).toBe("Hush Keys");
  } finally {
    // A popup this key opened holds the keys, so it closes here and the action key's test still reaches the page.
    if ((await hush.state()).extensions.popup) {
      await hush.key("escape");
      await hush.waitFor("the popup gone", s => s.extensions.popup === null);
    }
  }
});

test("the action's key the page keeps opens nothing, and the next one the page passes on opens the popup", async () => {
  await hush.key("y", "cmd", "shift");
  await hush.waitFor("the page to keep it", s => heardKeys(s) === "KeyX,opt+shift+KeyJ,cmd+shift+KeyY kept");
  expect((await settled()).extensions.popup).toBeNull();

  await hush.key("y", "cmd", "shift");
  const opened = await hush.waitFor("the popup", s => s.extensions.popup?.id === keysID && s.extensions.popup.title === "Keys Popup");
  expect(heardKeys(opened)).toBe("KeyX,opt+shift+KeyJ,cmd+shift+KeyY kept,cmd+shift+KeyY");
  expect(keysAction(opened)).toMatchObject({ name: "Hush Keys", lit: true });
  await hush.key("escape");
  await hush.waitFor("the popup gone", s => s.extensions.popup === null);
});

test("a copy of the fixture under /tmp goes in by its real path, and each name for it gives Chrome's one id", async () => {
  // A path through the /tmp link trapped the engine, so a folder under /private/tmp has to reach it by its real path.
  const tmp = mkdtempSync("/private/tmp/hs33-"), linked = `${tmp}-link`, real = chromeID(tmp);
  // debug.extension installs into the shown Space, so the list is read from that one.
  const space = (await hush.state()).space;
  const ids = async (): Promise<string[]> => (await hush.call("debug.extensions", { space })).list.map((e: any) => e.id);
  const before = await ids();
  try {
    cpSync(folder, tmp, { recursive: true });
    symlinkSync(tmp, linked);
    // Chrome hashes the real path, so the /tmp link, a trailing slash and a link of the user's all name the one copy.
    for (const path of [tmp, tmp.replace(/^\/private/, ""), `${tmp}/`, linked]) {
      expect(await hush.call("debug.extension", { path })).toMatchObject({ ok: true, id: real });
    }
    // The install answers as it starts and the engine trapped about 0.5 s later, so the check waits for the copy to list.
    await until("the copy listed", async () => (await ids()).includes(real));
    expect((await ids()).filter(id => !before.includes(id))).toEqual([real]);
  } finally {
    rmSync(linked, { force: true });
    rmSync(tmp, { recursive: true, force: true });
  }
});

// Chrome counts each extension call as a worker's work, so AdGuard's getPlatformInfo every 20 s keeps the worker whose handlers its options page asks.
test("a worker that keeps calling the extension API stays past the 30 s idle, so a page's later ask gets the worker's own answer", async () => {
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
  // Only a Web Store build gets the Chrome face, so the fixture goes in as one.
  const wakeKey = packKey();
  mkdirSync(work, { recursive: true });
  const zip = zipFolder(folder, work, "wake", { manifest: m => { m.name = "Hush Wake"; m.action.default_title = "Hush Wake Action"; } });
  expect(await hush.call("debug.extension", { file: file("wake.crx", crx3(readFileSync(zip), wakeKey)), store: true })).toMatchObject({ ok: true, id: wakeKey.id });
  const wake = wakeKey.id;
  const started = await hush.call("task.start", { name: "wake", space: "general", allow: ["*"] });
  const page = await hush.pageFor(started.targetIDs[0]);
  // A page that just loaded has not told the app its title yet, so the page itself gives its title.
  const ask = async (query = "") => {
    await page.goto(`chrome-extension://${wake}/wake.html${query}`);
    return page.waitForFunction(() => document.title !== "Wake" && document.title, undefined, { timeout: 8000 });
  };
  // A worker that just loaded has no listener for the ask yet, so the first ask goes again until the worker answers.
  let kept = "";
  for (let n = 0; n < 20 && !kept.startsWith("Woke {"); n++) {
    if (n) await Bun.sleep(500);
    kept = await ask("?keep=45000");
  }
  expect(kept).toMatch(/^Woke \{"started":\d+\}$/);
  // Beside it an idle worker holds a desktop app's port and closes another, after which WebKit tells the held port nothing at the unload.
  const idleKey = packKey();
  const idleZip = zipFolder(folder, work, "idle", { manifest: m => { m.name = "Hush Idle"; m.action.default_title = "Hush Idle Action"; } });
  writeFileSync(join(hosts, "dev.hla.hushverify.json"),
    JSON.stringify({ name: "dev.hla.hushverify", description: "S33's helper", path: helper, type: "stdio", allowed_origins: [`chrome-extension://${idleKey.id}/`] }));
  expect(await hush.call("debug.extension", { file: file("idle.crx", crx3(readFileSync(idleZip), idleKey)), store: true })).toMatchObject({ ok: true, id: idleKey.id });
  const idle = await hush.pageFor((await hush.call("task.start", { name: "idle", space: "general", allow: ["*"] })).targetIDs[0]);
  await idle.goto(`chrome-extension://${idleKey.id}/popup.html`);
  await until("the idle worker's helper", async () => {
    await idle.evaluate(() => { (globalThis as any).chrome.runtime.sendMessage({ native: true, brief: true }, () => {}); });
    await Bun.sleep(1000);
    return helpers() > 0;
  });
  await idle.goto(fixtures.url("/hello"));
  await Bun.sleep(36_000);
  // A worker's timer can run 10 s late on a loaded Mac, so the stop gets 30 s more.
  await until("the idle worker to stop", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === idleKey.id)?.running === false, 300);
  await until("its helper to end", () => helpers() === 0);
  await hush.call("task.end", { name: "idle" });
  expect((await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === wake)?.running).toBe(true);
  expect(await ask()).toBe(kept);
  await hush.call("task.end", { name: "wake" });
}, 120_000);

test("the search field shows once past 8 extensions, and a verb that fails keeps its note on its own row", async () => {
  const many = join(runDir, "many");
  mkdirSync(many, { recursive: true });
  const made: string[] = [];
  // The relaunches closed the list's page, so the list opens again.
  await hush.newTab(listPage);
  await hush.waitFor("the new list in front", s => s.page?.url === listPage && !s.page.loading);
  manager = hush.pages().filter(p => p.url().includes("://extensions")).at(-1)!;
  await toList();
  const finds = () => manager.evaluate(() => document.querySelectorAll(".find").length);
  const names = () => manager.evaluate(() => [...document.querySelectorAll(".list .row .nm a")].map(a => a.textContent));
  const rows = (count: number) => until(`${count} rows`, async () => {
    await manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
    return (await names()).length === count;
  });
  const base = (await hush.call("debug.extensions", { space: "general" })).list.length;
  expect(base).toBeLessThan(8);
  for (let n = 1; n <= 9; n++) {
    const copy = join(many, `copy-${n}`);
    cpSync(folder, copy, { recursive: true });
    const manifest = JSON.parse(readFileSync(join(copy, "manifest.json"), "utf8"));
    writeFileSync(join(copy, "manifest.json"), JSON.stringify({ ...manifest, name: `Many Copy ${n}`, description: `Copy number ${n}` }));
    const installed = await hush.call("debug.extension", { path: copy });
    expect(installed.ok).toBe(true);
    made.push(installed.id);
    if (base + n === 8) {
      await rows(8);
      expect(await finds()).toBe(0);
    }
  }
  await rows(base + 9);
  await until("the search field", async () => await finds() === 1).catch(async error => {
    throw new Error(`${error.message}: ${JSON.stringify(await names())}`);
  });
  const total = (await names()).length;
  expect(total).toBeGreaterThan(8);
  await hush.capture("extension-list-many");

  await press(manager, ".find input");
  await hush.type("copy 3");
  await until("one match", async () => (await names()).join() === "Many Copy 3");
  expect(await finds()).toBe(1);
  await manager.evaluate(() => { (document.querySelector(".find input") as HTMLInputElement).select(); });
  await hush.type("zzz");
  await until("no match", () => manager.evaluate(() => document.querySelector(".list.none")?.textContent === "No extension matches that search."));
  await manager.evaluate(() => { (document.querySelector(".find input") as HTMLInputElement).select(); });
  await hush.key("delete");
  await until("every row back", async () => (await names()).length === total);
  expect(await finds()).toBe(1);

  // An extension whose folder is gone can't turn on, and the page says so on that row alone.
  const broken = made[0];
  await press(manager, keyed(`toggle:${broken}`));
  await until("it off", async () => (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === broken)?.enabled === false);
  rmSync(join(many, "copy-1"), { recursive: true, force: true });
  await press(manager, keyed(`toggle:${broken}`));
  const notes = () => manager.evaluate(() => [...document.querySelectorAll(".list .row")].map(row => [row.getAttribute("data-extension"), row.querySelector("small.err")?.textContent ?? null])
    .filter(([, note]) => note !== null));
  await until("the row's note", async () => (await notes()).length === 1);
  expect(await notes()).toEqual([[broken, "Hush couldn't turn Many Copy 1 on."]]);
  await hush.capture("extension-row-note");
});
