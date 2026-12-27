import { afterAll, beforeAll, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright";
import { crx3, packKey, zipFolder } from "../lib/crx";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { serveEcho } from "../lib/wsecho";

// S33's Chrome face, whose builds come from a stand-in store, so nothing here reaches the real Web Store or Google.
const fixtures = serveFixtures();
const echo = serveEcho();
const source = join(import.meta.dir, "../lib/chromeface");
const work = join(runDir, "face");
const home = join(runDir, "face-home");
const hosts = join(home, "Library/Application Support/Google/Chrome/NativeMessagingHosts");
const chromeAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36";
const faceFiles = ["hush-face-worker.js", "hush-face/config.js", "hush-face/face.js", "hush-face/manifest.json", "hush-face/relay.html", "hush-face/scope.js"];
// A 1 by 1 PNG, so a notification has an icon of the extension's own.
const icon = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==", "base64");

const storeAnswers = new Map<string, string>();
const storeVersions = new Map<string, string>();
// A page that loads n scripts, each of which marks the title if no rule blocked it.
const scriptsRan: string[] = [];
const countPage = (n: number) => `<!doctype html><title>Count ${n}</title>`
  + Array.from({ length: n }, (_, i) => `<script src="/blocked-${i + 1}.js"></script>`).join("");
const store = Bun.serve({
  hostname: "127.0.0.1",
  port: 0,
  fetch(request) {
    const url = new URL(request.url);
    const counted = /^\/count\/([0-9])$/.exec(url.pathname)?.[1];
    if (counted) return new Response(countPage(Number(counted)), { headers: { "content-type": "text/html" } });
    if (/^\/blocked-[0-9]\.js$/.test(url.pathname)) {
      scriptsRan.push(url.pathname);
      return new Response(`document.title += " ran";`, { headers: { "content-type": "text/javascript" } });
    }
    const paired = /^\/pair\/([0-9])$/.exec(url.pathname)?.[1];
    if (paired) return new Response(`<!doctype html><title>Pair ${paired}</title><script src="/paired-${paired}.js"></script>`, { headers: { "content-type": "text/html" } });
    if (/^\/paired-[0-9]\.js$/.test(url.pathname)) return new Response(`document.title += " ran";`, { headers: { "content-type": "text/javascript" } });
    if (url.pathname.startsWith("/files/")) return new Response(Bun.file(decodeURIComponent(url.pathname.slice(7))), { headers: { "content-type": "application/x-chrome-extension" } });
    if (url.pathname !== "/store/crx") return new Response("no such page", { status: 500 });
    if (url.searchParams.get("response") === "updatecheck") {
      const apps = url.searchParams.getAll("x").map(x => {
        const [, id, held] = /^id=([a-p]{32})&v=([0-9.]+)&uc$/.exec(x) ?? [];
        const version = storeVersions.get(id ?? "");
        if (!version) return `<app appid="${id}" status="error-unknownApplication"/>`;
        const check = version === held ? `status="noupdate"`
          : `codebase="https://example.invalid/never/${id}.crx" hash_sha256="0" protected="0" size="1" status="ok" version="${version}"`;
        return `<app appid="${id}" cohort="1::" cohortname="" status="ok"><updatecheck ${check}/></app>`;
      });
      return new Response(`<?xml version="1.0" encoding="UTF-8"?><gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">${apps.join("")}</gupdate>`,
        { headers: { "content-type": "text/xml" } });
    }
    const file = storeAnswers.get(/^id=([a-p]{32})&uc$/.exec(url.searchParams.get("x") ?? "")?.[1] ?? "");
    if (!file) return new Response("no such extension", { status: 404 });
    return Response.redirect(`${url.origin}/files/${encodeURIComponent(file)}`, 302);
  },
});
const launchArgs = ["--hush-url", fixtures.url("/hello"), "--hush-store", `http://127.0.0.1:${store.port}/store/`];

let hush: Hush;
let manager: Page;
let page: Page;
let early: Page;
// How an ordinary page looks before any extension has a face, which it must still look like after.
let webLook: unknown;
const look = (on: Page) => on.evaluate(() => ({ agent: navigator.userAgent, browser: typeof (globalThis as any).browser,
  chrome: typeof (globalThis as any).chrome, face: typeof (globalThis as any).__hushFaceSay }));
const key = packKey();
const id = key.id;

beforeAll(async () => {
  mkdirSync(hosts, { recursive: true });
  mkdirSync(work, { recursive: true });
  hush = await Hush.launch("chromeface", { args: launchArgs, env: { CFFIXED_USER_HOME: home } });
  await hush.waitFor("the start page", s => s.page?.title === "Hello" && !s.page.loading);
  await hush.newTab("hush://extensions");
  manager = await hush.waitForPage("Hush's extension list", p => p.url().includes("://extensions"), 8000);
  await manager.waitForLoadState();
  early = await hush.pageFor((await hush.call("task.start", { name: "early", space: "general", allow: ["*"] })).targetIDs[0]);
  await early.goto(fixtures.url("/hello"));
  webLook = await look(early);
});

afterAll(async () => {
  fixtures.stop();
  echo.stop();
  void store.stop(true);
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const until = async (what: string, check: () => boolean | Promise<boolean>, tries = 80) => {
  for (let i = 0; i < tries; i++) {
    if (await check()) return;
    await Bun.sleep(100);
  }
  throw new Error(`timed out waiting for ${what}`);
};
const pack = (name: string, packKey: ReturnType<typeof packKey>, manifest: (m: any) => void, change?: (copy: string) => void) => {
  const zip = zipFolder(source, work, name, { manifest, change: copy => { writeFileSync(join(copy, "icon.png"), icon); change?.(copy); } });
  const path = join(work, `${name}.crx`);
  writeFileSync(path, crx3(readFileSync(zip), packKey));
  return path;
};
const holder = () => readdirSync(join(hush.dir, "User Data")).map(profile => join(hush.dir, "User Data", profile, "Extensions"))
  .find(dir => existsSync(dir) && readdirSync(dir).includes(id))!;
const filesIn = (dir: string): string[] => readdirSync(dir, { recursive: true }).map(String)
  .filter(path => statSync(join(dir, path)).isFile()).sort();
const addFromStore = async (extension: string, name: string) => {
  const from = hush.log().length;
  // The store's answer reaches the page a few hops after the install's log line, so a quit before it closes the socket under the eval.
  const answered = manager.evaluate(text => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "store", text }), extension);
  const asked = await hush.waitFor("the add prompt", s => s.permission?.title === `Add “${name}”?`);
  await allowHere(asked);
  await until("the add", () => hush.log().slice(from).includes(`extension file installed: ${extension} `));
  expect(await answered).toEqual({ ok: true });
  return asked.permission;
};
const updatesFile = () => join(hush.dir, "extension-updates.json");
const shares = () => existsSync(join(hush.dir, "extensions.json"))
  ? JSON.parse(readFileSync(join(hush.dir, "extensions.json"), "utf8")) as { shared: { id: string }[]; removals: Record<string, string[]> }
  : { shared: [], removals: {} };
const profileOf = (space: string): string => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces.find((s: any) => s.id === space).profile;
// WebKit keeps an extension's storage in a folder named by its id inside the profile's own WebExtensions folder.
const dataOf = (space: string, extension: string) => join(hush.dir, "User Data", profileOf(space), "WebExtensions", extension);
const holding = async (space: string) => ((await hush.call("debug.extensions", { space })).list as any[]).map(made => made.id as string);
const box = (on: Page, selector: string) => on.evaluate(selector => {
  const at = document.querySelector(selector)!.getBoundingClientRect();
  return { x: at.x, y: at.y, w: at.width, h: at.height };
}, selector);
const allowHere = async (ask: any) => {
  if (ask.permission.everywhere?.on) {
    await hush.click(...center(ask.permission.everywhere.frame));
    ask = await hush.waitFor("the switch off", s => s.permission?.everywhere?.on === false);
  }
  await hush.click(...center(ask.permission.allow));
};
const press = async (on: Page, selector: string) => {
  const [at, { sidebar: { card } }] = [await box(on, selector), await hush.state()];
  await hush.click(card.x + at.x + at.w / 2, card.y + at.y + at.h / 2);
};
const keyed = (name: string) => `[data-key="${name}"]`;
const toList = async () => {
  if (await manager.evaluate(() => new URLSearchParams(location.search).has("id"))) await press(manager, keyed("back"));
  await until("the list", () => manager.evaluate(() => !new URLSearchParams(location.search).has("id") && document.querySelector(".hd") !== null));
};
const toDetail = async (of: string) => {
  await toList();
  await manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
  await until("its row", () => manager.evaluate(selector => document.querySelector(selector) !== null, keyed(`open:${of}`)));
  await press(manager, keyed(`open:${of}`));
  await until("its detail", () => manager.evaluate(of => new URLSearchParams(location.search).get("id") === of && document.querySelector(".top") !== null, of));
};
const check = async () => {
  await toList();
  await press(manager, keyed("check"));
};
// The scenario drives the extension from its own page in a task's window, which asks the worker for each command.
const openPage = async (name: string, extension = id, space = "general") => {
  const started = await hush.call("task.start", { name, space, allow: ["*"] });
  const opened = await hush.pageFor(started.targetIDs[0]);
  await opened.goto(`chrome-extension://${extension}/page.html`);
  await opened.waitForFunction(() => document.title === "Face Ready", undefined, { timeout: 8000 });
  return opened;
};
const ask = (command: string, arg?: unknown) => page.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
const heardFrom = async (mark: number) => ((await ask("heard")) as any[]).slice(mark);
const heardCount = async () => ((await ask("heard")) as any[]).length;
const sites = (s: any) => s.notifications.filter((n: any) => n.site !== undefined);
const say = (on: Page, op: string, arg: unknown = {}) => on.evaluate(([op, arg]) => (globalThis as any).__hushFaceSay(op, arg), [op, arg] as const);
const restingWorker = async (on: Page, pages: number) => until("the worker's port to rest", async () => (await say(on, "test.ports")) === pages, 60);
// A test run alone under -t has no build or page from the first two tests, so it adds the build and opens the page itself.
const faceAdded = async () => {
  if ((await holding("general")).includes(id)) return;
  storeAnswers.set(id, pack("face10", key, m => { m.version = "1.0"; }));
  storeVersions.set(id, "1.0");
  await addFromStore(id, "Hush Face");
};
const faceReady = async (task = "face") => {
  await faceAdded();
  if (!page) page = await openPage(task);
};
// A test run alone finds the build still at 1.0, so it takes the update the update test makes.
const faceUpdated = async () => {
  await faceAdded();
  if (existsSync(join(holder(), id, "1.1"))) return;
  storeVersions.set(id, "1.1");
  storeAnswers.set(id, pack("face11", key, m => { m.version = "1.1"; }));
  await check();
  await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Face to 1.1");
};

// The copy holds every file the build shipped as it shipped it but manifest.json, and the face's own files beside them.
const expectFaced = (version: string, shipped: string) => {
  const copy = join(holder(), id, version);
  const kept = filesIn(shipped);
  expect(filesIn(copy)).toEqual([...kept, ...faceFiles].sort());
  for (const file of kept.filter(f => f !== "manifest.json")) {
    expect(readFileSync(join(copy, file)).equals(readFileSync(join(shipped, file)))).toBe(true);
  }
  const original = JSON.parse(readFileSync(join(shipped, "manifest.json"), "utf8"));
  expect(readFileSync(join(copy, "hush-face/manifest.json")).equals(readFileSync(join(shipped, "manifest.json")))).toBe(true);
  const faced = JSON.parse(readFileSync(join(copy, "manifest.json"), "utf8"));
  // The page's config rides in the manifest WebKit loads, under the profile's key, which no file the build shipped can hold.
  const page = { hush: 3, host: "dev.hla.hush.face", workerMark: "worker:", agent: chromeAgent, original, test: true, scoped: true, wake: "hush-face-wake", key: expect.stringMatching(/^[0-9A-F-]{36}$/) };
  expect(faced).toEqual({ ...original, background: { service_worker: "hush-face-worker.js" }, permissions: [...original.permissions, "nativeMessaging"],
    commands: { "hush-face-wake": { description: "Hush" } }, hush_face: page });
  expect(faced.hush_face.key).toBe(readFileSync(join(holder(), "..", "chrome-face-key"), "utf8"));
  expect(readFileSync(join(copy, "hush-face-worker.js"), "utf8")).toBe(`importScripts("/hush-face/config.js", "/hush-face/face.js", "/hush-face/scope.js", "/bg.js");\n`);
  return copy;
};

test("a store install gets the face, which changes only manifest.json and keeps the id, and the user's ask names only what the build asked for", async () => {
  storeAnswers.set(id, pack("face10", key, m => { m.version = "1.0"; }));
  storeVersions.set(id, "1.0");
  const asked = await addFromStore(id, "Hush Face");
  expect(asked.lines).not.toContain("Communicate with cooperating native applications");
  const listed = (await hush.call("debug.extensions", { space: "general" })).list.find((e: any) => e.id === id);
  expect(listed).toMatchObject({ id, name: "Hush Face", enabled: true });
  expectFaced("1.0", join(work, "face10"));
  expect(hush.log()).not.toContain(`extension ${id} loads with no face`);
  // This tab was made before the profile's first store build, so only the face Hush adds to live tabs gives its extension frames Chrome's look.
  const framed = await early.evaluate(id => new Promise(done => {
    addEventListener("message", event => { if (event.data?.hushFrame) done(event.data.hushFrame); });
    setTimeout(() => done("no answer"), 8000);
    const frame = document.createElement("iframe");
    frame.src = `chrome-extension://${id}/frame.html`;
    document.body.append(frame);
  }), id);
  expect(framed).toBe(chromeAgent);
  await hush.call("task.end", { name: "early" });
});

test("the worker and the extension's own page read Chrome's agent, the shipped manifest and Chrome's answers", async () => {
  await faceReady();
  const facts = await ask("facts");
  expect(facts).toMatchObject({
    id, agent: chromeAgent, vendor: "Google Inc.", browser: "undefined", version: "1.0", worker: "bg.js",
    permissions: ["notifications", "idle", "offscreen", "storage", "clipboardWrite", "clipboardRead", "sidePanel", "management", "scripting"],
    worlds: { ISOLATED: "ISOLATED", MAIN: "MAIN" },
    styles: { AUTHOR: "AUTHOR", USER: "USER" },
    contextTypes: { TAB: "TAB", POPUP: "POPUP", BACKGROUND: "BACKGROUND", OFFSCREEN_DOCUMENT: "OFFSCREEN_DOCUMENT", SIDE_PANEL: "SIDE_PANEL", DEVELOPER_TOOLS: "DEVELOPER_TOOLS" },
    // The face added nativeMessaging for itself, so the build's own checks answer from the manifest it shipped.
    holdsNative: false,
    holdsOwn: true,
    all: ["clipboardRead", "clipboardWrite", "idle", "management", "notifications", "offscreen", "scripting", "sidePanel", "storage"],
    panels: [],
    managed: {},
    managedSet: "This is a read-only store.",
    panel: { enabled: true, path: "page.html" },
    behavior: { openPanelOnActionClick: false },
    self: { id, name: "Hush Face", version: "1.0", enabled: true, installType: "normal", type: "extension" },
    everyone: [id],
    dispose: ["symbol", "symbol", true],
  });
  // A worker lives in no document, so Chrome gives it no address.
  expect(facts.background).toEqual([{ contextType: "BACKGROUND", contextId: expect.any(String), tabId: -1, windowId: -1, frameId: -1, incognito: false }]);
  expect(facts.contexts.map((c: any) => c.contextType)).toContain("BACKGROUND");
  expect(await page.evaluate(() => (globalThis as any).looks())).toEqual({
    agent: chromeAgent, browser: "undefined", version: "1.0", notifications: "function", idle: "function", offscreen: "function", dispose: ["symbol", "symbol", true],
  });
});

test("a worker's storage.session and storage.local each read their own area, though WebKit's areas share one get", async () => {
  await faceReady();
  expect(await ask("areas")).toEqual({ local: "local", session: "session", same: false });
});

test("a test instance logs a worker's uncaught Error with its name and message before its stack, and a thrown value that isn't one as it is", async () => {
  await faceReady();
  const from = hush.log().length;
  const mark = `face-throw-${Date.now()}`;
  for (const [kind, value] of [["error", `${mark} thrown`], ["rejection", `${mark} rejected`], ["plain", `${mark} plain`],
    ["plainRejection", { mark, said: "rejected plain" }]] as const) await ask("throwLater", [kind, value]);
  const lines = () => hush.log().slice(from).split("\n").filter(line => line.includes(`webkit: extension ${id}'s worker threw: `) && line.includes(mark))
    .map(line => line.slice(line.indexOf(" threw: ") + 8));
  await until("the four lines", () => lines().length >= 4);
  const found = (start: string) => lines().find(line => line.startsWith(start)) ?? lines();
  expect(found(`TypeError: ${mark} thrown `)).toMatch(new RegExp(`^TypeError: ${mark} thrown \\S*bg\\.js:\\d+:\\d+`));
  expect(found(`RangeError: ${mark} rejected `)).toMatch(new RegExp(`^RangeError: ${mark} rejected \\S*bg\\.js:\\d+:\\d+`));
  expect(found(`${mark} plain`)).toMatch(new RegExp(`^${mark} plain at chrome-extension://${id}/bg\\.js:\\d+:\\d+$`));
  expect(found(`{"mark":"${mark}"`)).toBe(`{"mark":"${mark}","said":"rejected plain"}`);
});

test("chrome.notifications shows Hush's banner, and its click, its buttons, its close and clear reach the worker", async () => {
  await faceReady();
  const mark = await heardCount();
  expect(await ask("notify")).toBe("n1");
  const shown = await hush.waitFor("the banner", s => sites(s).some((n: any) => n.title === "Face Title"));
  const banner = sites(shown).find((n: any) => n.title === "Face Title");
  expect(banner).toMatchObject({ subtitle: "Hush Face", body: "Face message", icon: true,
    buttons: [{ index: 0, title: "First" }, { index: 1, title: "Second" }] });
  expect(await ask("notes")).toEqual(["n1"]);
  expect(await ask("missing")).toBe("Some of the required properties are missing: type, iconUrl, title and message.");

  await hush.call("debug.notification", { site: banner.site, button: 1 });
  await until("the button press", async () => (await heardFrom(mark)).length === 1);
  expect(await heardFrom(mark)).toEqual([["button", "n1", 1]]);
  expect(await ask("notes")).toEqual([]);

  const other = await ask("notifyAgain");
  expect(other).toMatch(/^[0-9a-f-]{36}$/);
  const second = sites(await hush.waitFor("the second banner", s => sites(s).some((n: any) => n.title === "Second Title")))
    .find((n: any) => n.title === "Second Title");
  await hush.call("debug.notification", { site: second.site });
  await until("the click", async () => (await heardFrom(mark)).length === 2);
  expect((await heardFrom(mark))[1]).toEqual(["clicked", other]);

  expect(await ask("notify")).toBe("n1");
  const third = sites(await hush.waitFor("the banner again", s => sites(s).some((n: any) => n.title === "Face Title"))).find((n: any) => n.title === "Face Title");
  await hush.call("debug.notification", { site: third.site, dismiss: true });
  await until("the close", async () => (await heardFrom(mark)).length === 3);
  expect((await heardFrom(mark))[2]).toEqual(["closed", "n1", true]);

  expect(await ask("notify")).toBe("n1");
  await hush.waitFor("the banner a third time", s => sites(s).some((n: any) => n.title === "Face Title"));
  expect(await ask("clear", "n1")).toBe(true);
  await hush.waitFor("the banner gone", s => !sites(s).some((n: any) => n.title === "Face Title"));
  await until("the clear's close", async () => (await heardFrom(mark)).length === 4);
  expect((await heardFrom(mark))[3]).toEqual(["closed", "n1", false]);
  expect(await ask("clear", "n1")).toBe(false);
  // The face always sends a string id, so Hush answers any other id with an error.
  for (const op of ["notify.create", "notify.update", "notify.clear"]) {
    const answer = await Promise.race([ask("reach", ["dev.hla.hush.face", { op, id: 5, type: "basic", title: "t", message: "m" }]), Bun.sleep(5000).then(() => "no answer")]);
    expect([op, answer]).toEqual([op, { error: "The notification's id must be a string." }]);
  }
});

test("a resting worker and its page that both listen each hear one click", async () => {
  await faceReady();
  await page.evaluate(() => (globalThis as any).listenClicks());
  const mark = await heardCount();
  expect(await ask("notify")).toBe("n1");
  const banner = sites(await hush.waitFor("the banner", s => sites(s).some((n: any) => n.title === "Face Title"))).find((n: any) => n.title === "Face Title");
  // Only the page's port stays, so the worker hears the click only through a wake.
  await restingWorker(page, 1);
  await hush.call("debug.notification", { site: banner.site });
  await until("the worker's click", async () => (await heardFrom(mark)).length === 1);
  await page.waitForFunction(() => (globalThis as any).pageHeard.length === 1, undefined, { timeout: 5000 });
  expect(await heardFrom(mark)).toEqual([["clicked", "n1"]]);
  expect(await page.evaluate(() => (globalThis as any).pageHeard)).toEqual([["clicked", "n1"]]);
  await ask("clearAll");
});

test("chrome.idle answers from the Mac's idle time and lock, and onStateChanged hears locked, idle and active", async () => {
  await faceReady();
  // A test can't lock the Mac, so the test instance's face takes a reading the test sets.
  await ask("stand", { idle: 0, locked: false });
  expect(await ask("idle", 15)).toBe("active");
  let mark = await heardCount();
  await ask("stand", { idle: 0, locked: true });
  await until("the lock", async () => (await heardFrom(mark)).length === 1);
  expect(await heardFrom(mark)).toEqual([["idle", "locked"]]);
  expect(await ask("idle", 15)).toBe("locked");

  mark = await heardCount();
  await ask("interval", 15);
  await ask("stand", { idle: 100, locked: false });
  await until("idle", async () => (await heardFrom(mark)).length === 1);
  expect(await heardFrom(mark)).toEqual([["idle", "idle"]]);
  expect(await ask("idle", 15)).toBe("idle");
  expect(await ask("idle", 3600)).toBe("active");
  await ask("stand", { idle: 0, locked: false });
  await until("active", async () => (await heardFrom(mark)).length === 2);
  expect((await heardFrom(mark))[1]).toEqual(["idle", "active"]);

  // The reading moves on with the clock, so only Hush's own timer sees the Mac pass 15 s idle 3 s from now.
  mark = await heardCount();
  await ask("stand", { idle: 12, locked: false });
  expect(await heardFrom(mark)).toEqual([]);
  await until("the timer's look", async () => (await heardFrom(mark)).length === 1);
  expect(await heardFrom(mark)).toEqual([["idle", "idle"]]);
  await ask("stand", { idle: 0, locked: false });
  await until("active again", async () => (await heardFrom(mark)).length === 2);

  // macOS tells Hush of a lock with a notice every app hears, so the test instance follows names of its own.
  mark = await heardCount();
  await say(page, "test.lock", { locked: true });
  await until("the notice of a lock", async () => (await heardFrom(mark)).length === 1);
  expect(await ask("idle", 15)).toBe("locked");
  await say(page, "test.lock", { locked: false });
  await until("the notice of an unlock", async () => (await heardFrom(mark)).length === 2);
  expect(await heardFrom(mark)).toEqual([["idle", "locked"], ["idle", "active"]]);
});

test("the worker's last idle listener going stops Hush's idle timer, and a new one starts it", async () => {
  await faceReady();
  expect(await say(page, "test.armed")).toBe(true);
  await ask("idleOff");
  await until("the timer's stop", async () => (await say(page, "test.armed")) === false, 50);
  await ask("idleOn");
  await until("the timer's start", async () => (await say(page, "test.armed")) === true, 50);
});

test("chrome.offscreen gives one hidden page, where a copy reaches the pasteboard and a read gets it back", async () => {
  await faceReady();
  expect(await ask("offscreen", "copied by the face")).toEqual({
    has: [false, true, false],
    twice: "Only a single offscreen document may be created.",
    listed: [`chrome-extension://${id}/offscreen.html`],
    // WebKit writes the clipboard itself but refuses a read with no click, so the read goes through Hush.
    copied: { value: "copied by the face" },
    closedTwice: "No current offscreen document.",
  });
  expect((await hush.state()).clipboard).toBe("copied by the face");
});

test("a worker's WebSocket talks to the server with a real socket's events and close codes, and the worker keeps answering", async () => {
  await faceReady();
  // WebKit blocks the well-known ports and fires only an error there, so the refused socket goes to a port this test just closed.
  const gone = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: () => new Response("") });
  const shut = `ws://127.0.0.1:${gone.port}/`;
  gone.stop(true);
  const before = await ask("ping");
  const url = echo.url("/sync");
  expect(await ask("socket", url)).toEqual([
    ["made", 0, url], ["open", 1, "face"], ["text", "ping"], ["bytes", [1, 2, 3]], ["close", 4001, "bye", true, 3],
  ]);
  expect(await ask("closeOwn", url)).toEqual([1000, "done", true]);
  expect(await ask("refused", shut)).toEqual(["error", 1006, false]);
  expect(await ask("badSocket")).toEqual(["SyntaxError", "SyntaxError", "SyntaxError"]);
  // The socket is the extension's own, from its own origin.
  expect(echo.asks()).toEqual([
    { origin: `chrome-extension://${id}`, protocols: "face, spare" }, { origin: `chrome-extension://${id}`, protocols: null },
  ]);
  // The same worker answers after the sockets, so nothing froze or restarted it.
  expect(await ask("ping")).toEqual(before);
  expect((await ask("facts")).version).toBe("1.0");
});

test("a relay page that never loads closes its sockets for the worker as dropped ones, and the next socket works", async () => {
  await faceReady();
  expect(await say(page, "test.relayFails")).toBe(true);
  const url = echo.url("/sync");
  expect(await Promise.race([ask("refused", url), Bun.sleep(5000).then(() => "no close")])).toEqual(["error", 1006, false]);
  expect(hush.log()).toContain("webkit: a worker's socket page didn't load, so its sockets close");
  await until("the relay's end", async () => (await say(page, "test.relay")) === false, 50);
  expect(await ask("socket", url)).toEqual([
    ["made", 0, url], ["open", 1, "face"], ["text", "ping"], ["bytes", [1, 2, 3]], ["close", 4001, "bye", true, 3],
  ]);
});

test("a socket id or a close code from the worker's port that isn't a whole number opens, sends to and closes no socket", async () => {
  await faceReady();
  // A socket the face holds keeps its port up for the posts, and the raw id 9001 is past any id the face gives out.
  expect(await ask("holdSocket", echo.url("/raw-holder"))).toBe(1);
  const opens = ["1", 1.5, true, null].map((sid, i) => ({ op: "ws.open", sid, url: echo.url(`/bad-${i}`) }));
  expect(await ask("postRaw", [...opens, { op: "ws.open", sid: 9001, url: echo.url("/raw") }])).toBe(true);
  await until("the raw socket", () => echo.opened().includes("/raw"));
  const aimed = ["9001", 9001.5, true, null].flatMap(sid => [{ op: "ws.send", sid, text: "close-me" }, { op: "ws.close", sid, code: 4200, reason: "" }]);
  // A code the relay can't use closes the socket with no code, so a bad code that got through would show as 1005.
  const codes = [true, "4300"].map(code => ({ op: "ws.close", sid: 9001, code }));
  expect(await ask("postRaw", [...aimed, ...codes, { op: "ws.close", sid: 9001, code: 4100, reason: "" }])).toBe(true);
  await until("the raw socket's close", () => echo.closed().includes("/raw"));
  expect(await ask("release")).toBe(true);
  await until("the holder's close", () => echo.closed().includes("/raw-holder"));
  expect({ opened: echo.opened().filter(path => path.startsWith("/bad-")), codes: echo.codes().filter(line => line.startsWith("/raw")) })
    .toEqual({ opened: [], codes: ["/raw 4100", "/raw-holder 1000"] });
});

test("each chrome name nothing builds logs once for the extension", async () => {
  await faceReady();
  expect(await ask("unbuilt")).toEqual(["undefined", "undefined", "undefined"]);
  const lines = (name: string) => hush.log().split("\n").filter(line => line.includes(`webkit: extension ${id} reached chrome.${name}, not built`)).length;
  await until("the lines", () => lines("readingList") === 1 && lines("runtime.getPackageDirectoryEntry") === 1);
  expect(await ask("unbuilt")).toEqual(["undefined", "undefined", "undefined"]);
  await ask("ping");
  expect([lines("readingList"), lines("runtime.getPackageDirectoryEntry")]).toEqual([1, 1]);
  // A build that reaches for name after name stops filling the log at 50.
  expect(await ask("unbuiltMany", 60)).toBe(60);
  const capped = `webkit: extension ${id} reached 50 names not built, so Hush logs no more of them this launch`;
  await until("the cap", () => hush.log().includes(capped));
  await ask("ping");
  const all = hush.log().split("\n");
  expect(all.filter(line => line.includes(`webkit: extension ${id} reached chrome.`)).length).toBe(50);
  expect(all.filter(line => line.includes(capped)).length).toBe(1);
  await hush.call("task.end", { name: "face" });
});

test("Developer options lists the chrome names a build reached that Hush lacks on that build's page, and another build's page says none so far", async () => {
  await faceAdded();
  page = await openPage("missed");
  expect(await ask("unbuilt")).toEqual(["undefined", "undefined", "undefined"]);
  const post = (body: Record<string, unknown>) => manager.evaluate(body => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage(body), body);
  const quiet = packKey();
  storeAnswers.set(quiet.id, pack("quiet", quiet, m => {
    m.name = "Hush Face Quiet";
    m.action.default_title = "Hush Face Quiet Action";
    delete m.side_panel;
  }));
  await addFromStore(quiet.id, "Hush Face Quiet");
  const missed = ((await post({ verb: "detail", id })) as any).missed as string[];
  expect(missed).toEqual([...missed].sort());
  expect(missed).toContain("readingList");
  expect(missed).toContain("runtime.getPackageDirectoryEntry");
  expect(((await post({ verb: "detail", id: quiet.id })) as any).missed).toEqual([]);

  const rows = () => manager.evaluate(() => {
    const section = [...document.querySelectorAll(".sec")].find(sec => sec.querySelector("h2")?.textContent === "For developers");
    return section ? Object.fromEntries([...section.querySelectorAll(".ln")].map(line => [line.querySelector("span")!.textContent, line.querySelector("code")?.textContent ?? ""])) : null;
  });
  const reread = () => manager.evaluate(() => { window.dispatchEvent(new Event("focus")); });
  expect(await post({ verb: "developer", on: false })).toEqual({ ok: true });
  await toDetail(id);
  expect(await rows()).toBeNull();
  expect(await post({ verb: "developer", on: true })).toEqual({ ok: true });
  await reread();
  await until("the developer section", async () => (await rows()) !== null);
  const calls = (await rows())!["Calls Hush doesn't have"];
  expect(calls).toContain("chrome.readingList");
  expect(calls).toContain("chrome.runtime.getPackageDirectoryEntry");
  await hush.capture("extension-detail-missed");
  await toDetail(quiet.id);
  await reread();
  await until("the quiet build's section", async () => (await rows()) !== null);
  expect((await rows())!["Calls Hush doesn't have"]).toBe("none so far");
  expect(await post({ verb: "developer", on: false })).toEqual({ ok: true });
  await toList();
  void post({ verb: "remove", id: quiet.id });
  await hush.click(...center((await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Face Quiet”?")).permission.allow));
  await hush.waitFor("the build gone", s => s.permission === null);
  await hush.call("task.end", { name: "missed" });
});

test("a wake the worker never hears is tried again, so the queued click still reaches it", async () => {
  await faceAdded();
  page = await openPage("drop");
  const mark = await heardCount();
  expect(await ask("notify")).toBe("n1");
  const banner = sites(await hush.waitFor("the banner", s => sites(s).some((n: any) => n.title === "Face Title"))).find((n: any) => n.title === "Face Title");
  await restingWorker(page, 0);
  const wakes = ((await say(page, "test.seen")) as any).wake ?? 0;
  await say(page, "test.dropWake");
  await hush.call("debug.notification", { site: banner.site });
  // A message from the page would wake the worker itself, so the wait reads only Hush's side until the queue drains.
  await until("the second wake to deliver the click", async () => {
    const seen = (await say(page, "test.seen")) as any;
    return seen.wake - wakes === 1 && seen.queued === 0;
  }, 120);
  const seen = (await say(page, "test.seen")) as any;
  expect([seen["wake dropped"], seen.wake - wakes]).toEqual([1, 1]);
  expect(await heardFrom(mark)).toEqual([["clicked", "n1"]]);
  await ask("clearAll");
  await hush.call("task.end", { name: "drop" });
});

const dropLine = `webkit: extension ${id}'s worker didn't wake for`;
const dropLines = () => hush.log().split("\n").filter(line => line.includes(dropLine));
const seenNow = async () => (await say(page, "test.seen")) as Record<string, number>;

test("a queued event the worker never wakes for gets four wakes in all, then drops with one line", async () => {
  await faceAdded();
  page = await openPage("lost");
  await restingWorker(page, 0);
  const before = await seenNow();
  const logged = dropLines().length;
  await say(page, "test.dropWake", { count: 1000, every: 0.05 });
  await say(page, "test.idle", { idle: 0, locked: true });
  await until("the drop", async () => ((await seenNow()).drop ?? 0) > (before.drop ?? 0));
  const seen = await seenNow();
  expect([seen["wake dropped"] - (before["wake dropped"] ?? 0), (seen.wake ?? 0) - (before.wake ?? 0), seen.drop - (before.drop ?? 0), seen.queued]).toEqual([4, 0, 1, 0]);
  expect(dropLines().slice(logged)).toEqual([expect.stringContaining(`${dropLine} 1 events, so they're dropped`)]);
});

test("the drop line stops at 50 for an extension and says so once", async () => {
  await faceAdded();
  if (!page) {
    page = await openPage("lost");
    await restingWorker(page, 0);
    const had = (await seenNow()).drop ?? 0;
    await say(page, "test.dropWake", { count: 1000, every: 0.05 });
    await say(page, "test.idle", { idle: 0, locked: true });
    await until("the first drop", async () => ((await seenNow()).drop ?? 0) > had);
  }
  const capped = `webkit: extension ${id}'s worker dropped events 50 times, so Hush logs no more of its drops this launch`;
  // The last test left the Mac locked, so each turn flips the lock, queues one event and drops it, and three turns run past the 50th line.
  let locked = true;
  for (let turn = 0, past = 0; past < 3 && turn < 70; turn++) {
    const had = (await seenNow()).drop ?? 0;
    locked = !locked;
    await say(page, "test.idle", { idle: 0, locked });
    await until("a drop", async () => ((await seenNow()).drop ?? 0) > had);
    if (dropLines().length >= 50) past++;
  }
  expect([dropLines().length, hush.log().split("\n").filter(line => line.includes(capped)).length]).toEqual([50, 1]);
  await say(page, "test.dropWake", { count: 0, every: 0.05 });
  const hear = async (now: boolean) => {
    const had = (await seenNow())["event idle.onStateChanged"] ?? 0;
    await say(page, "test.idle", { idle: 0, locked: now });
    await until("the worker to hear the lock change", async () => ((await seenNow())["event idle.onStateChanged"] ?? 0) > had);
  };
  if (!locked) await hear(true);
  await hear(false);
  await say(page, "test.dropWake", { count: 0 });
  await hush.call("task.end", { name: "lost" });
});

test("a list's items and a progress note's percent read as lines, an icon outside the folder or past 1 MB is dropped, and the 51st note closes the oldest", async () => {
  await faceAdded();
  page = await openPage("notes");
  expect(await ask("notifyKinds")).toEqual(["list", "progress"]);
  const kinds = sites(await hush.waitFor("the list and progress banners", s => ["List Title", "Progress Title"].every(t => sites(s).some((n: any) => n.title === t))));
  expect(kinds.find((n: any) => n.title === "List Title").body).toBe("List message\nOne: first\nTwo: second");
  expect(kinds.find((n: any) => n.title === "Progress Title").body).toBe("Progress message\n42%");

  // A real image one folder above the copy, so only the folder check keeps it out.
  writeFileSync(join(holder(), id, "outside.png"), icon);
  await ask("notifyIcon", ["outside", `chrome-extension://${id}/..%2Foutside.png`]);
  await ask("notifyBig", 1_100_000);
  await ask("notifyIcon", ["inside", "icon.png"]);
  const titles = ["outside Title", "big Title", "inside Title"];
  const icons = sites(await hush.waitFor("the icon banners", s => titles.every(t => sites(s).some((n: any) => n.title === t))));
  expect(titles.map(t => icons.find((n: any) => n.title === t).icon)).toEqual([false, false, true]);

  await ask("clearAll");
  expect(await ask("notes")).toEqual([]);
  const mark = await heardCount();
  await ask("notifyMany", 51);
  const live = (await ask("notes")) as string[];
  expect([live.length, live.includes("m0"), live.includes("m50")]).toEqual([50, false, true]);
  await until("the oldest's close", async () => (await heardFrom(mark)).some(e => e[0] === "closed" && e[1] === "m0"));
  expect((await heardFrom(mark)).filter(e => e[0] === "closed").map(e => e[1])).toEqual(["m0"]);
  await ask("clearAll");
});

test("getContexts names a tab's document the same each time, and the clipboard reads only while the extension shows one", async () => {
  await faceReady("notes");
  const first = (await ask("contexts")) as any[];
  const again = (await ask("contexts")) as any[];
  // WebKit's own tab names the tab and its window, and the page's document keeps its id between calls.
  const tab = first.find(c => c.contextType === "TAB");
  const { tabId, windowId, documentId } = tab;
  expect(tab).toMatchObject({ documentUrl: `chrome-extension://${id}/page.html`, documentId: expect.stringMatching(/^[0-9A-F]{32}$/),
    tabId: expect.any(Number), windowId: expect.any(Number) });
  expect([tabId >= 0, windowId >= 0]).toEqual([true, true]);
  expect(again.find(c => c.contextType === "TAB")).toMatchObject({ tabId, windowId, documentId });

  await hush.call("debug.clipboard", { text: "read by the face" });
  expect(await ask("reach", ["dev.hla.hush.face", { op: "clip.read" }])).toEqual({ value: "read by the face" });
  expect(await ask("clipLater")).toBe(true);
  await hush.call("task.end", { name: "notes" });
  const told = sites(await hush.waitFor("the worker's read", s => sites(s).some((n: any) => n.title === "Clip Read"))).find((n: any) => n.title === "Clip Read");
  expect(told.body).toBe("refused The clipboard is read only from an extension's own document.");
  page = await openPage("crash");
  await ask("clearAll");
  const next = ((await ask("contexts")) as any[]).find(c => c.contextType === "TAB");
  expect([next.contextId === tab.contextId, next.documentId === documentId]).toEqual([false, false]);
});

test("the extension's documents end with their process, and its next socket and offscreen document work", async () => {
  await faceReady("crash");
  const before = ((await ask("ping")) as any).started;
  expect(await ask("holdSocket", echo.url("/held"))).toBe(1);
  await ask("holdOffscreen");
  expect(await ask("hasOffscreen")).toBe(true);
  // WebKit runs every document of one extension in one content process, so the kill ends the worker and this page too.
  await page.evaluate(() => (globalThis as any).__hushFaceSay("test.kill", { which: "relay" })).catch(() => null);
  await until("the socket's end", () => echo.closed().includes("/held"));
  await until("the document's end", () => hush.log().includes(`webkit: extension ${id}'s offscreen document ended with its process`));
  await hush.call("task.end", { name: "crash" });
  page = await openPage("crash2");
  // The worker that held the socket ended with the process, so no close reaches it and the next socket is what counts.
  expect([((await ask("ping")) as any).started === before, await ask("heard")]).toEqual([false, []]);
  expect(await ask("hasOffscreen")).toBe(false);
  const url = echo.url("/sync");
  expect(await ask("socket", url)).toEqual([
    ["made", 0, url], ["open", 1, "face"], ["text", "ping"], ["bytes", [1, 2, 3]], ["close", 4001, "bye", true, 3],
  ]);
  expect((await ask("offscreen", "after the crash")).copied).toEqual({ value: "after the crash" });
  // FaceRelay sets the content controller of the configuration it reads, so the read must be a copy.
  expect(((await say(page, "test.config")) as any).copies).toBe(true);
  await hush.call("task.end", { name: "crash2" });
});

test("an optional permission only the face serves opens its calls once the user grants it through Hush's ask, and the grant is kept", async () => {
  const optional = packKey();
  storeAnswers.set(optional.id, pack("optional", optional, m => {
    m.name = "Hush Face Optional";
    m.action.default_title = "Hush Face Optional Action";
    m.permissions = ["storage"];
    m.optional_permissions = ["idle", "notifications", "offscreen"];
    delete m.side_panel;
  }));
  await addFromStore(optional.id, "Hush Face Optional");
  const opened = await openPage("optional", optional.id);
  const on = (command: string, arg?: unknown) => opened.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
  const lacks = (name: string) => `The extension doesn't hold the ${name} permission.`;
  expect(await opened.evaluate(() => (globalThis as any).looks())).toMatchObject({ notifications: "function", idle: "function", offscreen: "function" });
  expect(await on("optionalUse")).toEqual({ idle: lacks("idle"), offscreen: lacks("offscreen"), notes: lacks("notifications") });
  expect(await on("holds", ["idle"])).toBe(false);

  const granted = on("request", ["idle", "notifications"]);
  // Chrome warns for notifications and not for idle, so the ask names the one line.
  const asked = await hush.waitFor("Hush's ask", s => s.permission?.lines?.includes("Display notifications"));
  expect(asked.permission.lines).toEqual(["Display notifications"]);
  await allowHere(asked);
  expect(await granted).toBe(true);
  expect([await on("holds", ["idle", "notifications"]), await on("holds", ["offscreen"])]).toEqual([true, false]);
  expect(await on("optionalUse")).toEqual({ idle: null, offscreen: lacks("offscreen"), notes: null });
  // offscreen warns for nothing, so Chrome grants it with no ask, and a wait for one would hang.
  expect(await Promise.race([on("request", ["offscreen"]), Bun.sleep(5000).then(() => "no answer")])).toBe(true);
  expect((await hush.state()).permission).toBeNull();
  expect(await on("holds", ["offscreen"])).toBe(true);
  const kept = readdirSync(hush.dir, { recursive: true }).map(String).find(path => path.endsWith("chrome-face.json"))!;
  expect(JSON.parse(readFileSync(join(hush.dir, kept), "utf8"))[optional.id]).toEqual(["idle", "notifications", "offscreen"]);
  await hush.call("task.end", { name: "optional" });
});

test("a saved grant of all hosts goes once an update stops asking for them", async () => {
  const wide = packKey();
  const wideBuild = (version: string, optional: string[]) => pack(`wide${version}`, wide, m => {
    m.name = "Hush Face Wide";
    m.version = version;
    m.action.default_title = "Hush Face Wide Action";
    m.permissions = ["storage"];
    m.optional_host_permissions = optional;
    delete m.side_panel;
  });
  storeAnswers.set(wide.id, wideBuild("1.0", ["<all_urls>"]));
  await addFromStore(wide.id, "Hush Face Wide");
  let opened = await openPage("wide", wide.id);
  const on = (command: string, arg?: unknown) => opened.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
  // The worker's request raised no ask on WebKit while the page's did, so the page asks.
  const granted = opened.evaluate(() => (globalThis as any).chrome.permissions.request({ origins: ["<all_urls>"] }));
  const asked = await hush.waitFor("Hush's ask", s => s.permission?.lines?.includes("Read and change all your data on all websites"));
  await allowHere(asked);
  expect(await granted).toBe(true);
  expect([await say(opened, "test.allHosts"), await on("holdsSites", ["<all_urls>"])]).toEqual([true, true]);
  expect(await hush.call("debug.extension", { file: wideBuild("1.1", []) })).toMatchObject({ ok: true, id: wide.id, outcome: "updated" });
  await hush.call("task.end", { name: "wide" });
  opened = await openPage("wide2", wide.id);
  expect([await say(opened, "test.allHosts"), await on("holdsSites", ["<all_urls>"])]).toEqual([false, false]);
  await hush.call("task.end", { name: "wide2" });
});

test("an uninstall closes the extension's sockets and its offscreen document", async () => {
  const gone = packKey();
  storeAnswers.set(gone.id, pack("gone", gone, m => {
    m.name = "Hush Face Gone";
    m.action.default_title = "Hush Face Gone Action";
    m.permissions = ["storage", "offscreen"];
    delete m.side_panel;
  }));
  await addFromStore(gone.id, "Hush Face Gone");
  const opened = await openPage("gone", gone.id);
  const on = (command: string, arg?: unknown) => opened.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
  expect(await on("holdSocket", echo.url("/held-socket"))).toBe(1);
  await on("holdOffscreen", new URL(echo.url()).port);
  await until("the document's socket", () => echo.opened().includes("/held-document"));
  await opened.evaluate(() => (globalThis as any).chrome.storage.local.set({ kept: "x".repeat(4096) }));
  const data = dataOf("general", gone.id);
  await until("its storage on the disk", () => existsSync(data));
  // The answer reaches the page a few hops after the uninstall's log line, so a quit before it closes the socket under the eval.
  const removed = manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), gone.id);
  const asked = await hush.waitFor("the remove prompt", s => s.permission?.title?.includes("Hush Face Gone"));
  await allowHere(asked);
  await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${gone.id}`));
  expect(await removed).toBe(true);
  await until("both sockets closed", () => ["/held-socket", "/held-document"].every(path => echo.closed().includes(path)));
  await until("its storage gone", () => !existsSync(data));
  await hush.call("task.end", { name: "gone" });
});

test("a worker that only listens stops when idle as an unfaced one does, and an event after the stop wakes it to hear it", async () => {
  await faceAdded();
  // The unfaced copy loads as WebKit's own unpacked extension, which has no chrome.idle and so no listener to keep.
  const wakeKey = packKey();
  storeAnswers.set(wakeKey.id, pack("wake", wakeKey, m => {
    m.name = "Hush Face Wake";
    m.action.default_title = "Hush Face Wake Action";
    m.permissions = ["storage", "idle", "notifications", "webNavigation"];
    m.host_permissions = ["http://127.0.0.1/*"];
    delete m.side_panel;
  }));
  pack("wakeplain", packKey(), m => {
    m.name = "Hush Face Plain";
    m.action.default_title = "Hush Face Plain Action";
    m.permissions = ["storage"];
    delete m.side_panel;
  });
  await addFromStore(wakeKey.id, "Hush Face Wake");
  const plain = await hush.call("debug.extension", { path: join(work, "wakeplain") });
  expect(plain.ok).toBe(true);
  const faced = await openPage("wake", wakeKey.id);
  const bare = await openPage("plain", plain.id);
  // The Mac's own reading can already be idle, so the reading starts active as the tests before leave it.
  await faced.evaluate(() => (globalThis as any).__hushFaceSay("test.idle", { idle: 0, locked: false }));
  const askOn = (on: Page, command: string) => on.evaluate(command => (globalThis as any).ask(command), command);
  const running = (extension: string) => faced.evaluate(id => (globalThis as any).__hushFaceSay("test.background", { id }), extension);
  // The face hides its wake from a scoped build's own list.
  expect(await askOn(faced, "commands")).not.toContain("hush-face-wake");
  // As Bitwarden does with webRequest, the worker listens on a command, so the worker WebKit starts next never says it listens.
  expect(await askOn(faced, "historyOn")).toBe(true);
  const tab = await hush.pageFor((await hush.call("task.start", { name: "push", space: "general", allow: ["*"] })).targetIDs[0]);
  await tab.goto(fixtures.url("/hello?push"));
  await tab.evaluate(() => history.pushState({}, "", "/hello?listened"));
  await until("the push heard", async () => JSON.stringify(await askOn(faced, "heard")).includes("/hello?listened"));

  // With no command listener left WebKit won't start a stopped worker for Hush's wake command, so Hush has to load it outright.
  expect(await askOn(faced, "unwake")).toBe(true);
  const [{ started }] = await Promise.all([askOn(faced, "ping"), askOn(bare, "ping")]);
  const from = Date.now();
  const stops = new Map<string, number>();
  while (stops.size < 2 && Date.now() - from < 70_000) {
    await Bun.sleep(500);
    for (const extension of [wakeKey.id, plain.id]) if (!stops.has(extension) && !(await running(extension))) stops.set(extension, Date.now() - from);
  }
  console.log("worker stops after", Object.fromEntries(stops));
  expect(stops.has(plain.id)).toBe(true);
  expect(stops.get(wakeKey.id) ?? Infinity).toBeLessThanOrEqual(stops.get(plain.id)! + 3000);

  // Hush keeps what the stopped worker listens to, so the state change starts it and the new worker hears it.
  await faced.evaluate(() => (globalThis as any).__hushFaceSay("test.idle", { idle: 100, locked: false }));
  await until("the wake", () => running(wakeKey.id), 50);
  const woke = await askOn(faced, "ping");
  expect(woke.started).toBeGreaterThan(started);
  await until("the event", async () => ((await askOn(faced, "heard")) as any[]).length > 0, 30);
  expect(await askOn(faced, "heard")).toEqual([["idle", "idle"]]);
  await faced.evaluate(() => (globalThis as any).__hushFaceSay("test.idle", { idle: 0, locked: false }));
  await until("active", async () => ((await askOn(faced, "heard")) as any[]).length === 2, 30);
  expect((await askOn(faced, "heard"))[1]).toEqual(["idle", "active"]);
  // Hush wakes the new worker for a push until it says it doesn't listen, then drops the push and wakes it for no later one.
  const wakeSeen = async () => (await say(faced, "test.seen")) as Record<string, number>;
  const mark = hush.log().length;
  await say(faced, "test.dropWake", { count: 0, every: 0.3 });
  const { wake: wakes } = await wakeSeen();
  await tab.evaluate(() => history.pushState({}, "", "/hello?unheard"));
  await until("the push to go", async () => { const now = await wakeSeen(); return now.wake > wakes && now.queued === 0; }, 50);
  const woken = (await wakeSeen()).wake;
  await tab.evaluate(() => history.pushState({}, "", "/hello?ignored"));
  await Bun.sleep(1000);
  const after = await wakeSeen();
  expect([after.wake - woken, after.queued]).toEqual([0, 0]);
  expect(hush.log().slice(mark)).not.toContain(`extension ${wakeKey.id}'s worker didn't wake`);
  expect(hush.log().slice(mark)).toContain(`extension ${wakeKey.id}'s worker no longer listens to webNavigation.historyState`);
  await say(faced, "test.dropWake", { count: 0 });
  await hush.call("task.end", { name: "push" });
  // An extension with no face keeps WebKit's own look, and an ordinary page looks as it did before any face.
  expect(await look(bare)).toEqual({ agent: (webLook as any).agent, browser: "object", chrome: "object", face: "undefined" });
  expect((webLook as any).agent).not.toContain("Chrome/");
  await bare.goto(fixtures.url("/hello"));
  expect(await look(bare)).toEqual(webLook);
  await hush.call("task.end", { name: "wake" });
  await hush.call("task.end", { name: "plain" });
});

test("Hush answers the face's own name, and every other name still goes to the helper an app left in Chrome's folder", async () => {
  const helper = join(runDir, "face-helper.pl");
  writeFileSync(helper, `#!/usr/bin/perl
binmode STDIN; binmode STDOUT; $| = 1;
while (read(STDIN, my $size, 4) == 4) {
  read(STDIN, my $message, unpack("V", $size));
  my $reply = '{"echo":' . $message . '}';
  print pack("V", length $reply), $reply;
}
`);
  chmodSync(helper, 0o755);
  const nativeKey = packKey();
  // Hush answers the face's own name before any helper, so a helper left under that name never runs.
  for (const name of ["dev.hla.hushverify", "dev.hla.hush.face"]) {
    writeFileSync(join(hosts, `${name}.json`), JSON.stringify({ name, description: "the face scenario's helper", path: helper, type: "stdio",
      allowed_origins: [`chrome-extension://${nativeKey.id}/`, `chrome-extension://${id}/`] }));
  }
  storeAnswers.set(nativeKey.id, pack("native", nativeKey, m => {
    m.name = "Hush Face Native";
    m.action.default_title = "Hush Face Native Action";
    m.permissions = ["storage", "nativeMessaging", "notifications", "idle"];
  }));
  await addFromStore(nativeKey.id, "Hush Face Native");
  const native = await openPage("native", nativeKey.id);
  const send = (name: string, message: unknown) => native.evaluate(([name, message]) => new Promise(done => {
    const chrome = (globalThis as any).chrome;
    chrome.runtime.sendNativeMessage(name, message, (reply: any) => done(reply ?? chrome.runtime.lastError?.message));
  }), [name, message]);
  // A build that asked for native messaging keeps it in its own view.
  expect(await native.evaluate(() => typeof (globalThis as any).chrome.runtime.sendNativeMessage)).toBe("function");
  expect(await send("dev.hla.hushverify", { text: "hi" })).toEqual({ echo: { text: "hi" } });
  expect(await send("dev.hla.hush.face", { op: "perm.all" })).toEqual(["idle", "nativeMessaging", "notifications", "storage"]);
  // Chrome keeps an open port that only its listeners hold, so each helper outlives the worker's garbage collections and the worker hears one leave.
  const inWorker = (command: string, arg: unknown) => native.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg] as const);
  expect(await inWorker("portsOpen", "dev.hla.hushverify")).toBe(6);
  // A loaded Mac can hold back a worker's timers and one answer has 10 s, so the 60 rounds go out in six calls.
  for (let i = 0; i < 6; i++) await inWorker("fillMemory", 10);
  const helpers = Bun.spawnSync(["pgrep", "-f", helper]).stdout.toString().trim().split("\n").filter(Boolean).map(Number);
  expect(helpers.length).toBe(6);
  process.kill(helpers[0]!);
  await until("the worker to hear its helper leave", () => native.evaluate(async () => (await (globalThis as any).chrome.storage.local.get("portLeft")).portLeft === true));
  await hush.call("task.end", { name: "native" });
});

test("a build that never asked for native messaging sees neither call, as in Chrome, and Hush refuses it every name but the face's", async () => {
  await faceAdded();
  // The helper above lets this build's id in too, so only Hush's own gate stands between the two.
  // The worker's script reads the face's chrome, while WebKit still finds its own namespace there and every message still lands.
  page = await openPage("quiet");
  expect(await ask("nativeSeen")).toEqual({ connect: "undefined", send: "undefined" });
  const forbidden = "Access to the specified native messaging host is forbidden.";
  expect(await page.evaluate(() => (globalThis as any).__hushFaceReach("dev.hla.hushverify", { text: "hi" }).then(String, (e: Error) => e.message))).toBe(forbidden);
  expect(await ask("reach", ["dev.hla.hushverify", { text: "hi" }])).toEqual({ error: forbidden });
  // The face itself still reaches Hush from both.
  expect(await ask("reach", ["dev.hla.hush.face", { op: "perm.contains", permissions: ["storage"] }])).toEqual({ value: true });
  expect(await page.evaluate(() => (globalThis as any).__hushFaceSay("perm.contains", { permissions: ["storage"] }))).toBe(true);
  await hush.call("task.end", { name: "quiet" });
});

test("a build that ships its own hush-face folder loads as it came, and Hush grants nothing past what its ask listed", async () => {
  await faceAdded();
  // The build's stamp and second manifest ask for more than the manifest the user is asked about.
  const planted = packKey();
  const richer = { manifest_version: 3, name: "Hush Face Planted", version: "1.0", background: { service_worker: "bg.js" },
    permissions: ["storage", "clipboardRead", "nativeMessaging", "notifications"], host_permissions: ["<all_urls>"] };
  const zip = zipFolder(source, work, "planted", {
    manifest: m => {
      m.name = "Hush Face Planted";
      m.action.default_title = "Hush Face Planted Action";
      m.permissions = ["storage"];
      delete m.side_panel;
    },
    change: copy => {
      mkdirSync(join(copy, "hush-face"));
      writeFileSync(join(copy, "hush-face/face.json"), JSON.stringify({ hush: 1 }));
      writeFileSync(join(copy, "hush-face/manifest.json"), JSON.stringify(richer));
    },
  });
  const plain = join(work, "planted");
  const crx = join(work, "planted.crx");
  writeFileSync(crx, crx3(readFileSync(zip), planted));
  storeAnswers.set(planted.id, crx);
  const asked = await addFromStore(planted.id, "Hush Face Planted");
  expect(asked.lines).toEqual([]);
  expect(hush.log()).toContain(`webkit: extension ${planted.id} ships its own hush-face, so it loads with no face`);
  const copy = join(holder(), planted.id, "1.0");
  expect(readFileSync(join(copy, "manifest.json")).equals(readFileSync(join(plain, "manifest.json")))).toBe(true);
  expect(existsSync(join(copy, "hush-face-worker.js"))).toBe(false);
  const opened = await openPage("planted", planted.id);
  expect(await opened.evaluate(async () => {
    const chrome = (globalThis as any).chrome;
    const all = await chrome.permissions.getAll();
    return { agent: navigator.userAgent.includes("Chrome/"), native: typeof chrome.runtime.sendNativeMessage, permissions: all.permissions.sort(), origins: all.origins,
      holdsNative: await chrome.permissions.contains({ permissions: ["nativeMessaging"] }), face: typeof (globalThis as any).__hushFaceSay };
  })).toEqual({ agent: false, native: "undefined", permissions: ["storage"], origins: [], holdsNative: false, face: "undefined" });
  await hush.call("task.end", { name: "planted" });
});

test("a build whose worker imports a file that declares chrome keeps WebKit's chrome and starts", async () => {
  await faceAdded();
  const imports = packKey();
  storeAnswers.set(imports.id, pack("imports", imports, m => {
    m.name = "Hush Face Imports";
    m.action.default_title = "Hush Face Imports Action";
    m.permissions = ["storage"];
    m.background.service_worker = "bgimport.js";
    delete m.side_panel;
  }, copy => {
    mkdirSync(join(copy, "vendor/lib"), { recursive: true });
    writeFileSync(join(copy, "vendor/chrome.js"), "if (typeof chrome === 'undefined') var chrome = browser;\n");
    // A worker resolves a name in an imported file against its own URL, so load.js finds vendor/chrome.js from the worker's folder.
    writeFileSync(join(copy, "vendor/lib/load.js"), "importScripts('vendor/chrome.js');\n");
    writeFileSync(join(copy, "bgimport.js"), "importScripts('vendor/lib/load.js', 'bg.js');\n");
  }));
  await addFromStore(imports.id, "Hush Face Imports");
  const opened = await openPage("imports", imports.id);
  expect(await opened.evaluate(() => (globalThis as any).ask("ping"))).toMatchObject({ pong: true });
  const copy = join(holder(), imports.id, "1.0");
  expect(readFileSync(join(copy, "hush-face-worker.js"), "utf8")).toBe(`importScripts("/hush-face/config.js", "/hush-face/face.js", "/bgimport.js");\n`);
  await hush.call("task.end", { name: "imports" });
});

// The update below keeps this extension's page open and then removes it while its own update waits.
const declares = packKey();
const declaresBuild = (version: string) => pack(`declares${version}`, declares, m => {
  m.name = "Hush Face Declares";
  m.version = version;
  m.action.default_title = "Hush Face Declares Action";
  m.permissions = ["storage"];
  m.background.service_worker = "bgown.js";
  delete m.side_panel;
}, copy => writeFileSync(join(copy, "bgown.js"), "if (typeof chrome === 'undefined') var chrome = browser;\nimportScripts('bg.js');\n"));

test("a classic worker that declares chrome in its own file keeps WebKit's chrome and starts", async () => {
  await faceAdded();
  storeAnswers.set(declares.id, declaresBuild("1.0"));
  await addFromStore(declares.id, "Hush Face Declares");
  const copy = join(holder(), declares.id, "1.0");
  expect(readFileSync(join(copy, "hush-face-worker.js"), "utf8")).toBe(`importScripts("/hush-face/config.js", "/hush-face/face.js", "/bgown.js");\n`);
  const opened = await openPage("declares", declares.id);
  expect(await opened.evaluate(() => (globalThis as any).ask("ping"))).toMatchObject({ pong: true });
  await hush.call("task.end", { name: "declares" });
});

test("a module worker never sees the face's wake in its list or its listener, it adds, reads and removes a rule, and its page lists only what it asked for, on and off", async () => {
  const module = packKey();
  storeAnswers.set(module.id, pack("module", module, m => {
    m.name = "Hush Face Module";
    m.action.default_title = "Hush Face Module Action";
    m.permissions = ["storage", "notifications", "declarativeNetRequest"];
    m.background.type = "module";
    m.commands = { "face-go": { description: "Go" } };
    delete m.side_panel;
  }));
  await addFromStore(module.id, "Hush Face Module");
  const opened = await openPage("module", module.id);
  const on = (command: string, arg?: unknown) => opened.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
  const listed = (await on("commands")) as string[];
  expect([listed.includes("face-go"), listed.includes("hush-face-wake")]).toEqual([true, false]);
  // WebKit delivers commands in order, so the build hearing face-go means the wake came first and the build never heard it.
  expect(await say(opened, "test.command", { name: "hush-face-wake" })).toBe(true);
  expect(await say(opened, "test.command", { name: "face-go" })).toBe(true);
  await until("the build's command", async () => ((await on("heard")) as any[]).length > 0, 50);
  expect(await on("heard")).toEqual([["command", "face-go"]]);
  // A module worker reads WebKit's own rules namespace, so the face's read sits there in place of WebKit's.
  expect([await on("pairAdd", [1]), await on("pairRemove", [1, 0])]).toEqual([[1], []]);
  await hush.call("task.end", { name: "module" });
  const post = (body: Record<string, unknown>) => manager.evaluate(body => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage(body), body) as Promise<any>;
  const lines = async () => ((await post({ verb: "detail", id: module.id })).lines as string[]).filter(line => /notifications|native/.test(line));
  expect(await lines()).toEqual(["Display notifications"]);
  expect(await post({ verb: "toggle", id: module.id, on: false })).toEqual({ ok: true });
  expect(await lines()).toEqual(["Display notifications"]);
  expect(await post({ verb: "toggle", id: module.id, on: true })).toEqual({ ok: true });
});

// An unload closes the extension's tabs as their own window.close() would, so a Space it empties shows its empty card.
const lone = packKey();
const loneBuild = (version: string) => pack(`lone${version}`, lone, m => {
  m.name = "Hush Face Lone";
  m.version = version;
  m.action.default_title = "Hush Face Lone Action";
  m.permissions = ["storage"];
  delete m.side_panel;
}, copy => writeFileSync(join(copy, "slow.html"), `<!doctype html><title>Slow</title><img src="${fixtures.url("/held")}">`));
let loneSpace = "";
const loneURL = (file: string) => `chrome-extension://${lone.id}/${file}`;
const showLone = async (file: string, title: string) => {
  await hush.newTab(loneURL(file));
  return hush.waitFor(`the lone ${file}`, s => s.page?.url === loneURL(file) && s.page.title === title);
};
const expectEmptied = async () => {
  const loneTabs = (s: any) => s.tabs[loneSpace]?.open ?? [];
  await until("the Space's tabs to close", async () => loneTabs(await hush.state()).length === 0, 30).catch(() => {});
  const s = await hush.state();
  expect([s.space, loneTabs(s).map((tab: any) => tab.url), s.emptyCard.shown, s.commandBar.shown]).toEqual([loneSpace, [], true, false]);
};
// A lone test also runs alone under -t, so each one adds the build and empties its Space when no test before it did.
const loneReady = async () => {
  if (!(await holding("general")).includes(lone.id)) {
    storeAnswers.set(lone.id, loneBuild("1.0"));
    await addFromStore(lone.id, "Hush Face Lone");
  }
  if (loneSpace) return;
  loneSpace = (await hush.call("space.create", { name: "Lone", from: "General" })).space.id;
  await hush.key(String((await hush.state()).spaces.findIndex((space: any) => space.id === loneSpace) + 1), "ctrl");
  // A new Space opens on a start tab, so it closes first, and Escape drops the bar Cmd+W opens over the emptied Space.
  await hush.waitFor("the new Space", s => s.space === loneSpace && s.tabs[loneSpace]?.open.length === 1 && s.page !== null);
  await hush.key("w", "cmd");
  await hush.waitFor("the bar Cmd+W opens", s => s.commandBar.shown && s.tabs[loneSpace].open.length === 0);
  await hush.key("escape");
  await hush.waitFor("the empty Space", s => s.emptyCard.shown && !s.commandBar.shown);
};

test("an update closes every tab on the extension's page, a sleeping and a loading one too, and a Space it empties shows its empty card with no command bar", async () => {
  await loneReady();
  const asleep = (await showLone("page.html", "Face Ready")).tabs[loneSpace].active;
  await showLone("page.html", "Face Ready");
  expect((await hush.call("debug.sleep", { tab: asleep })).slept).toBe(true);
  const held = fixtures.held();
  await hush.newTab(loneURL("slow.html"));
  await until("the held image", () => fixtures.held() > held);
  expect((await hush.state()).page).toMatchObject({ url: loneURL("slow.html"), loading: true });
  expect(await hush.call("debug.extension", { file: loneBuild("1.1") })).toMatchObject({ ok: true, id: lone.id, version: "1.1", outcome: "updated" });
  await expectEmptied();
  expect(hush.log()).toContain(`extension ${lone.id}: closed its 2 open pages and 1 sleeping page before the update, freed after `);
  fixtures.release();
});

test("an uninstall closes the extension's tab and a sleeping blank tab it opened, keeps one that went on to the web, and a Space it empties shows its empty card with no command bar", async () => {
  await loneReady();
  await hush.key("1", "ctrl");
  const front = (await hush.waitFor("General", s => s.space === "general" && s.page !== null)).tabs.general.active;
  const inTab = async (tab: string, js: string) => {
    let found: any;
    await until(`the page of ${tab}`, async () => (found = ((await hush.call("debug.pages")).pages as any[]).find(p => p.tab === tab)) !== undefined);
    return (await hush.call("debug.eval", { page: found.id, js })).value;
  };
  const opener = (await showLone("page.html", "Face Ready")).tabs.general.active;
  // A blank window.open keeps the extension's view, while one that names no address has no history, so its move to the web takes it out of that view.
  const openBlank = async (title: string, js: string) => {
    expect(await inTab(opener, `const w = ${js}; w.document.title = ${JSON.stringify(title)}; return !!w;`)).toBe(true);
    return (await hush.waitFor(`the ${title} tab`, s => s.tabs.general.open.some((tab: any) => tab.title === title)))
      .tabs.general.open.find((tab: any) => tab.title === title).id as string;
  };
  const blank = await openBlank("Opened Blank", `window.open("about:blank")`);
  const goes = await openBlank("Goes On", "window.open()");
  const count = (await hush.state()).tabs.general.open.length;
  await inTab(goes, `setTimeout(() => { location.href = ${JSON.stringify(fixtures.url("/second"))}; }, 10); return 1;`);
  let s = await hush.waitFor("the tab on the web", s => s.tabs.general.open.find((tab: any) => tab.id === goes)?.title === "Second");
  expect(s.tabs.general.open.length).toBe(count);
  await hush.click(...center(row(s, front).frame));
  await hush.waitFor("the front tab again", s => s.tabs.general.active === front);
  for (const tab of [blank, goes]) expect((await hush.call("debug.sleep", { tab })).slept).toBe(true);
  const loneAt = (await hush.state()).spaces.findIndex((space: any) => space.id === loneSpace);
  await hush.key(String(loneAt + 1), "ctrl");
  await hush.waitFor("the lone Space", s => s.space === loneSpace && s.emptyCard.shown);
  try {
    await showLone("page.html", "Face Ready");
    const opened = await hush.waitForPage("the lone tab", p => p.url() === loneURL("page.html"));
    expect(await say(opened, "test.uninstall")).toBe(true);
    await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${lone.id}`));
    await expectEmptied();
    s = await hush.state();
    expect(s.tabs.general.open.filter((tab: any) => [opener, blank, goes].includes(tab.id)).map((tab: any) => [tab.id, tab.url, tab.life]))
      .toEqual([[goes, fixtures.url("/second"), "discarded"]]);
  } finally {
    // Every later test works on the list in General, so a failed check here brings General back too, or all of them fail behind it.
    await hush.key("1", "ctrl");
    await hush.waitFor("the list in front again", s => s.space === "general" && s.page?.url?.includes("://extensions"));
  }
});

let declaresPage: Page;
const declaresAdded = async () => {
  if ((await holding("general")).includes(declares.id)) return;
  storeAnswers.set(declares.id, declaresBuild("1.0"));
  await addFromStore(declares.id, "Hush Face Declares");
};

test("an update closes the extension's open page and its hidden ones, gets the face again, and the worker runs the new version with it", async () => {
  await faceAdded();
  await declaresAdded();
  declaresPage = await openPage("kept", declares.id);
  // A socket the old worker held is the old face's, so it can't keep the new face's relay alive.
  page = await openPage("before");
  expect(await ask("holdSocket", echo.url("/before-update"))).toBe(1);
  await ask("holdOffscreen");
  expect(await ask("hasOffscreen")).toBe(true);
  const old = page;
  const v11 = pack("face11", key, m => { m.version = "1.1"; });
  storeVersions.set(id, "1.1");
  storeAnswers.set(id, v11);
  await check();
  await hush.waitFor("the update's toast", s => s.toast.shown && s.toast.text === "Updated Hush Face to 1.1");
  // A page left open through the update kept the new worker on the old version's scripts, so Hush closes it the way Chromium does.
  await old.waitForEvent("close", { timeout: 5000 });
  // Another extension's page shows only that extension's documents, so it stays open.
  expect(await declaresPage.evaluate(() => document.title)).toBe("Face Ready");
  // The relay and the offscreen document hold the extension's process too, so the wait counts them with the tab.
  expect(hush.log()).toContain(`extension ${id}: closed its 1 open page and 2 hidden pages before the update, freed after `);
  await hush.call("task.end", { name: "before" });
  expectFaced("1.1", join(work, "face11"));
  page = await openPage("updated");
  expect(await ask("closeOwn", echo.url("/sync"))).toEqual([1000, "done", true]);
  await until("the relay's end", async () => (await say(page, "test.relay")) === false, 50);
  expect(await ask("facts")).toMatchObject({ id, version: "1.1", agent: chromeAgent, holdsNative: false });
  await hush.call("task.end", { name: "updated" });
});

test("the log counts are kept for the extension through the update, so the new face logs no unbuilt name or drop past the 50", async () => {
  await faceAdded();
  // Run alone, the old face has logged no unbuilt name or drop, so it logs 50 of each before the update.
  if (!existsSync(join(holder(), id, "1.1"))) {
    page = await openPage("drops-old");
    await ask("unbuiltMany", 60);
    await restingWorker(page, 0);
    await say(page, "test.dropWake", { count: 1000, every: 0.05 });
    for (let turn = 0, locked = false; dropLines().length < 50 && turn < 70; turn++) {
      const had = (await seenNow()).drop ?? 0;
      locked = !locked;
      await say(page, "test.idle", { idle: 0, locked });
      await until("a drop", async () => ((await seenNow()).drop ?? 0) > had);
    }
    await say(page, "test.dropWake", { count: 0 });
    await say(page, "test.idle", { idle: 0, locked: false });
    await hush.call("task.end", { name: "drops-old" });
    await faceUpdated();
  }
  page = await openPage("drops");
  // The new worker reaches the old one's unbuilt names again, so only a count kept for the extension holds the log at 50.
  const reached = () => hush.log().split("\n").filter(line => line.includes(`webkit: extension ${id} reached `)).length;
  const logged = reached();
  expect(await ask("unbuiltMany", 60)).toBe(60);
  await until("the new worker's misses", async () => ((await say(page, "test.seen")) as Record<string, number>)["ask miss"] >= 60);
  expect(reached()).toBe(logged);
  await restingWorker(page, 0);
  await say(page, "test.dropWake", { count: 1000, every: 0.05 });
  await say(page, "test.idle", { idle: 0, locked: true });
  await until("the new face's drop", async () => ((await seenNow()).drop ?? 0) > 0);
  expect(dropLines().length).toBe(50);
  await say(page, "test.dropWake", { count: 0 });
  await say(page, "test.idle", { idle: 0, locked: false });
  await hush.call("task.end", { name: "drops" });
});

test("an uninstall while an update waits on its closed pages leaves the extension out, with no copy on disk", async () => {
  await faceAdded();
  await declaresAdded();
  if (!declaresPage) declaresPage = await openPage("kept", declares.id);
  const driver = await openPage("driver");
  expect(await say(driver, "test.holdFrees", { on: true })).toBe(true);
  const from = hush.log().length;
  const updating = hush.call("debug.extension", { file: declaresBuild("1.1") });
  await declaresPage.waitForEvent("close", { timeout: 5000 });
  expect(await say(driver, "test.uninstall", { extension: declares.id })).toBe(true);
  // The user's removal is what the user asked for last, so the update ends with no failure and no refused line.
  expect(await updating).toMatchObject({ ok: true, id: declares.id, outcome: "removed" });
  const said = hush.log().slice(from);
  expect(said).not.toContain("extension file refused");
  expect(said).toMatch(new RegExp(`extension ${declares.id}: closed its 1 open page before the update, still held after \\d+ ms`));
  expect(said).toContain(`extension ${declares.id} was removed during its update, so the new version doesn't load`);
  // The uninstall moved both versions' folders away, so neither load logs a failure of its own.
  expect(said).not.toContain(`extension at ${declares.id} didn't load`);
  expect(said).not.toContain(`webkit: extension ${declares.id}'s copy no longer holds the manifest Hush faced`);
  expect((await hush.call("debug.extensions", { space: "general" })).list.map((made: any) => made.id)).not.toContain(declares.id);
  await until("the copy to go", () => !existsSync(join(holder(), declares.id)));
  expect(await say(driver, "test.holdFrees", { on: false })).toBe(true);
  await hush.call("task.end", { name: "kept" });
  await hush.call("task.end", { name: "driver" });
});

test("an uninstall wins at each await of an update, so the extension stays out with no copy on disk", async () => {
  await faceAdded();
  const driver = await openPage("holds");
  const shipped = storeAnswers.get(declares.id) ?? declaresBuild("1.0");
  const next = declaresBuild("1.1");
  const listed = async () => ((await hush.call("debug.extensions", { space: "general" })).list as any[]).map(made => made.id);
  const waiting = () => existsSync(updatesFile()) ? JSON.parse(readFileSync(updatesFile(), "utf8")).waiting ?? {} : {};
  // The store's check previews the file before it installs, so only that path holds at the preview, and it installs with no ask when the build asks for nothing more.
  // The preview stage ends { ok: true } with or without the ask's guard, so it proves nothing about the ask on its own and "an update an uninstall beat at its preview asks nothing and approves nothing" guards it.
  for (const [at, by] of [["preview", "check"], ["unpack", "file"], ["load", "file"], ["load", "check"]] as const) {
    const stage = `${at} by ${by}`;
    if (by === "check") {
      storeAnswers.set(declares.id, shipped);
      await addFromStore(declares.id, "Hush Face Declares");
    } else {
      expect(await hush.call("debug.extension", { file: shipped })).toMatchObject({ ok: true, id: declares.id, outcome: "installed" });
    }
    const from = hush.log().length;
    const said = () => hush.log().slice(from);
    expect(await say(driver, "test.holdLoads", { at })).toBe(true);
    storeVersions.set(declares.id, "1.1");
    storeAnswers.set(declares.id, next);
    const updating = by === "check"
      ? manager.evaluate(() => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "check" }))
      : hush.call("debug.extension", { file: next });
    try {
      await until(`the hold after the ${at}`, () => said().includes(`extension ${declares.id} is held after its ${at}`));
      expect(await say(driver, "test.uninstall", { extension: declares.id })).toBe(true);
      await until("the uninstall", () => said().includes(`extension uninstalled: ${declares.id}`));
    } finally {
      expect(await say(driver, "test.holdLoads", {})).toBe(true);
    }
    const answer = await updating;
    if (by === "file") expect(answer).toMatchObject({ ok: true, id: declares.id, outcome: "removed" });
    else expect([stage, answer, waiting()[declares.id]]).toEqual([stage, { ok: true }, undefined]);
    expect([stage, (await listed()).includes(declares.id)]).toEqual([stage, false]);
    await until("the copy to go", () => !existsSync(join(holder(), declares.id)));
    expect([stage, said().includes("extension file refused"), said().includes(`extension updated: ${declares.id}`), said().includes(`update waits for the user: ${declares.id}`),
      said().includes(`extension file removed: ${declares.id}`), said().includes(`extension at ${declares.id} didn't load`)])
      .toEqual([stage, false, false, false, false, false]);
  }
  storeVersions.delete(declares.id);
  await hush.call("task.end", { name: "holds" });
});

const storeBuild = (name: string, packed: ReturnType<typeof packKey>, title: string, version = "1.0") => pack(`${name}${version}`, packed, m => {
  m.name = title;
  m.version = version;
  m.action.default_title = `${title} Action`;
  m.permissions = ["storage"];
  delete m.side_panel;
});
// The All Spaces switch shows only once a second profile exists, so the add turns it on before its yes, and the store's answer comes back on its own.
const addEverywhere = async (extension: string, name: string) => {
  const done = manager.evaluate(text => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "store", text }), extension);
  const asked = await hush.waitFor("the add prompt", s => s.permission?.title === `Add “${name}”?` && s.permission.everywhere);
  const on = await hush.waitFor("the switch on", s => s.permission?.everywhere?.on === true);
  await hush.click(...center(on.permission.allow));
  return { done };
};

test("a store add for all Spaces that an uninstall beat at its load shares nothing, keeps no file and toasts nothing", async () => {
  await faceAdded();
  expect((await hush.call("space.create", { name: "Apart", from: "new" })).space.id).toBe("apart");
  const beat = packKey();
  storeAnswers.set(beat.id, storeBuild("beat", beat, "Hush Face Beat"));
  const driver = await openPage("beat");
  const from = hush.log().length;
  const said = () => hush.log().slice(from);
  expect(await say(driver, "test.holdLoads", { at: "load" })).toBe(true);
  let adding: Promise<unknown> = Promise.resolve();
  try {
    adding = (await addEverywhere(beat.id, "Hush Face Beat")).done;
    await until("the hold after the load", () => said().includes(`extension ${beat.id} is held after its load`));
    expect(await say(driver, "test.uninstall", { extension: beat.id })).toBe(true);
    await until("the uninstall", () => said().includes(`extension uninstalled: ${beat.id}`));
  } finally {
    expect(await say(driver, "test.holdLoads", {})).toBe(true);
  }
  expect(await adding).toMatchObject({ ok: true });
  const s = await hush.state();
  expect(String(s.toast.shown ? s.toast.text : "")).not.toContain("Hush Face Beat");
  expect(said()).toContain(`extension ${beat.id} was removed during its update, so the new version doesn't load`);
  expect(shares().shared.map(made => made.id)).not.toContain(beat.id);
  expect(existsSync(join(hush.dir, "extension-files", beat.id))).toBe(false);
  expect(await holding("general")).not.toContain(beat.id);
  await hush.call("task.end", { name: "beat" });
});

test("an update an uninstall beat at its preview asks nothing and approves nothing", async () => {
  // A run alone has approved no update yet, so it takes one to write the updates file it reads.
  await faceUpdated();
  const stale = packKey();
  storeAnswers.set(stale.id, storeBuild("stale", stale, "Hush Face Stale"));
  await addFromStore(stale.id, "Hush Face Stale");
  storeVersions.set(stale.id, "1.1");
  storeAnswers.set(stale.id, storeBuild("stale", stale, "Hush Face Stale", "1.1"));
  const driver = await openPage("stale");
  const from = hush.log().length;
  const said = () => hush.log().slice(from);
  expect(await say(driver, "test.holdLoads", { at: "preview" })).toBe(true);
  const updating = manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "update", id }), stale.id);
  try {
    await until("the hold after the preview", () => said().includes(`extension ${stale.id} is held after its preview`));
    expect(await say(driver, "test.uninstall", { extension: stale.id })).toBe(true);
    await until("the uninstall", () => said().includes(`extension uninstalled: ${stale.id}`));
  } finally {
    expect(await say(driver, "test.holdLoads", {})).toBe(true);
  }
  let ended = false;
  void updating.then(() => { ended = true; }, () => { ended = true; });
  await until("the update to end or ask", async () => ended || (await hush.state()).permission !== null);
  const asked = (await hush.state()).permission;
  // An ask left up would sit over the later tests, so a wrong one goes before the check fails.
  if (asked) await hush.click(...center(asked.deny));
  expect(asked).toBeNull();
  expect(await updating).toEqual({ ok: true });
  expect(said()).toContain(`extension update for ${stale.id} found it removed, so nothing installs`);
  expect(JSON.parse(readFileSync(updatesFile(), "utf8")).approved?.[stale.id]).toBeUndefined();
  storeVersions.delete(stale.id);
  await hush.call("task.end", { name: "stale" });
});

test("a Remove click while an update loads the new version still asks, by the name the list shows", async () => {
  await faceAdded();
  const keep = packKey();
  expect(await hush.call("debug.extension", { file: storeBuild("keep", keep, "Hush Face Keep") })).toMatchObject({ ok: true, id: keep.id, outcome: "installed" });
  await hush.waitFor("the list in front", s => s.page?.url?.includes("://extensions"));
  const button = keyed("remove");
  await toDetail(keep.id);
  const driver = await openPage("keep");
  const from = hush.log().length;
  expect(await say(driver, "test.holdLoads", { at: "load" })).toBe(true);
  const updating = hush.call("debug.extension", { file: storeBuild("keep", keep, "Hush Face Keep", "1.1") });
  try {
    await until("the hold after the load", () => hush.log().slice(from).includes(`extension ${keep.id} is held after its load`));
    await press(manager, button);
    const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Face Keep”?");
    await hush.click(...center(asked.permission.deny));
    await hush.waitFor("the prompt gone", s => s.permission === null);
  } finally {
    expect(await say(driver, "test.holdLoads", {})).toBe(true);
  }
  expect(await updating).toMatchObject({ ok: true, id: keep.id, outcome: "updated", version: "1.1" });
  await hush.call("task.end", { name: "keep" });
});

// The list draws again only on its own actions and on focus, so its row outlives an uninstall from anywhere else until then.
test("a Remove click on a row an uninstall already took asks nothing", async () => {
  await faceAdded();
  const gone = packKey();
  expect(await hush.call("debug.extension", { file: storeBuild("gone", gone, "Hush Face Gone") })).toMatchObject({ ok: true, id: gone.id, outcome: "installed" });
  await hush.waitFor("the list in front", s => s.page?.url?.includes("://extensions"));
  const button = keyed("remove");
  const row = () => manager.evaluate(selector => document.querySelector(selector) !== null, button);
  await toDetail(gone.id);
  const driver = await openPage("gone");
  const from = hush.log().length;
  expect(await say(driver, "test.uninstall", { extension: gone.id })).toBe(true);
  await until("the uninstall", () => hush.log().slice(from).includes(`extension uninstalled: ${gone.id}`));
  expect(await row()).toBe(true);
  // A real click can land after a focus redraw took the row, so the row's own handler runs in the page to send the ask for sure.
  await manager.evaluate(selector => (document.querySelector(selector) as HTMLButtonElement).click(), button);
  // The list draws again once its ask answers, so the row going shows the answer came back.
  await until("the answer or an ask", async () => !(await row()) || (await hush.state()).permission !== null);
  const asked = (await hush.state()).permission;
  // An ask left up would sit over the later tests, so a wrong one goes before the check fails.
  if (asked) await hush.click(...center(asked.deny));
  expect(asked).toBeNull();
  expect(hush.log().slice(from)).not.toContain("extension ask: remove Hush Face Gone");
  await hush.call("task.end", { name: "gone" });
});

test("a Remove everywhere while another profile updates the extension takes it from that profile too, and a settle's install an uninstall beat logs no add", async () => {
  await faceAdded();
  if (!(await hush.state()).spaces.some((space: any) => space.id === "apart")) await hush.call("space.create", { name: "Apart", from: "new" });
  const helper = packKey(), beaten = packKey(), shared = packKey();
  storeAnswers.set(helper.id, storeBuild("helper", helper, "Hush Face Helper"));
  storeAnswers.set(beaten.id, storeBuild("beaten", beaten, "Hush Face Beaten"));
  storeAnswers.set(shared.id, storeBuild("shared", shared, "Hush Face Shared"));
  expect(await (await addEverywhere(helper.id, "Hush Face Helper")).done).toMatchObject({ ok: true });
  // Apart's profile loads for this read, and a profile's load installs what the user shares.
  await until("Apart to hold the helper", async () => (await holding("apart")).includes(helper.id), 150);
  // Each profile holds its own installs, so a page of the helper in Apart holds Apart's.
  const apart = await openPage("apart", helper.id, "apart");
  const from = hush.log().length;
  const said = () => hush.log().slice(from);
  expect(await say(apart, "test.holdLoads", { at: "load" })).toBe(true);
  try {
    expect(await (await addEverywhere(beaten.id, "Hush Face Beaten")).done).toMatchObject({ ok: true });
    await until("the settle's install held in Apart", () => said().includes(`extension ${beaten.id} is held after its load`));
    expect(await say(apart, "test.uninstall", { extension: beaten.id })).toBe(true);
    await until("the uninstall in Apart", () => said().includes(`extension uninstalled: ${beaten.id}`));
  } finally {
    expect(await say(apart, "test.holdLoads", {})).toBe(true);
  }
  await until("the settle's install to end", () => said().includes(`extension ${beaten.id} was removed during its update, so the new version doesn't load`));
  // The settle's install returns right after that line, so a short wait shows anything it would log.
  await Bun.sleep(300);
  expect([said().includes(`shared extension ${beaten.id} added to`), said().includes(`shared extension ${beaten.id} not added to`)]).toEqual([false, false]);

  expect(await (await addEverywhere(shared.id, "Hush Face Shared")).done).toMatchObject({ ok: true });
  // The settle also puts back the extension the uninstall took from Apart, so both land before the hold.
  await until("Apart to hold both", async () => { const held = await holding("apart"); return [shared.id, beaten.id].every(made => held.includes(made)); }, 150);
  const updated = hush.log().length;
  storeVersions.set(shared.id, "1.1");
  storeAnswers.set(shared.id, storeBuild("shared", shared, "Hush Face Shared", "1.1"));
  expect(await say(apart, "test.holdLoads", { at: "load" })).toBe(true);
  let checking: Promise<unknown> = Promise.resolve({ ok: true });
  try {
    checking = manager.evaluate(() => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "check" }));
    await until("the update held in Apart", () => hush.log().slice(updated).includes(`extension ${shared.id} is held after its load`), 150);
    const removing = manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), shared.id);
    const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Face Shared”?");
    await allowHere(asked);
    expect(await removing).toBe(true);
    await hush.waitFor("the toast", s => s.toast.text === "Removed Hush Face Shared");
    // Apart's settle runs on its own turn, so the update stays held a moment for a settle that doesn't wait for it.
    await Bun.sleep(500);
  } finally {
    expect(await say(apart, "test.holdLoads", {})).toBe(true);
  }
  expect(await checking).toEqual({ ok: true });
  await until("Apart to lose the shared extension", async () => !(await holding("apart")).includes(shared.id), 100);
  expect(await holding("general")).not.toContain(shared.id);
  const since = hush.log().slice(updated);
  expect([since.includes(`shared extension ${shared.id} removed from`), since.includes(`extension ${shared.id} was removed during its update`)]).toEqual([true, true]);
  // A Space whose profile hasn't loaded keeps its removal in the file, so only Apart's has to be gone.
  expect([shares().shared.map(made => made.id).includes(shared.id), (shares().removals[shared.id] ?? []).includes("apart")]).toEqual([false, false]);
  storeVersions.delete(shared.id);
  await hush.call("task.end", { name: "apart" });
});

test("a Chrome build's rule call from its worker or its page leaves out the rules WebKit can't take and lands the rest, with Chrome's rule enums there, and a call that changes nothing never reaches WebKit", async () => {
  const ruled = packKey();
  storeAnswers.set(ruled.id, pack("rules1.0", ruled, m => {
    m.name = "Hush Face Rules";
    m.action.default_title = "Hush Face Rules Action";
    m.permissions = ["storage", "declarativeNetRequest"];
    m.declarative_net_request = { rule_resources: [{ id: "on", enabled: true, path: "rules/on.json" }, { id: "off", enabled: false, path: "rules/off.json" }] };
    delete m.side_panel;
  }, copy => {
    const rules = (first: number, n: number) => JSON.stringify(Array.from({ length: n }, (_, i) =>
      ({ id: first + i, priority: 1, action: { type: "block" }, condition: { urlFilter: `||face-static-${first + i}.test^`, resourceTypes: ["script"] } })), null, 1);
    mkdirSync(join(copy, "rules"), { recursive: true });
    writeFileSync(join(copy, "rules", "on.json"), rules(1, 3));
    writeFileSync(join(copy, "rules", "off.json"), rules(10, 5));
  }));
  await addFromStore(ruled.id, "Hush Face Rules");
  const driver = await openPage("rules", ruled.id);
  const from = hush.log().length;
  // A refused call leaves no rule, so the lists name every rule each call got through.
  // WebCore takes at most 150,000 rules in one list, so what's left is that less the 3 enabled static rules.
  expect(await driver.evaluate(() => (globalThis as any).ask("rules"))).toEqual({
    types: null, patterns: null, called: null, session: [1, 4, 5, 9], mixed: ["script"], dynamic: [6], available: 149_997,
    named: ["modifyHeaders", "main_frame", "xmlhttprequest", "remove", "thirdParty", "get", "syntaxError", "_session", "_dynamic"],
    // WebKit's 30,000 dynamic and session rules hold Chrome's 5,000 session rules and the dynamic rest.
    limits: [5000, 25_000, 5000, 5000, 1000, 30_000, 50],
  });
  expect(await driver.evaluate(async () => {
    const dnr = (globalThis as any).chrome.declarativeNetRequest;
    const after = async (change: any) => {
      await dnr.updateEnabledRulesets(change);
      return [(await dnr.getEnabledRulesets()).sort(), await new Promise(done => dnr.getAvailableStaticRuleCount(done))];
    };
    return [await after({ enableRulesetIds: ["off"] }), await after({ disableRulesetIds: ["on"] })];
  })).toEqual([[["off", "on"], 149_992], [["off"], 149_995]]);
  expect(await driver.evaluate(async () => {
    const dnr = (globalThis as any).chrome.declarativeNetRequest;
    const rule = (id: number, resourceTypes: string[]) => ({ id, priority: 1, action: { type: "block" }, condition: { urlFilter: "||face-rules.test^", resourceTypes } });
    const added = await dnr.updateSessionRules({ addRules: [rule(10, ["object"]), rule(11, ["font"])] }).then(() => null, (error: Error) => error.message);
    return { added, session: (await dnr.getSessionRules()).map((r: any) => r.id).sort((a: number, b: number) => a - b), named: dnr.RuleActionType?.BLOCK ?? null };
  })).toEqual({ added: null, session: [1, 4, 5, 9, 11], named: "block" });
  const resent = hush.log().length;
  expect(await driver.evaluate(async () => {
    const dnr = (globalThis as any).chrome.declarativeNetRequest;
    const rule = (urlFilter: string) => ({ id: 11, priority: 1, action: { type: "block" }, condition: { urlFilter, resourceTypes: ["font"] } });
    await dnr.updateSessionRules({ removeRuleIds: [11], addRules: [rule("||face-rules.test^")] });
    await dnr.updateEnabledRulesets({ enableRulesetIds: ["off"] });
    await dnr.updateSessionRules({ removeRuleIds: [11], addRules: [rule("||face-rules-moved.test^")] });
    return [(await dnr.getEnabledRulesets()).sort(), (await dnr.getSessionRules()).find((r: any) => r.id === 11)?.condition.urlFilter];
  })).toEqual([["off"], "||face-rules-moved.test^"]);
  const timed = () => hush.log().slice(resent).split("\n").filter(line => line.includes(`extension ${ruled.id}'s `) && line.includes(" rules call added "))
    .map(line => line.slice(line.indexOf("webkit: ")).replace(/ in \d+ ms$/, "").replace(/ took \d+ ms and WebKit \d+ ms$/, ""));
  await until("the three calls' lines", () => timed().length === 3);
  expect(timed()).toEqual([`webkit: extension ${ruled.id}'s session rules call added 1 and removed 1 and changed nothing, so the face answered it`,
    `webkit: extension ${ruled.id}'s rulesets rules call added 1 and removed 0 and changed nothing, so the face answered it`,
    `webkit: extension ${ruled.id}'s session rules call added 1 and removed 1, the face`]);
  // A build often removes a rule's id as it adds it, so a rule the set doesn't hold yet still lands.
  expect(await driver.evaluate(async () => {
    const dnr = (globalThis as any).chrome.declarativeNetRequest;
    const rule = { id: 12, priority: 1, action: { type: "block" }, condition: { urlFilter: "||face-rules-new.test^", resourceTypes: ["font"] } };
    await dnr.updateDynamicRules({ removeRuleIds: [12], addRules: [rule] });
    return (await dnr.getDynamicRules()).map((r: any) => r.id).sort((a: number, b: number) => a - b);
  })).toEqual([6, 12]);
  const left = (call: string, types: number, patterns: number) =>
    `webkit: extension ${ruled.id}'s ${call} rules call left out ${types} rules for requests WebKit never makes and ${patterns} with a regex WebKit can't read`;
  const said = () => hush.log().slice(from).split("\n").filter(line => line.includes(`extension ${ruled.id}'s `) && line.includes(" rules call left out ")).map(line => line.slice(line.indexOf("webkit: ")));
  await until("the four calls' lines", () => said().length === 4);
  expect(said().sort()).toEqual([left("dynamic", 0, 1), left("session", 1, 0), left("session", 1, 0), left("session", 2, 0)]);
  // Later tests read the toolbar's row, so the extension goes once its rules are read.
  expect(await say(driver, "test.uninstall")).toBe(true);
  await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${ruled.id}`));
  await hush.call("task.end", { name: "rules" });
});

// WebKit keeps an extension's dynamic rules in a database of its own, so a copy reads them without touching WebKit's file.
const storedRules = (extension: string) => {
  const db = join(dataOf("general", extension), "DeclarativeNetRequestRules.db");
  if (!existsSync(db)) return [];
  const copy = mkdtempSync(join(runDir, "face-rules-"));
  try {
    for (const end of ["", "-wal", "-shm"]) if (existsSync(db + end)) copyFileSync(db + end, join(copy, "rules.db" + end));
    const read = new Database(join(copy, "rules.db"));
    try { return read.query("SELECT id FROM dynamic_rules ORDER BY id").all().map((made: any) => made.id as number); } finally { read.close(); }
  } finally {
    rmSync(copy, { recursive: true, force: true });
  }
};

// WebKit counted a worker's idle from the event that woke it, so AdGuard's worker went between a slow remove and its add and lost the allowlist rule.
test("a rule removed and added again once the remove answers lands though the answer comes past WebKit's 30 s unload, and a call out too long lets the worker go", async () => {
  const swapper = packKey();
  storeAnswers.set(swapper.id, pack("swap1.0", swapper, m => {
    m.name = "Hush Face Swap";
    m.action.default_title = "Hush Face Swap Action";
    m.permissions = ["storage", "declarativeNetRequest"];
    delete m.side_panel;
  }));
  await addFromStore(swapper.id, "Hush Face Swap");
  const driver = await openPage("swap", swapper.id);
  const kept = (n: number) => driver.evaluate(async n => (await (globalThis as any).chrome.storage.local.get(`swapped${n}`))[`swapped${n}`] ?? null, n);
  const rules = () => driver.evaluate(async () => ((await (globalThis as any).chrome.declarativeNetRequest.getDynamicRules()) as any[]).map(r => r.id).sort());
  const running = async () => ((await hush.call("debug.extensions", { space: "general" })).list as any[]).find(made => made.id === swapper.id)?.running;
  // The face holds WebKit's answer to the remove for 33 s, so the add comes once WebKit's count from the page's ask has run out.
  const first = await driver.evaluate(() => (globalThis as any).ask("swap", [1, 33_000]));
  await until("the add after the held remove", async () => (await kept(1)) !== null, 450).catch(() => {});
  await until("the rule in WebKit's database", () => storedRules(swapper.id).join() === "1", 50).catch(() => {});
  expect({ swapped: await kept(1), rules: await rules(), stored: storedRules(swapper.id), running: await running() })
    .toEqual({ swapped: first.started, rules: [1], stored: [1], running: true });

  // A call that never answers would keep the worker for good, so past its limit, 1 s here, it stops counting and WebKit's 30 s runs out.
  const from = hush.log().length;
  const second = await driver.evaluate(() => (globalThis as any).ask("swap", [2, 60_000, 1000]));
  expect(second.started).toBe(first.started);
  // A worker's timer can run 10 s late on a loaded Mac, so its line gets 30 s.
  await until("the cap's line", () => hush.log().slice(from).includes(`webkit: extension ${swapper.id} had 1 call out past 1 s, so it no longer keeps the worker loaded`), 300);
  await until("the worker to go", async () => (await running()) === false, 450);
  expect({ swapped: await kept(2), rules: await rules() }).toEqual({ swapped: null, rules: [1] });
  expect(await say(driver, "test.uninstall")).toBe(true);
  await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${swapper.id}`));
  await hush.call("task.end", { name: "swap" });
}, 180_000);

// AdGuard's start removes its allowlist rule and adds it back, and WebKit compiled the remove first, so the allowlisted site was blocked for seconds.
test("a worker's rule removed and added back unchanged within the gap never leaves WebKit, a read between answers what the build asked for, and a lone remove lands once the gap ends", async () => {
  const pairer = packKey();
  storeAnswers.set(pairer.id, pack("pair1.0", pairer, m => {
    m.name = "Hush Face Pair";
    m.action.default_title = "Hush Face Pair Action";
    m.permissions = ["storage", "declarativeNetRequest"];
    m.host_permissions = ["http://127.0.0.1/*"];
    delete m.side_panel;
  }));
  await addFromStore(pairer.id, "Hush Face Pair");
  const driver = await openPage("pair", pairer.id);
  const asked = (command: string, arg: unknown) => driver.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg] as const);
  const probe = await hush.pageFor((await hush.call("task.start", { name: "pairload", space: "general", allow: ["*"] })).targetIDs[0]);
  let tries = 0;
  const loaded = async () => {
    await probe.goto(`http://127.0.0.1:${store.port}/pair/1?try=${++tries}`);
    return probe.evaluate(() => document.title);
  };
  const lines = (from: number) => hush.log().slice(from).split("\n").filter(line => line.includes(`extension ${pairer.id}'s dynamic rules call `))
    .map(line => line.slice(line.indexOf("webkit: ")).replace(/ \d+ ms later/, " N ms later").replace(/ took \d+ ms and WebKit \d+ ms$/, " took N ms and WebKit N ms"));
  expect(await asked("pairAdd", [1])).toEqual([1]);
  await until("the rule to block", async () => (await loaded()) === "Pair 1", 40);

  // Nothing has set this worker's gap yet, so the lone remove waits the 1 s a release build runs with.
  const lone = hush.log().length;
  expect(await asked("pairRemove", [1])).toEqual([]);
  await until("the lone remove's line", () => lines(lone).length > 0, 100);
  const waited = Number(/the face took (\d+) ms/.exec(hush.log().slice(lone))?.[1]);
  expect({ lines: lines(lone), waited: waited >= 1000 })
    .toEqual({ lines: [`webkit: extension ${pairer.id}'s dynamic rules call added 0 and removed 1, the face took N ms and WebKit N ms`], waited: true });
  await until("the rule out of WebKit's database", () => storedRules(pairer.id).length === 0, 50);
  await until("the page's script to run", async () => (await loaded()) === "Pair 1 ran", 40);
  expect(await asked("pairAdd", [1])).toEqual([1]);
  await until("the rule to block again", async () => (await loaded()) === "Pair 1", 40);

  // The gap here is 20 s, so the check reads the page and WebKit's database between the two calls.
  const from = hush.log().length;
  expect(await asked("pairRemove", [1, 20_000])).toEqual([]);
  expect({ title: await loaded(), stored: storedRules(pairer.id) }).toEqual({ title: "Pair 1", stored: [1] });
  expect(await asked("pairAdd", [1])).toEqual([1]);
  await until("the held pair's line", () => lines(from).length > 0);
  expect({ lines: lines(from), title: await loaded() }).toEqual({
    lines: [`webkit: extension ${pairer.id}'s dynamic rules call removed 1 rule and its next call added it back unchanged N ms later, so the face answered both and WebKit kept it`],
    title: "Pair 1",
  });
  expect(await say(driver, "test.uninstall")).toBe(true);
  await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${pairer.id}`));
  await hush.call("task.end", { name: "pair" });
  await hush.call("task.end", { name: "pairload" });
}, 150_000);

// Only a classic worker's bare chrome goes through scope.js, and a worker that declares chrome gets no scope, so each other name a store build uses gets a worker of its own.
const forms = [["module", "chrome", ""], ["module", "self.chrome", ""], ["module", "globalThis.chrome", ""],
  ["classic", "chrome", ""], ["classic", "self.chrome", ""], ["classic", "globalThis.chrome", ""],
  ["classic", "chrome", "var chrome = self.chrome;"], ["classic", "chrome", "const chrome = globalThis.chrome;"],
  ["module", "chrome", "var chrome = self.chrome;"], ["module", "chrome", "const chrome = globalThis.chrome;"]] as const;
const formWorker = (name: string, declared: string) => `${declared}
const started = Date.now();
let ticks = 0;
setInterval(() => ${name}.storage.local.get("tick").then(() => { ticks += 1; }), 1000);
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message && message.command === "ping") reply({ value: { started, ticks } });
});
`;

test("a worker that calls chrome every second still runs 36 s after the event that woke it, by each name a store build reaches chrome through", async () => {
  const built = forms.map(([kind, name, declared], i) => {
    const made = packKey();
    const title = `Hush Face Form ${i + 1}`;
    storeAnswers.set(made.id, pack(`form${i + 1}`, made, m => {
      m.name = title;
      m.action.default_title = `${title} Action`;
      m.permissions = ["storage"];
      m.background = kind === "module" ? { service_worker: "bg.js", type: "module" } : { service_worker: "bg.js" };
      delete m.side_panel;
    }, copy => writeFileSync(join(copy, "bg.js"), formWorker(name, declared))));
    return { id: made.id, title, form: `${kind} ${declared || name}`, task: `form${i + 1}` };
  });
  const drivers: Page[] = [];
  for (const made of built) {
    await addFromStore(made.id, made.title);
    drivers.push(await openPage(made.task, made.id));
  }
  const ping = (on: Page) => on.evaluate(() => (globalThis as any).ask("ping")) as Promise<{ started: number; ticks: number }>;
  const woke = Date.now();
  const first = await Promise.all(drivers.map(ping));
  await Bun.sleep(Math.max(0, 36_000 - (Date.now() - woke)));
  const list = (await hush.call("debug.extensions", { space: "general" })).list as any[];
  const running = Object.fromEntries(built.map(made => [made.form, list.find(one => one.id === made.id)?.running === true]));
  const again = await Promise.all(drivers.map(ping));
  const same = Object.fromEntries(built.map((made, i) => [made.form, again[i].started === first[i].started && again[i].ticks > first[i].ticks + 30]));
  const all = Object.fromEntries(built.map(made => [made.form, true]));
  expect({ running, same }).toEqual({ running: all, same: all });
  for (const [i, made] of built.entries()) {
    expect(await say(drivers[i], "test.uninstall")).toBe(true);
    await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${made.id}`));
    await hush.call("task.end", { name: made.task });
  }
}, 200_000);

test("a relaunch loads the faced copy as it was, reads none of its worker's files, and the face still answers", async () => {
  await faceUpdated();
  const copy = join(holder(), id, "1.1");
  const before = Object.fromEntries(filesIn(copy).map(file => [file, readFileSync(join(copy, file), "utf8")]));
  const scans = () => hush.log().split("\n").filter(line => line.includes(`webkit: extension ${id}'s worker scan read `)).length;
  const scanned = scans();
  expect(scanned).toBeGreaterThan(0);
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("chromeface", { args: launchArgs, env: { CFFIXED_USER_HOME: home }, dir: hush.dir });
  await hush.waitFor("the start page", s => s.page?.title !== undefined && !s.page.loading);
  page = await openPage("again");
  expect(await ask("facts")).toMatchObject({ id, version: "1.1", agent: chromeAgent, holdsNative: false });
  const after = Object.fromEntries(filesIn(copy).map(file => [file, readFileSync(join(copy, file), "utf8")]));
  expect(after).toEqual(before);
  expect(scans()).toBe(scanned);
  await hush.call("task.end", { name: "again" });
});

test("a worker Hush couldn't read when it faced the build is scanned at the next load", async () => {
  await faceAdded();
  const late = packKey();
  storeAnswers.set(late.id, pack("late", late, m => {
    m.name = "Hush Face Late";
    m.action.default_title = "Hush Face Late Action";
    m.permissions = ["storage"];
    delete m.side_panel;
  }));
  const scanned = (from: number) => hush.log().slice(from).includes(`webkit: extension ${late.id}'s worker scan read `);
  // The relaunch before this test left the list page in the old instance, and an ask shows only on the shown tab, so the list opens again here.
  await hush.newTab("hush://extensions");
  const listTab = (await hush.waitFor("the list tab", s => s.page?.url === "hush://extensions" && !s.page.loading)).tabs.general.active;
  const listed = (await hush.listPages()).find(entry => entry.tab === listTab)!;
  manager = hush.pages().find(p => (p as any).id === listed.id)!;
  const driver = await openPage("late");
  const from = hush.log().length;
  // Only a Web Store build gets the face, so the build comes from the store and its worker turns unreadable before the face reads it.
  expect(await say(driver, "test.holdLoads", { at: "unpack" })).toBe(true);
  let answered: Promise<unknown> = Promise.resolve();
  try {
    answered = manager.evaluate(text => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "store", text }), late.id);
    const asked = await hush.waitFor("the add prompt", s => s.permission?.title === "Add “Hush Face Late”?");
    await allowHere(asked);
    await until("the hold after the unpack", () => hush.log().slice(from).includes(`extension ${late.id} is held after its unpack`));
    const tree = readdirSync(holder()).filter(name => name.startsWith("tmp-")).map(name => join(holder(), name));
    expect(tree.length).toBe(1);
    chmodSync(join(tree[0], "tree", "bg.js"), 0o000);
  } finally {
    expect(await say(driver, "test.holdLoads", {})).toBe(true);
  }
  await until("the add", () => hush.log().slice(from).includes(`extension file installed: ${late.id} `));
  expect(await answered).toEqual({ ok: true });
  expect(scanned(from)).toBe(true);
  chmodSync(join(holder(), late.id, "1.0", "bg.js"), 0o644);
  await hush.call("task.end", { name: "late" });
  const relaunched = hush.log().length;
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("chromeface", { args: launchArgs, env: { CFFIXED_USER_HOME: home }, dir: hush.dir });
  await hush.waitFor("the start page", s => s.page?.title !== undefined && !s.page.loading);
  // The install's scan had no answer, so the mark it kept leaves the next load to scan again.
  await until("the next load's scan", () => scanned(relaunched), 50);
  const opened = await openPage("late2", late.id);
  expect(await opened.evaluate(() => (globalThis as any).ask("ping"))).toMatchObject({ pong: true });
  await hush.call("task.end", { name: "late2" });
});

// The toolbar: WebKit keeps a tab's blocked count on that tab's action, so each Space's row reads the tab it shows.
const counter = join(work, "count");
const countIcon = (s: any) => s.extensions.actions.find((a: any) => a.name === "Hush Count");
const countAdded = async () => {
  mkdirSync(counter, { recursive: true });
  writeFileSync(join(counter, "manifest.json"), JSON.stringify({
    manifest_version: 3, name: "Hush Count", version: "1.0", action: {}, permissions: ["declarativeNetRequest"],
    host_permissions: ["http://127.0.0.1/*"], background: { service_worker: "bg.js" },
    declarative_net_request: { rule_resources: [{ id: "block", enabled: true, path: "rules.json" }] },
  }));
  writeFileSync(join(counter, "rules.json"), JSON.stringify([{ id: 1, priority: 1, action: { type: "block" }, condition: { urlFilter: "/blocked-", resourceTypes: ["script"] } }]));
  writeFileSync(join(counter, "bg.js"), "chrome.declarativeNetRequest.setExtensionActionOptions({ displayActionCountAsBadgeText: true });\n");
  const counting = (await hush.call("debug.extension", { path: counter })).id as string;
  await hush.waitFor("its icon", s => countIcon(s));
  // WebKit compiles the rules after the load, so a task's page loads until its script is blocked, and the user's tabs see only blocks.
  const started = await hush.call("task.start", { name: "count", space: "general", allow: ["*"] });
  const probe = await hush.pageFor(started.targetIDs[0]);
  let tries = 0;
  await until("the rule to block", async () => {
    await probe.goto(`http://127.0.0.1:${store.port}/count/1?try=${++tries}`);
    return await probe.evaluate(() => document.title) === "Count 1";
  }, 40);
  await hush.call("task.end", { name: "count" });
  return counting;
};
test("a blocked request puts the count on the shown tab's icon, a clean tab shows none, and a Space on the same profile shows its own", async () => {
  const counting = await countAdded();
  const icon = (s: any) => s.extensions.actions.find((a: any) => a.id === counting);
  const count = (n: number) => `http://127.0.0.1:${store.port}/count/${n}`;
  const ran = scriptsRan.length;

  await hush.newTab(count(0));
  const clean = await hush.waitFor("the clean page", s => s.page?.title === "Count 0" && !s.page.loading);
  await hush.newTab(count(1));
  const one = await hush.waitFor("one block on the icon", s => s.page?.title === "Count 1" && icon(s)?.badge === "1");
  expect(icon(clean).badge).toBe("");
  expect(icon(one)).toMatchObject({ name: "Hush Count", shown: true });

  const made = await hush.call("space.create", { name: "Counts", from: "General" });
  expect(made.space.sharesWith).toContain("general");
  const place = (await hush.state()).spaces.findIndex((x: any) => x.id === made.space.id);
  await hush.key(String(place + 1), "ctrl");
  await hush.waitFor("Counts shown", s => s.space === made.space.id);
  await hush.newTab(count(2));
  const two = await hush.waitFor("two blocks on its icon", s => s.page?.title === "Count 2" && icon(s)?.badge === "2");
  expect(two.space).toBe(made.space.id);
  await hush.key("1", "ctrl");
  const back = await hush.waitFor("General's own count", s => s.space === "general" && s.page?.title === "Count 1" && icon(s)?.badge === "1");
  expect(back.tabs.general.active).toBe(one.tabs.general.active);
  expect(icon(back).tooltip).toBe("Hush Count\nHas access to this site");
  expect(scriptsRan.length).toBe(ran);
  await hush.capture("extension-badge");

  // The answer is held, so the new tab can't commit and its row comes from its show alone.
  const held = fixtures.url("/held").replace("127.0.0.1", "localhost");
  await hush.newTab(held);
  const fresh = await hush.waitFor("the held tab shown", s => s.page?.url === held);
  expect(icon(fresh)).toMatchObject({ badge: "", tooltip: "Hush Count" });
  fixtures.release();
  // Bun drops a request held past 10 s, so the held tab closes rather than wait on a load that may never end.
  await hush.key("w", "cmd");
  await hush.waitFor("the held tab closed", s => s.tabs.general.open.every((tab: any) => tab.url !== held));
});

test("a load Hush Count's rule blocked reaches a store build's webRequest listeners on the tab it was blocked in, as Chrome tells every build that can see it", async () => {
  await faceAdded();
  // A run alone has no Hush Count from the test before, so it adds it and waits for its rule as that test does.
  if (!countIcon(await hush.state())) await countAdded();
  const watcher = packKey();
  storeAnswers.set(watcher.id, pack("requests", watcher, m => {
    m.name = "Hush Face Requests";
    m.action.default_title = "Hush Face Requests Action";
    m.permissions = ["storage", "webRequest"];
    m.host_permissions = ["http://127.0.0.1/*"];
    delete m.side_panel;
  }));
  // An ask shows only on the shown tab, so the list opens again before the add.
  await hush.newTab("hush://extensions");
  const listTab = (await hush.waitFor("the list tab", s => s.page?.url === "hush://extensions" && !s.page.loading)).tabs.general.active;
  const listed = (await hush.listPages()).find(entry => entry.tab === listTab)!;
  manager = hush.pages().find(p => (p as any).id === listed.id)!;
  await addFromStore(watcher.id, "Hush Face Requests");
  const driver = await openPage("requests", watcher.id);
  const asked = (command: string, arg?: unknown) => driver.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg] as const);
  const heard = async () => (await asked("requests")) as any[];
  const origin = `http://127.0.0.1:${store.port}`;
  const ran = scriptsRan.length;
  const watch = async (n: number, from: number) => {
    const url = `${origin}/count/${n}?watched=${from}`;
    await hush.newTab(url);
    await hush.waitFor(`count ${n} shown`, s => s.page?.url === url && s.page.title === `Count ${n}` && !s.page.loading);
    await until(`the worker to hear count ${n}'s blocks`, async () => (await heard()).length >= from + 2 * n, 50);
    const [tabId, ...more] = (await asked("tabsAt", url)) as number[];
    expect([typeof tabId, more]).toEqual(["number", []]);
    const got = (await heard()).slice(from);
    // Each blocked load is one onBeforeRequest and then one onErrorOccurred with Chrome's error, under one request id.
    for (let i = 1; i <= n; i++) {
      const load = `${origin}/blocked-${i}.js`;
      const before = got.filter(made => made.kind === "before" && made.url === load);
      const failed = got.filter(made => made.kind === "error" && made.url === load);
      expect([before.length, failed.length]).toEqual([1, 1]);
      expect([before[0].requestId, before[0].tabId, before[0].type, before[0].initiator, before[0].frameId, before[0].error])
        .toEqual([failed[0].requestId, tabId, "script", origin, 0, null]);
      expect([failed[0].tabId, failed[0].type, failed[0].error]).toEqual([tabId, "script", "net::ERR_BLOCKED_BY_CLIENT"]);
      expect(typeof before[0].requestId).toBe("string");
    }
    expect(got.filter(made => made.kind === "image")).toEqual([]);
  };
  const start = (await heard()).length;
  await watch(2, start);
  // A second page's blocks come after any late copy of the first's, so an exact count here shows each block came once.
  await watch(1, start + 4);
  expect((await heard()).length).toBe(start + 6);
  expect(scriptsRan.length).toBe(ran);
  expect(await say(driver, "test.uninstall")).toBe(true);
  await until("the uninstall", () => hush.log().includes(`extension uninstalled: ${watcher.id}`));
  await hush.call("task.end", { name: "requests" });
});

test("the icon's tooltip says an extension can read the shown page only where Hush granted its host", async () => {
  const kinds = { Granted: { host_permissions: ["http://127.0.0.1/*"] }, Optional: { optional_host_permissions: ["http://127.0.0.1/*"] }, None: {} };
  for (const [kind, hosts] of Object.entries(kinds)) {
    const dir = join(work, `tip-${kind.toLowerCase()}`);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "manifest.json"), JSON.stringify({ manifest_version: 3, name: `Tip ${kind}`, version: "1.0", action: {}, ...hosts }));
    expect((await hush.call("debug.extension", { path: dir })).ok).toBe(true);
  }
  const tips = (s: any) => Object.fromEntries(s.extensions.actions.filter((a: any) => a.name.startsWith("Tip ")).map((a: any) => [a.name, a.tooltip]));
  const plain = { "Tip Granted": "Tip Granted", "Tip Optional": "Tip Optional", "Tip None": "Tip None" };
  await hush.newTab(fixtures.url("/second"));
  const reached = await hush.waitFor("the granted host's line", s => s.page?.url === fixtures.url("/second") && tips(s)["Tip Granted"]?.includes("\n"));
  expect(tips(reached)).toEqual({ ...plain, "Tip Granted": "Tip Granted\nHas access to this site" });

  const outside = fixtures.url("/second").replace("127.0.0.1", "localhost");
  // The tab stays, so only its commit can take the line away.
  await hush.open(outside);
  const away = await hush.waitFor("a host outside its pattern", s => s.page?.url === outside && !s.page.loading);
  expect(away.tabs.general.active).toBe(reached.tabs.general.active);
  expect(tips(away)).toEqual(plain);
  await hush.newTab("hush://extensions");
  const own = await hush.waitFor("Hush's own page", s => s.page?.url === "hush://extensions" && !s.page.loading);
  expect(tips(own)).toEqual(plain);
});

// WebKit lacks four names a store build reaches: webNavigation.onHistoryStateUpdated, chrome.privacy, declarativeNetRequest.getDisabledRuleIds
// and runtime.onUpdateAvailable, so the face serves each the way Chrome does.
test("a page's pushState reaches onHistoryStateUpdated, chrome.privacy keeps a password manager's switch, and two reads answer as Chrome's", async () => {
  const gaps = packKey();
  storeAnswers.set(gaps.id, pack("gaps", gaps, m => {
    m.name = "Hush Face Gaps";
    m.action.default_title = "Hush Face Gaps Action";
    m.permissions = ["storage", "webNavigation", "tabs", "declarativeNetRequest"];
    m.optional_permissions = ["privacy"];
    m.host_permissions = ["<all_urls>"];
    m.declarative_net_request = { rule_resources: [{ id: "own", enabled: true, path: "rules.json" }] };
    delete m.side_panel;
  }, copy => writeFileSync(join(copy, "rules.json"), JSON.stringify([
    { id: 1, priority: 1, action: { type: "block" }, condition: { urlFilter: "/gaps-never.js", resourceTypes: ["script"] } }]))));
  // An ask shows only on the shown tab, so the list opens again before the add.
  await hush.newTab("hush://extensions");
  const listTab = (await hush.waitFor("the list tab", s => s.page?.url === "hush://extensions" && !s.page.loading)).tabs.general.active;
  const listed = (await hush.listPages()).find(entry => entry.tab === listTab)!;
  manager = hush.pages().find(p => (p as any).id === listed.id)!;
  await addFromStore(gaps.id, "Hush Face Gaps");
  const opened = await openPage("gaps", gaps.id);
  const on = (command: string, arg?: unknown) => opened.evaluate(([command, arg]) => (globalThis as any).ask(command, arg), [command, arg]);
  const heard = async () => ((await on("heard")) as any[]).filter(entry => String(entry[0]).startsWith("history") || entry[0] === "privacy");

  expect(await on("disabled", "own")).toEqual({ off: [], unknown: "Invalid ruleset id: nope." });
  expect(await on("updateEvent")).toBe("function");

  // A pushState, a replaceState and a step back between them each fire, and an anchor jump doesn't.
  expect(await on("historyOn")).toBe(true);
  await hush.newTab(fixtures.url("/hello?gaps"));
  await hush.waitFor("the page to push from", s => s.page?.url === fixtures.url("/hello?gaps") && !s.page.loading);
  const tab = await hush.waitForPage("the gaps page", p => p.url() === fixtures.url("/hello?gaps"));
  const tabs = (await on("tabsAt", fixtures.url("/hello?pushed"))) as number[];
  expect(tabs).toEqual([]);
  await tab.evaluate(() => history.pushState({}, "", "/hello?pushed"));
  await until("the push heard", async () => (await heard()).length >= 1);
  await tab.evaluate(() => { location.hash = "anchor"; });
  await tab.evaluate(() => history.replaceState({}, "", "/hello?replaced"));
  await until("the replace heard", async () => (await heard()).length >= 2);
  await tab.evaluate(() => history.go(-1));
  await until("the step heard", async () => (await heard()).length >= 3);
  const [pushed, replaced, stepped] = await heard();
  // The replace took the place of the anchor's entry, so one step back lands on the pushed address.
  const shown = ((await on("tabsAt", fixtures.url("/hello?pushed"))) as number[])[0];
  expect([pushed[0], pushed[1], typeof pushed[2], pushed[3], pushed[4]]).toEqual(["history", fixtures.url("/hello?pushed"), "number", [], 0]);
  expect(pushed[2]).toBeGreaterThanOrEqual(0);
  expect(replaced.slice(0, 2)).toEqual(["history", fixtures.url("/hello?replaced")]);
  expect([stepped[0], stepped[1], stepped[2], stepped[3]]).toEqual(["history", fixtures.url("/hello?pushed"), shown, ["forward_back"]]);
  expect(shown).toBe(pushed[2]);
  await Bun.sleep(300);
  expect((await heard()).length).toBe(3);
  await hush.key("w", "cmd");

  // chrome.privacy is there from the start and refuses until the user grants it, as the face's other optional namespaces do.
  expect(await on("privacyFails", ["get"])).toBe("The extension doesn't hold the privacy permission.");
  const granted = on("request", ["privacy"]);
  const asked = await hush.waitFor("Hush's ask", s => s.permission?.lines?.includes("Change your privacy-related settings"));
  await allowHere(asked);
  expect(await granted).toBe(true);
  expect(await on("privacyOn")).toBe(true);
  expect(await on("privacy", ["get"])).toEqual({ value: true, levelOfControl: "controllable_by_this_extension" });
  await on("privacy", ["set", { value: false }]);
  expect(await on("privacy", ["get"])).toEqual({ value: false, levelOfControl: "controlled_by_this_extension" });
  await until("the change heard", async () => (await heard()).some(entry => entry[0] === "privacy"));
  expect((await heard()).filter(entry => entry[0] === "privacy")).toEqual([["privacy", false, "controlled_by_this_extension"]]);
  // Each profile keeps its own file, and an earlier test's Spaces made more than one.
  const kept = readdirSync(hush.dir, { recursive: true }).map(String).filter(path => path.endsWith("extension-settings.json"))
    .map(path => readFileSync(join(hush.dir, path), "utf8"));
  expect(kept.filter(text => text.includes(gaps.id))).toHaveLength(1);
  expect(await on("privacyFails", ["get", { incognito: true }])).toBe("You do not have permission to access incognito preferences.");
  expect(await on("privacyFails", ["set", { value: "no" }])).toBe("The setting's value must be true or false.");
  await on("privacy", ["clear"]);
  expect(await on("privacy", ["get"])).toEqual({ value: true, levelOfControl: "controllable_by_this_extension" });

  // None of the four names logs as missing any more.
  for (const name of ["webNavigation.onHistoryStateUpdated", "privacy", "declarativeNetRequest.getDisabledRuleIds", "runtime.onUpdateAvailable"]) {
    expect(hush.log()).not.toContain(`extension ${gaps.id} reached chrome.${name},`);
  }
  await hush.call("task.end", { name: "gaps" });
});
