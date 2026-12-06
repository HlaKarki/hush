import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { bundle, Hush, expectQuit, macprobe, teamOf } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { start } from "../lib/spawner";
import { drawn } from "../lib/frames";
import { ControlClient } from "../../agent/src/control";

// S1 boot: Hush comes up with its window, control socket and app icon, never takes focus, and loads a page. A test instance has a pasteboard of its own, so Copy URL,
// Copy URL as Markdown and a page's paste never touch what the user copied.
const fixtures = serveFixtures();
let hush: Hush;
const bundleID = Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", join(bundle, "Contents/Info.plist")])
  .stdout.toString().trim();
const release = !bundleID.endsWith(".debug");
// The group carries the signing team's prefix, so a build signed ad hoc has none to carry.
const grouped = release && teamOf(bundle) !== null;

beforeAll(async () => {
  hush = await Hush.launch("boot");
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

test("boots with one window and one page, and stays in the background", async () => {
  const state = await hush.waitFor("window on screen", s => s.window?.visible && !s.app.hidden);
  expect(state.app.active).toBe(false);
  expect(state.app.icon).toBe("AppIcon");
  expect(state.counts).toEqual({ pages: 1, browsers: 1 });
  // A hidden overlay still costs memory and launch time, so a launch and a state read build none.
  expect(state.built).toEqual([]);
  // A Release build signed without its group could never reach the guarded folder, and a Debug build carries no group, so each is checked here.
  expect(state.profile).toEqual({ dir: hush.dir, guarded: false, moved: false, entitled: grouped });
  expect(hush.pages()).toHaveLength(1);
});

// Only the Release build carries the profile's group, so a Debug test instance can't open the user's profile, and neither carries the
// group of the earlier Chromium build, Hush ArcCore.
test("the WebKit group alone signs the Release build and no group signs the Debug one", () => {
  const signed = Bun.spawnSync(["codesign", "-d", "--entitlements", "-", "--xml", bundle]).stdout.toString();
  expect(bundleID).toMatch(/^dev\.hla\.hush/);
  expect(/<string>[A-Z0-9]+\.dev\.hla\.hush<\/string>/.test(signed)).toBe(false);
  expect(/<string>[A-Z0-9]+\.dev\.hla\.hush\.webkit<\/string>/.test(signed)).toBe(grouped);
});

test("a client that speaks no protocol Hush speaks gets protocol_mismatch", async () => {
  await expect(hush.call("hello", { versions: [99] })).rejects.toMatchObject({ code: "protocol_mismatch" });
  await expect(hush.call("hello")).rejects.toMatchObject({ code: "protocol_mismatch" });
});

test("a client with no Hush to talk to gets hush_not_running", async () => {
  const nobody = join(hush.dir, "nobody.sock");
  await expect(ControlClient.connect(nobody)).rejects.toMatchObject({ code: "hush_not_running" });
  await expect(ControlClient.connect(nobody)).rejects.toThrow(`no Hush is listening at ${nobody}, so open Hush first`);
});

// A second launch on one folder would move stores out from under the first one's helpers, so it quits the way Chromium's own guard does.
test("a second launch on the same folder quits with 24 and leaves the first one running", async () => {
  const second = Bun.spawn([join(bundle, "Contents/MacOS/Hush"), "--hush-test", hush.dir, "--hush-url", fixtures.url("/hello")],
    { stdout: "ignore", stderr: "ignore" });
  const exit = await Promise.race([second.exited, Bun.sleep(10000).then(() => null)]);
  if (exit === null) second.kill(9);
  expect(exit).toBe(24);
  // Both launches write one log, so the first one's next line must land after the second's instead of over it.
  const loads = () => hush.log().split("\n").filter(l => / page loaded /.test(l)).length;
  const before = loads();
  await hush.open(fixtures.url("/hello?after"));
  await hush.waitFor("the first launch logged a load", () => loads() > before);
  expect(hush.log().split("another Hush runs on this folder, so this one quits").length - 1).toBe(1);
  expect((await hush.state()).window.visible).toBe(true);
});

// A Release test instance's WebKit folders are the user's own, and a Debug one on the Mac's home shares them with every other test.
test("the store move says why it moves nothing in a test that shares WebKit's folders", () => {
  expect(hush.log()).toContain(release ? "webkit: a Release test instance moves no store, since that build's WebKit folders hold the user's"
    : "webkit: a test on the Mac's own home moves no store, since every test shares WebKit's folders there");
});

// A stray test instance takes the links open hands to this build, so a runner that dies must not leave one behind.
test("a test instance quits when the runner that started it exits without quitting it", async () => {
  const runner = Bun.spawn(["bun", "-e", `
    import { Hush } from ${JSON.stringify(join(import.meta.dir, "../lib/hush"))};
    const hush = await Hush.launch("orphan", { cdp: false });
    console.log(JSON.stringify({ pid: hush.pid, dir: hush.dir }));
    process.exit(0);
  `], { stdout: "pipe", stderr: "inherit" });
  const { pid, dir } = JSON.parse(await new Response(runner.stdout).text());
  expect(await runner.exited).toBe(0);
  const running = () => { try { return process.kill(pid, 0); } catch { return false; } };
  for (const end = Date.now() + 5000; running() && Date.now() < end;) await Bun.sleep(100);
  expect(running()).toBe(false);
  rmSync(join(dir, "User Data"), { recursive: true, force: true });
});

test("a launch whose Hush ends during boot rejects with how it ended", async () => {
  const fake = (name: string, script: string) => {
    const app = join(hush.dir, `${name}.app`), binary = join(app, "Contents/MacOS/Hush");
    mkdirSync(dirname(binary), { recursive: true });
    writeFileSync(binary, `#!/bin/sh\n${script}\n`);
    chmodSync(binary, 0o755);
    return app;
  };
  // A nested wait that starts inside one of the spawner's messages can miss the rest of them, so this one starts right after an exit
  // message, the way a relaunch right after a quit does.
  await (await start(["/usr/bin/true"], process.env)).exited;
  await expect(Hush.launch("exits", { bundle: fake("exits", "exit 78"), cdp: false })).rejects.toThrow("Hush exited 78 during boot");
  await expect(Hush.launch("killed", { bundle: fake("killed", "kill -KILL $$"), cdp: false })).rejects.toThrow("Hush ended during boot with SIGKILL");
}, 15000);

test("a page shows its site in the address field, and Cmd+L shows the whole URL", async () => {
  await hush.page().goto(fixtures.url("/hello"));
  const site = new URL(fixtures.url("/hello")).host;
  const state = await hush.waitFor("address sync", s => s.address === site);
  expect(state.window.title).toBe("Hello");
  await hush.key("l", "cmd");
  await hush.waitFor("the whole URL to edit", s => s.responder.inAddress && s.address === fixtures.url("/hello"));
  await hush.key("escape");
  await hush.waitFor("the site again", s => s.responder.inPage && s.address === site);
  // Google refuses sign-in to a browser whose pages say automation drives them, so navigator.webdriver must read false.
  expect(await hush.page().evaluate(() => navigator.webdriver)).toBe(false);
  // Sites and extensions take a WebKit view with no Safari token for an app's own web view, so each page names Safari.
  expect(await hush.page().evaluate(() => navigator.userAgent)).toMatch(/ Version\/\d+(\.\d+)* Safari\/605\.1\.15$/);
  const shot = await hush.capture("hello");
  expect(shot).toEndWith(".png");
});

// AppKit calls a test window covered since it sits on no screen, so a test instance keeps WebKit's occlusion check off
// unless a scenario asks for it, and the user's pages draw as they would on the user's screen.
test("a test instance's own tab keeps drawing in its window, which AppKit calls covered", async () => {
  // A read about 1 s after launch found the window uncovered on a loaded Mac, so wait for it.
  const s = await hush.waitFor("the window covered", s => s.window.occluded);
  const tab = { tab: s.tabs.general.active as string };
  expect(((await hush.call("debug.agentLeft", tab)) as any).occlusion).toBe(false);
  const seen = await drawn(hush, tab);
  expect(seen.visibility).toBe("visible");
  expect(seen.frames).toBeGreaterThan(5);
});

// The warning's lookups go to the Mac's own Safe Browsing service, which no test's watch covers, so a test instance's pages run with it off.
test("a test instance's tab runs with WebKit's fraudulent website warning off", async () => {
  const tab = { tab: (await hush.state()).tabs.general.active as string };
  expect(((await hush.call("debug.agentLeft", tab)) as any).fraudWarning).toBe(false);
});

test("Cmd+Shift+C copies the URL without its tracking parameters to Hush's own pasteboard and says Copied URL", async () => {
  await hush.page().goto(fixtures.url("/hello?id=3&utm_source=news&fbclid=abc#top"));
  await hush.waitFor("the tracked URL", s => s.page?.url === fixtures.url("/hello?id=3&utm_source=news&fbclid=abc#top"));
  await hush.key("c", "cmd", "shift");
  const state = await hush.waitFor("the copied URL", s => s.clipboard === fixtures.url("/hello?id=3#top") && s.toast?.shown);
  expect(state.toast.text).toBe("Copied URL");
  expect(state.toast.icon).toBe("doc.on.doc");
  expect(state.motion.filter((m: any) => m.view === "toast")).toEqual([{ view: "toast", kind: "enter", duration: 0.18, scale: 0.95, reduced: false }]);
  await hush.capture("copied-url");
  // The user may still be reading the toast, so it waits while the pointer rests on it and goes once the pointer leaves.
  // The toast sits at the top center of the page, 12 pt under the toolbar, as in Dia.
  const box = state.toast.frame;
  expect(box.y).toBe(state.sidebar.card.y + 12);
  expect(Math.abs(box.x + box.w / 2 - (state.sidebar.card.x + state.sidebar.card.w / 2))).toBeLessThanOrEqual(1);
  await hush.hover(box.x + box.w / 2, box.y + box.h / 2);
  await Bun.sleep(2500);
  const held = await hush.state();
  expect(held.toast).toMatchObject({ shown: true, held: true, text: "Copied URL" });
  await hush.hover(box.x + box.w / 2, box.y + 200);
  const left = Date.now();
  await hush.waitFor("the toast gone once the pointer left", s => !s.toast.shown && !s.toast.held);
  expect(Date.now() - left).toBeGreaterThan(1200);
});

test("Cmd+Shift+Option+C copies the page as a Markdown link, also without its tracking parameters, and says so", async () => {
  await hush.key("c", "cmd", "alt", "shift");
  const state = await hush.waitFor("the Markdown link", s => s.clipboard === `[Hello](${fixtures.url("/hello?id=3#top")})` && s.toast?.text === "Copied URL as Markdown");
  expect(state.toast.shown).toBe(true);
  // A toast leaves faster than it came in.
  const gone = await hush.waitFor("the toast gone", s => !s.toast.shown);
  const toast = gone.motion.filter((m: any) => m.view === "toast");
  expect(toast.at(-1)).toMatchObject({ kind: "exit", scale: null, reduced: false });
  expect(toast.at(-1).duration).toBeLessThan(toast.findLast((m: any) => m.kind === "enter").duration);
});

// A locked screen hides every app's windows from the Accessibility API, so this check needs an unlocked session.
const locked = macprobe("trusted").locked;
if (locked) console.log("skipping the Accessibility check: the screen is locked");

test.skipIf(locked)("the Accessibility API sees the window and its address field", async () => {
  const hidden = await hush.axHidden();
  if (hidden) return console.log(`skipping the Accessibility check: ${hidden}`);
  const tree = macprobe("ax", String(hush.pid), "4");
  const flat: any[] = [];
  const walk = (node: any) => { flat.push(node); (node.children ?? []).forEach(walk); };
  walk(tree);
  expect(flat.filter(n => n.role === "AXWindow").map(n => n.title).join(", ")).toMatch(/(^|, )Hello/);
  expect(flat.some(n => n.role === "AXTextField" && n.value === new URL(fixtures.url("/hello")).host)).toBe(true);
});

test("Opt+Shift+Cmd+V pastes Hush's own pasteboard without its style, and Cmd+V keeps the style", async () => {
  await hush.open(fixtures.url("/paste"));
  await hush.waitFor("the paste page", s => s.page?.title === "Paste" && !s.page.loading && s.responder.inPage);
  const page = hush.page();
  await hush.call("debug.clipboard", { text: "bold words", html: "<b>bold words</b>" });
  await page.focus("#box");
  // Only true or false comes back from the page, so a paste from the wrong pasteboard can never print what the user copied.
  const pasted = (html: string) =>
    page.waitForFunction(h => document.querySelector("#box")!.innerHTML === h, html, { timeout: 5000 });
  await hush.key("v", "cmd", "opt", "shift");
  await pasted("bold words");
  await page.evaluate(() => { document.querySelector("#box")!.innerHTML = ""; });
  await hush.key("v", "cmd");
  await pasted("<b>bold words</b>");
});
