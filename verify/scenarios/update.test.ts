import { afterAll, beforeAll, expect, test } from "bun:test";
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { bundle, Hush, expectQuit, lsregister, runDir, teamOf } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S53 update: scripts/install-webkit leaves a tested build in update/next.noindex while Hush runs, under the bundle's own name. Hush waits while the user is there or a restart
// would lose something, then starts hush-update, quits, and hush-update swaps the build in. Here Hush runs from a copy of the
// build, so the swap replaces that copy, and the harness stands in for the reopen that a test instance can't do.
const fixtures = serveFixtures();
const args = ["--hush-url", fixtures.url("/hello")];
// The swap goes by the bundle's own name, which can hold a space, so the copy keeps it.
const app = basename(bundle);
const target = join(runDir, "update-app", app);
const key = (name: string) => Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", `Print :${name}`, join(bundle, "Contents/Info.plist")]).stdout.toString().trim();
const commit = key("HushCommit");
// An id with .webkit added or taken away names another app, so this is an id this bundle doesn't have.
const own = key("CFBundleIdentifier");
const theirs = own.includes(".webkit") ? own.replace(".webkit", "") : own.replace("dev.hla.hush", "dev.hla.hush.webkit");
// A build with no team takes no update, so the swap tests need a team's build and the refusal test needs one with none.
const signed = teamOf(bundle) !== null;
let hush: Hush;
let dir: string;

// scripts/install-webkit asks this before it replaces a bundle, and a wrong no would put a new build under a running Hush.
const running = () => Bun.spawnSync([join(import.meta.dir, "../../scripts/hush-running"), target]).exitCode;
const copy = (to: string) => expect(Bun.spawnSync(["/bin/cp", "-Rc", bundle, to]).exitCode).toBe(0);
const there = { active: true, shown: true, unseenFor: 0, idleFor: 0 };
const away = { active: false, shown: false, unseenFor: 60, idleFor: 0 };
const say = (where: object) => hush.call("debug.update", where).then((r: any) => r.state as string);
const file = (name: string) => join(dir, "update", name);
// Spotlight calls an app by its staging folder's name for about 2 s after the swap, so each build waits under the bundle's
// own name in a folder Spotlight skips.
const held = (step: string) => file(`${step}.noindex/${app}`);
const folders = (...steps: string[]) => steps.flatMap(step => [step, `${step}.noindex`]).filter(name => existsSync(file(name)));
const read = (name: string) => JSON.parse(readFileSync(file(name), "utf8"));

// The staged copy keeps its inode through the renames, which is how a check tells it from the copy it replaced.
function stage(tamper = false, id?: string): number {
  rmSync(file("last.json"), { force: true });
  // scripts/install-webkit clears a refused build when it stages the next one.
  rmSync(file("failed.noindex"), { recursive: true, force: true });
  mkdirSync(file("staging.noindex"));
  copy(held("staging"));
  if (tamper) appendFileSync(join(held("staging"), "Contents/Resources/extra.txt"), "x");
  if (id) expect(Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", `Set :CFBundleIdentifier ${id}`, join(held("staging"), "Contents/Info.plist")]).exitCode).toBe(0);
  renameSync(file("staging.noindex"), file("next.noindex"));
  return statSync(held("next")).ino;
}

async function swapped(relaunch: string, staged: number) {
  expect(await hush.proc.exited).toBe(0);
  for (let i = 0; i < 400 && !existsSync(file("last.json")); i++) await Bun.sleep(50);
  expect(read("last.json")).toMatchObject({ result: "ok", relaunch, rev: commit, dry: true });
  expect(statSync(target).ino).toBe(staged);
  expect(folders("next", "applying", "old", "failed")).toEqual([]);
  const quit = await hush.quit();
  expectQuit(quit);
}

async function runRestart(): Promise<any> {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("restart to update");
  return hush.waitFor("the rows", s => s.commandBar.text === "restart to update" && s.commandBar.rows.length > 0);
}
const restart = (r: any) => r?.kind === "command" && r.title === "Restart to Update";

beforeAll(() => {
  mkdirSync(join(runDir, "update-app"), { recursive: true });
  copy(target);
});

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) await hush.quit();
  hush?.dropProfile();
  Bun.spawnSync([lsregister, "-u", target]);
  rmSync(join(runDir, "update-app"), { recursive: true, force: true });
  if (dir) for (const step of ["next", "applying", "old", "failed", "staging"]) rmSync(file(`${step}.noindex`), { recursive: true, force: true });
});

test("a staged build waits while the user is there, while a private window is open and while typed text sits in a page", async () => {
  hush = await Hush.launch("update", { args, bundle: target });
  dir = hush.dir;
  let s = await hush.waitFor("Hello", s => s.page?.title === "Hello");
  expect(s.update).toEqual({ waiting: null, state: "none" });
  // scripts/install-webkit stages this layout only for a Hush that says it reads it.
  expect(Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", "Print :HushUpdateLayout", join(target, "Contents/Info.plist")]).stdout.toString().trim()).toBe("2");
  expect(running()).toBe(0);
  expect((await runRestart()).commandBar.rows.filter(restart)).toEqual([]);
  await hush.key("escape");

  stage();
  s = await hush.waitFor("the build to be seen", s => s.update.waiting === commit);
  expect(s.update.state).toBe("waiting: the user is using the Mac");
  expect(read("status.json")).toMatchObject({ rev: commit, state: "waiting: the user is using the Mac" });
  expect(hush.log()).toContain(`update: ${commit} waiting: the user is using the Mac`);

  // A private window can't come back after the restart, so it holds the build.
  await hush.key("n", "cmd", "shift");
  await hush.waitFor("a private window", s => s.windows.length === 2 && s.windows[1].kind === "private");
  expect(await say(away)).toBe("waiting: a private window is open");
  await say(there);
  await hush.window(1).key("w", "cmd", "shift");
  s = await hush.waitFor("no private window", s => s.windows.length === 1);

  const card = s.sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
  await hush.waitFor("focus in the page", s => s.responder.inPage);
  await hush.type("draft");
  expect(await say(away)).toBe("waiting: text was typed into a page");
  await say(there);
  expect(hush.alive()).toBe(true);
  expect(statSync(held("next")).isDirectory()).toBe(true);
});

test.skipIf(signed)("a build signed without a team refuses a staged build with the user away, and Hush stays up", async () => {
  const before = statSync(target).ino;
  // The page moves on, so the typed text is gone and nothing holds the build back.
  await hush.open(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second");
  expect(await say(away)).toBe("applying, Hush comes back hidden");
  const s = await hush.waitFor("the refusal", s => s.update.state.startsWith("refused"));
  expect(s.update).toEqual({ waiting: null, state: `refused ${commit}: hush-update has no signing team` });
  expect(hush.alive()).toBe(true);
  expect(statSync(target).ino).toBe(before);
  expect(folders("next", "applying", "failed")).toEqual(["failed.noindex"]);
  expect(existsSync(file("last.json"))).toBe(false);
  const quit = await hush.quit();
  expectQuit(quit);
});

test.skipIf(!signed)("with the user away the build goes in, and the next launch shows the tabs and the Little window and names the build", async () => {
  // The page moves on, so the typed text is gone and nothing holds the build back.
  await hush.open(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second");
  await hush.newTab(fixtures.url("/third"));
  await hush.waitFor("Third", s => s.page?.title === "Third");
  // A Little window comes back after the restart, so it no longer holds the build.
  await hush.key("n", "cmd", "opt");
  await hush.waitFor("a Little window", s => s.little.length === 1 && s.little[0].fieldFocused);
  await hush.little().type(fixtures.url("/little"));
  await hush.little().key("return");
  await hush.waitFor("Little in the Little window", s => s.little[0].title === "Little" && !s.little[0].loading);
  const staged = statSync(held("next")).ino;
  expect(statSync(target).ino).not.toBe(staged);
  expect(await say(away)).toBe("applying, Hush comes back hidden");
  await swapped("hidden", staged);

  hush = await Hush.launch("update", { dir, args, bundle: target });
  // A restored tab's row shows its address until the page's title lands, so the wait is on the rows.
  const titles = (s: any) => s.tabs.general?.open.map((t: any) => t.title) ?? [];
  let s = await hush.waitFor("the tabs and the Little window", s => s.page?.title === "Third" && titles(s).join() === "Second,Third"
    && s.little[0]?.title === "Little");
  expect(titles(s)).toEqual(["Second", "Third"]);
  expect(s.little.map((l: any) => [l.space, l.url])).toEqual([["general", fixtures.url("/little")]]);
  expect(s.update).toEqual({ waiting: null, state: "none" });
  expect(hush.log()).toContain(`update: now on ${commit}`);
  expect(s.toast?.shown ?? false).toBe(false);
  expect(read("last.json").reported).toBe(true);
  // The toast waits for the user to come back to Hush.
  await hush.call("debug.update", { activate: true });
  s = await hush.waitFor("the toast", s => s.toast?.shown);
  expect(s.toast.text).toBe(`Updated to ${commit}`);
  await hush.capture("updated-toast");

  // The real helper writes its result about 5 s after it reopens Hush, so a result that lands on a running Hush shows too.
  writeFileSync(file("late.json"), JSON.stringify({ result: "ok", rev: "abc1234", relaunch: "front" }));
  renameSync(file("late.json"), file("last.json"));
  s = await hush.waitFor("the late result's toast", s => s.toast?.shown && s.toast.text === "Updated to abc1234");
  expect(hush.log()).toContain("update: now on abc1234");
  expect(read("last.json").reported).toBe(true);
});

test.skipIf(!signed)("a build whose files changed after signing is refused, and Hush stays up", async () => {
  const before = statSync(target).ino;
  stage(true);
  await hush.waitFor("the build to be seen", s => s.update.waiting === commit);
  expect(await say(away)).toBe("applying, Hush comes back hidden");
  const s = await hush.waitFor("the refusal", s => s.update.state.startsWith("refused"));
  expect(s.update).toEqual({ waiting: null, state: expect.stringContaining(`refused ${commit}: the staged build's signature doesn't hold`) });
  expect(hush.alive()).toBe(true);
  expect(statSync(target).ino).toBe(before);
  expect(folders("next", "applying", "failed")).toEqual(["failed.noindex"]);
  expect(readdirSync(file("failed.noindex"))).toEqual([app]);
  expect(existsSync(file("last.json"))).toBe(false);
  expect(read("status.json").state).toStartWith("refused");
  await say(there);
});

test.skipIf(!signed)("a build that names another app's id is refused, so no app takes another's update", async () => {
  const before = statSync(target).ino;
  stage(false, theirs);
  await hush.waitFor("the build to be seen", s => s.update.waiting === commit);
  expect(await say(away)).toBe("applying, Hush comes back hidden");
  const s = await hush.waitFor("the refusal", s => s.update.state.startsWith("refused"));
  expect(s.update).toEqual({ waiting: null, state: expect.stringContaining(`refused ${commit}: the staged build is ${theirs}, another app`) });
  expect(hush.alive()).toBe(true);
  expect(statSync(target).ino).toBe(before);
  expect(folders("next", "applying", "failed")).toEqual(["failed.noindex"]);
  expect(existsSync(file("last.json"))).toBe(false);
  await say(there);
});

test.skipIf(!signed)("Restart to Update takes the build at once, and the user's own quit takes it on the way out", async () => {
  let staged = stage();
  await hush.waitFor("the build to be seen", s => s.update.waiting === commit);
  // A private window holds an idle update back, and the user's own command goes ahead.
  await hush.key("n", "cmd", "shift");
  await hush.waitFor("a private window", s => s.windows.length === 2 && s.windows[1].kind === "private");
  let s = await runRestart();
  for (let i = 0; i < 8 && !restart(s.commandBar.rows[s.commandBar.selected]); i++) {
    await hush.key("down");
    s = await hush.state();
  }
  expect(restart(s.commandBar.rows[s.commandBar.selected])).toBe(true);
  await hush.capture("restart-row");
  await hush.key("return");
  await swapped("front", staged);

  hush = await Hush.launch("update", { dir, args, bundle: target });
  s = await hush.waitFor("the tabs and the Little window", s => s.tabs.general?.open.length === 2 && s.little[0]?.title === "Little");
  expect(s.little).toHaveLength(1);
  expect(s.windows.map((w: any) => w.kind)).toEqual(["main"]);
  staged = stage();
  await hush.waitFor("the build to be seen", s => s.update.waiting === commit);
  const quit = await hush.quit();
  expectQuit(quit);
  for (let i = 0; i < 400 && !existsSync(file("last.json")); i++) await Bun.sleep(50);
  expect(read("last.json")).toMatchObject({ result: "ok", relaunch: "none", rev: commit, dry: true });
  expect(statSync(target).ino).toBe(staged);
  expect(hush.log()).toContain("applying, Hush stays quit");
  expect(running()).toBe(1);
});
