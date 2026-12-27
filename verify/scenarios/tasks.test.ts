import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { ControlClient } from "../../agent/src/control";

// S3 start or resume a task, with S2's suspend: a task runs in its Space's profile in a window nobody sees, its
// tabs and popups stay there, and its pages come back after Hush restarts.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("tasks");
});

afterAll(async () => {
  fixtures.stop();
  if (hush.alive()) await hush.quit();
});

const taskFile = (dir: string, name: string) => JSON.parse(readFileSync(join(dir, "tasks", name, "task.json"), "utf8"));
const logEvents = (dir: string, name: string) =>
  readFileSync(join(dir, "tasks", name, "log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l).event);

test("a task starts in its Space's profile with one page that no window shows", async () => {
  const started = await hush.call("task.start", { name: "grades", space: "campus", allow: ["*"] });
  expect(started).toMatchObject({ task: "grades", space: "campus", resumed: false });
  expect(started.targetIDs).toHaveLength(1);

  const spaces = await hush.call("spaces.list");
  const campus = spaces.find((s: any) => s.id === "campus");
  expect(campus.loaded).toBe(true);
  expect(campus.profile).not.toBe(spaces.find((s: any) => s.id === "general").profile);
  expect(JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces[1].profile).toBe(campus.profile);

  const page = await hush.pageFor(started.targetIDs[0]);
  await page.goto(fixtures.url("/hello"));
  expect(await page.title()).toBe("Hello");

  const state = await hush.state();
  expect(state.tasks).toEqual([expect.objectContaining({ name: "grades", key: false, shownInCard: false, state: "running",
    pages: [expect.objectContaining({ title: "Hello", shown: false })] })]);
  expect(state.page.url).toBe("about:blank");
  expect(taskFile(hush.dir, "grades")).toMatchObject({ state: "running", space: "campus" });
  expect(logEvents(hush.dir, "grades")).toEqual(["started"]);
});

test("starting a running task again returns the same pages with resumed true", async () => {
  const first = await hush.call("task.start", { name: "grades", space: "Campus", allow: ["*"] });
  expect(first.resumed).toBe(true);
  const listed = await hush.call("task.list");
  expect(listed.map((t: any) => t.name)).toEqual(["grades"]);
  expect(listed[0].pages[0].targetID).toBe(first.targetIDs[0]);
});

test("bad names, bad allow entries, unknown Spaces and a second Space for one task come back as errors", async () => {
  const code = (args: object) => hush.call("task.start", args).then(() => "no error", (e: any) => e.code);
  expect(await code({ name: "Bad Name", space: "campus", allow: [] })).toBe("bad_name");
  expect(await code({ name: "x", space: "work", allow: [] })).toBe("unknown_space");
  expect(await code({ name: "x", space: "campus", allow: ["example.edu", "example.edu/grades"] })).toBe("bad_allow");
  expect(await code({ name: "grades", space: "personal", allow: [] })).toBe("space_mismatch");
  expect(await hush.call("task.end", { name: "nope" }).then(() => "no error", (e: any) => e.code)).toBe("unknown_task");
});

test("a request nested too deep comes back as an error, and the next one on that connection still answers", async () => {
  const agent = await ControlClient.connect(join(hush.dir, "control.sock"));
  const nested = (levels: number) => JSON.parse("[".repeat(levels) + "]".repeat(levels));
  const code = (args: object) => agent.call("task.list", args).then(() => "no error", (e: any) => e.code);
  expect(await code({ value: nested(400) })).toBe("bad_request");
  expect(await code({ value: nested(20) })).toBe("no error");
  agent.close();
});

test("an agent that leaves while its task's Space still loads starts nothing there", async () => {
  // A held load would hold every Space of the shared instance, so this one has its own, and a failure here leaves the other tests alone.
  const dir = join(runDir, `tasks-left-${Math.random().toString(36).slice(2, 6)}`);
  mkdirSync(dir, { recursive: true });
  // Only a Space with a saved profile reads its history off the main thread, where the load gap can hold it.
  writeFileSync(join(dir, "spaces.json"), JSON.stringify({ version: 2, spaces: [
    { id: "general", name: "General", sites: [], profile: "Default" }, { id: "personal", name: "Personal", sites: [], profile: "Personal" }] }));
  // The gap is longer than any test runs, so only debug.endLoadGap or the quit ends the load.
  const own = await Hush.launch("tasks-left", { dir, args: ["--hush-load-gap=600"] });
  let quit;
  try {
    const agent = await ControlClient.connect(join(dir, "control.sock"));
    agent.call("task.start", { name: "left", space: "personal", allow: ["*"] }).catch(() => {});
    await own.waitFor("the held load", () => own.log().includes(" history of Personal holds its load "));
    agent.close();
    // Hush tells the tasks about a closed connection before it handles any request it reads after that, so the load's end comes second.
    await own.waitFor("the agent gone", s => s.callers.length === 1);
    await own.call("debug.endLoadGap");
    // Both starts wait on one load, so this one's answer says the first is over too.
    await own.call("task.start", { name: "stayed", space: "personal", allow: ["*"] });
    expect((await own.call("task.list")).map((t: any) => t.name)).toEqual(["stayed"]);
    expect(existsSync(join(dir, "tasks", "left"))).toBe(false);
  } finally {
    quit = await own.quit();
  }
  expectQuit(quit);
  own.dropProfile();
});

test("a tab and a window.open popup from a task page stay in the task's hidden window", async () => {
  const { targetIDs } = await hush.call("task.start", { name: "grades", space: "campus", allow: ["*"] });
  const page = (await hush.pageFor(targetIDs[0]));
  await page.goto(fixtures.url("/popup"));
  const [tab] = await Promise.all([page.context().waitForEvent("page", { timeout: 5000 }), page.click("#open")]);
  await tab.waitForLoadState();
  const [popup] = await Promise.all([page.context().waitForEvent("page", { timeout: 5000 }), page.click("#window")]);
  await popup.waitForLoadState();
  expect(await popup.evaluate(() => window.opener !== null)).toBe(true);

  const state = await hush.waitFor("three task pages", s => s.tasks[0]?.pages.length === 3);
  expect(state.popups).toEqual([]);
  expect(state.tasks[0]).toMatchObject({ shownInCard: false, key: false, card: null });
  expect(state.page.url).toBe("about:blank");
  const { targetIDs: now } = await hush.call("task.pages", { name: "grades" });
  expect(now).toHaveLength(3);
});

test("ending a task closes its pages and window and keeps its folder", async () => {
  expect(await hush.call("task.end", { name: "grades" })).toEqual({ ended: "grades" });
  const state = await hush.waitFor("the task gone", s => s.counts.browsers === 1);
  expect(state.tasks).toEqual([]);
  expect(state.counts.pages).toBe(1);
  expect(taskFile(hush.dir, "grades")).toMatchObject({ state: "ended", pages: [] });
  expect(logEvents(hush.dir, "grades")).toEqual(["started", "ended"]);
});

test("a running task suspends on quit and comes back with its pages after a restart", async () => {
  const { targetIDs } = await hush.call("task.start", { name: "keep", space: "campus", allow: ["*"] });
  await (await hush.pageFor(targetIDs[0])).goto(fixtures.url("/second"));
  const dir = hush.dir;
  const quit = await hush.quit();
  expectQuit(quit);
  expect(taskFile(dir, "keep")).toMatchObject({ state: "suspended", pages: [fixtures.url("/second")] });

  hush = await Hush.launch("tasks", { dir });
  const listed = await hush.call("task.list");
  expect(listed.find((t: any) => t.name === "keep")).toMatchObject({ state: "suspended" });
  // campus's profile hasn't loaded since the relaunch, so the start waits on its load and an end sent right behind lands in that wait.
  expect((await hush.call("spaces.list")).find((s: any) => s.id === "campus").loaded).toBe(false);
  const [resumed, busy] = await Promise.all([
    hush.call("task.start", { name: "keep", space: "campus", allow: ["*"] }),
    hush.call("task.end", { name: "keep" }).then(() => null, (e: any) => e),
  ]);
  expect(busy?.code).toBe("task_busy");
  expect(resumed.resumed).toBe(true);
  const page = (await hush.pageFor(resumed.targetIDs[0]));
  await page.waitForLoadState();
  expect(await page.title()).toBe("Second");
  expect(logEvents(dir, "keep")).toEqual(["started", "suspended", "resumed"]);

  const quitAgain = await hush.quit();
  expectQuit(quitAgain);
  hush.dropProfile();
});
