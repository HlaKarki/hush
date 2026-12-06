import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { center } from "../lib/sidebar";

// S56 the trace and its report: a log line, a menu command and a late input each land on the one timeline that debug.trace answers,
// in time order, with no key and no address in it.
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("hiccup");
});

afterAll(async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const report = async () => (await hush.call("debug.trace")).report;
const entries = async (kind: string) => (await report()).entries.filter((e: any) => e.kind === kind);

test("the report carries its header, the system's state and this launch's log lines in time order", async () => {
  const r = await report();
  expect(r.version).toBe(1);
  expect(r.reason).toBe("debug");
  expect(r.window).toBe(180);
  expect(r.covers).toBe(180);
  expect(r.system.cores).toBeGreaterThan(0);
  expect(r.system.load).toHaveLength(3);
  expect(["nominal", "fair", "serious", "critical"]).toContain(r.system.thermal);
  expect(Object.keys(r.counts.stalls).sort()).toEqual(["100", "250", "30", "50"]);
  expect(r.summary.length).toBeGreaterThan(0);
  const ats = r.entries.map((e: any) => e.at);
  expect(ats.every((at: number) => at <= 0 && at >= -180)).toBe(true);
  expect([...ats].sort((a, b) => a - b)).toEqual(ats);
  expect(r.entries.some((e: any) => e.kind === "log" && e.text.startsWith("hush starting"))).toBe(true);
});

test("a menu command lands in the trace by its action's name", async () => {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar?.shown);
  const commands = await entries("command");
  expect(commands.at(-1).name).toBe("newTab:");
  await hush.key("escape");
  await hush.waitFor("the command bar closed", s => !s.commandBar?.shown);
});

test("Report a Hiccup saves the last 3 minutes, and its toast shows the file in Finder", async () => {
  await hush.key("h", "cmd", "ctrl");
  const s = await hush.waitFor("the saved toast", s => s.toast?.text === "Saved a report of the last 3 minutes" && s.toast.action === "Show in Finder");
  const names = readdirSync(join(hush.dir, "hiccups")).filter(name => name.endsWith("-asked.json"));
  expect(names).toHaveLength(1);
  const file = join(hush.dir, "hiccups", names[0]);
  const saved = JSON.parse(readFileSync(file, "utf8"));
  expect(saved.reason).toBe("asked");
  expect(saved.window).toBe(180);
  expect(saved.entries.filter((e: any) => e.kind === "command").at(-1).name).toBe("reportHiccup:");
  await hush.click(...center(s.toast.button));
  const shown = await hush.waitFor("the reveal", s => s.downloads.opened.length === 1);
  expect(shown.downloads.opened).toEqual([{ path: file, how: "reveal" }]);
});

const lates = async (count: number) => {
  let r = await report();
  // debug.late answers before the app's queue hands the key over, so this reads the report until the key is in it.
  for (let i = 0; i < 100 && r.counts.late < count; i++) r = await report();
  expect(r.counts.late).toBe(count);
  return r;
};

test("a key handled 200 ms after it was made is one late input, and the report says so", async () => {
  await hush.call("debug.late", { ms: 200 });
  const r = await lates(1);
  const late = r.entries.filter((e: any) => e.kind === "late");
  expect(late).toHaveLength(1);
  expect(Object.keys(late[0]).sort()).toEqual(["at", "event", "kind", "ms"]);
  expect(late[0].event).toBe("keyDown");
  expect(late[0].ms).toBeGreaterThanOrEqual(200);
  expect(late[0].ms).toBeLessThan(5000);
  expect(r.summary.some((line: string) => line.startsWith("1 input came late. It was a keyDown handled"))).toBe(true);
});

test("a backlog of late keys leaves one entry for the key that waited longest, and a later late key starts a new one", async () => {
  // A fake key made before the last late key was handled would count as part of that key's backlog, so each new one waits past its own age.
  await Bun.sleep(600);
  await hush.call("debug.backlog", { ms: [400, 300, 250] });
  let r = await lates(2);
  let late = r.entries.filter((e: any) => e.kind === "late");
  expect(late.at(-1).ms).toBeGreaterThanOrEqual(400);
  await hush.state();
  expect((await report()).counts.late).toBe(2);
  await Bun.sleep(300);
  await hush.call("debug.late", { ms: 120 });
  r = await lates(3);
  late = r.entries.filter((e: any) => e.kind === "late");
  expect(late.at(-1).ms).toBeGreaterThanOrEqual(120);
  expect(late.at(-1).ms).toBeLessThan(400);
});

test("a key on time and a key over 30 s old are no late input", async () => {
  await hush.call("debug.late", { ms: 0 });
  await hush.call("debug.late", { ms: 31000 });
  await hush.state();
  await hush.state();
  expect((await report()).counts.late).toBe(3);
});

test("a stall that began before the window's start comes whole, with the samples it took before that start", async () => {
  const mine = (r: any) => r.entries.filter((e: any) => e.kind === "stall" && e.ms >= 1490 && e.samples.some((s: any) => s.frames.some((f: string) => f.includes("debugStall(ms:wait:)")))).at(-1);
  await hush.call("debug.stall", { ms: 1500, how: "busy" }, 30000);
  // The window starts 200 ms into the stall, so the two calls' own delay has 1.3 s to spare.
  const window = 1.3;
  const cut = mine((await hush.call("debug.trace", { window })).report);
  const whole = mine(await report());
  const start = (-cut.at - window) * 1000;
  expect(start).toBeGreaterThan(0);
  expect(start).toBeLessThan(cut.ms);
  expect(cut.samples.some((s: any) => s.after < start)).toBe(true);
  expect(cut.samples).toEqual(whole.samples);
});
