import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, readdirSync, utimesSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";

// S58 saving a report: the trace's last 3 minutes land in a JSON file next to hush.log, on request, after a long stall and during a hang.
let hush: Hush;
let folder: string;

beforeAll(async () => {
  hush = await Hush.launch("saves");
  await hush.waitFor("window on screen", s => s.window?.visible);
  folder = join(hush.dir, "hiccups");
});

afterAll(async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const report = /^\d{8}-\d{6}-.+\.json$/;
const reports = () => readdirSync(folder).filter(name => report.test(name)).sort();
const read = (name: string) => JSON.parse(readFileSync(join(folder, name), "utf8"));

async function settled() {
  await hush.call("debug.trace", { window: 1 });
  return (await hush.state()).trace.reports as string[];
}

test("debug.trace with save writes the report it answers, in the wire shape, and lists it", async () => {
  await hush.call("debug.stall", { ms: 120, how: "busy" });
  const { report: answered, path } = await hush.call("debug.trace", { save: true });
  expect(path.startsWith(folder + "/")).toBe(true);
  expect(basename(path)).toMatch(/^\d{8}-\d{6}-debug\.json$/);
  const file = JSON.parse(readFileSync(path, "utf8"));
  expect(file).toEqual(answered);

  expect(file.version).toBe(1);
  expect(file.reason).toBe("debug");
  expect(Number.isNaN(Date.parse(file.saved))).toBe(false);
  expect(file.window).toBe(180);
  const { system, counts } = file;
  expect(system.load.length).toBe(3);
  expect(system.cores).toBeGreaterThan(0);
  expect(typeof system.thermal).toBe("string");
  expect(typeof system.lowPower).toBe("boolean");
  expect(system.hz).toBeGreaterThan(0);
  expect(system.up).toBeGreaterThan(0);
  expect(system.pages).toBeGreaterThanOrEqual(1);
  expect(system.live).toBeGreaterThanOrEqual(1);
  expect(Object.keys(counts.stalls).length).toBeGreaterThan(0);
  expect(counts.awake).toBeGreaterThan(0);
  expect(file.summary.length).toBeGreaterThan(0);
  for (const entry of file.entries) {
    expect(entry.at).toBeLessThanOrEqual(0);
    expect(typeof entry.kind).toBe("string");
  }
  expect(file.entries.some((e: any) => e.kind === "stall" && e.ms >= 120)).toBe(true);

  expect((await hush.state()).trace.reports).toContain(basename(path));
  expect(hush.log()).toContain(`hiccup report saved: ${basename(path)}, `);
});

function reportSavedAt(name: string, saved: number) {
  writeFileSync(join(folder, name), "{}");
  utimesSync(join(folder, name), saved, saved);
}

test("a save keeps the newest 30 reports by save time and leaves other files alone", async () => {
  mkdirSync(folder, { recursive: true });
  const y2000 = Date.UTC(2000, 0, 1) / 1000;
  for (let i = 0; i < 31; i++) reportSavedAt(`20000101-0000${String(i).padStart(2, "0")}-old.json`, y2000 + i);
  writeFileSync(join(folder, "notes.txt"), "kept");
  const before = reports();
  const { path } = await hush.call("debug.trace", { save: true, window: 1 });
  expect(reports()).toEqual([...new Set([...before, basename(path)])].sort().slice(-30));
  expect(readdirSync(folder)).toContain("notes.txt");
});

test("a report saved after the clock moved back stays, and a report the user asked for outlives 30 that Hush saved by itself", async () => {
  for (const name of reports()) if (name.endsWith("-old.json")) reportSavedAt(name, 0);
  const y2001 = Date.UTC(2001, 0, 1) / 1000;
  for (let i = 0; i < 30; i++) reportSavedAt(`20990101-0000${String(i).padStart(2, "0")}-ahead.json`, y2001 + i);
  reportSavedAt("20010101-000000-asked.json", y2001 - 60);
  const { path } = await hush.call("debug.trace", { save: true, window: 1 });
  expect(existsSync(path)).toBe(true);
  const kept = reports();
  expect(kept).toContain("20010101-000000-asked.json");
  expect(kept.filter(name => !name.endsWith("-asked.json")).length).toBe(30);
  expect(kept).not.toContain("20990101-000000-ahead.json");
});

async function savedByItself() {
  const before = await settled();
  await hush.call("debug.trace", { window: 1, forget: true });
  return async () => (await settled()).filter(name => !before.includes(name) && /-(stall|late)\.json$/.test(name));
}

test("a stall of 400 ms or more saves one report by itself, and the next one inside 10 minutes saves none", async () => {
  const added = await savedByItself();
  await hush.call("debug.stall", { ms: 450, how: "busy" });
  const saved = await added();
  expect(saved.length).toBe(1);
  const file = read(saved[0]);
  expect(file.reason).toBe("stall");
  expect(file.entries.some((e: any) => e.kind === "stall" && e.ms >= 400)).toBe(true);
  await hush.call("debug.stall", { ms: 450, how: "busy" });
  expect(await added()).toEqual(saved);
});

test("a key handled 450 ms late saves one report by itself, and it holds that late input", async () => {
  const added = await savedByItself();
  const late = (await hush.state()).trace.late;
  await hush.call("debug.late", { ms: 450 });
  await hush.waitFor("the late key in the trace", s => s.trace.late > late);
  const saved = await added();
  expect(saved.length).toBe(1);
  const file = read(saved[0]);
  expect(file.reason).toBe("late");
  expect(file.entries.some((e: any) => e.kind === "late" && e.ms >= 450)).toBe(true);
});

test("a block still running at 3 s leaves a hang report with the stall open", async () => {
  const before = await settled();
  await hush.call("debug.stall", { ms: 3500, how: "busy" }, 20000);
  const added = (await settled()).filter(name => !before.includes(name));
  const hung = added.filter(name => name.endsWith("-hang.json"));
  expect(hung.length).toBe(1);
  const file = read(hung[0]);
  expect(file.reason).toBe("hang");
  expect(file.system.pages).toBeUndefined();
  const open = file.entries.filter((e: any) => e.kind === "stall" && e.open);
  expect(open.length).toBe(1);
  expect(open[0].phase).toBeUndefined();
  expect(open[0].ms).toBeGreaterThanOrEqual(3000);
  expect(open[0].samples.length).toBeGreaterThanOrEqual(20);
  expect(open[0].samples.some((s: any) => s.frames.some((f: string) => f.includes("Tracer.debugStall(ms:wait:)")))).toBe(true);
  expect(file.summary[0]).toContain("still held it when this report was saved");
});

test("a wait that times out names a report saved for it", async () => {
  const before = await settled();
  const failed = await hush.waitFor("a state that never comes", () => false, 300).catch((e: Error) => e.message);
  const named = /, hiccup report at (.+?\.json), last state /.exec(failed)?.[1] ?? "";
  expect(named.startsWith(folder + "/")).toBe(true);
  expect((await settled()).filter(name => !before.includes(name))).toEqual([basename(named)]);
  expect(read(basename(named)).reason).toBe("debug");
});
