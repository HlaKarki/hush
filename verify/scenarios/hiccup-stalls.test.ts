import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";

// S59 a stall: the main thread held past 30 ms between two run loop checkpoints lands in the trace with its length and phase.
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("stalls");
  await hush.waitFor("window on screen", s => s.window?.visible);
});

afterAll(async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

async function stalled(ms: number, how: string) {
  await hush.call("debug.stall", { ms, how });
  const { report } = await hush.call("debug.trace", { window: 5 });
  const stall = report.entries.filter((e: any) => e.kind === "stall" && e.ms >= ms).at(-1);
  expect(stall).toBeDefined();
  return stall;
}

test("a 200 ms busy block is one stall of 200 ms or more in plain work", async () => {
  const stall = await stalled(200, "busy");
  expect(stall.ms).toBeLessThan(2000);
  expect(stall.phase).toBe("work");
  const { trace } = await hush.state();
  expect(trace.watch).toBe("on");
  expect(trace.stalls[2] + trace.stalls[3]).toBeGreaterThan(0);
});

test("the watch thread samples a busy stall every 30 ms, running on a core inside debugStall", async () => {
  const before = (await hush.state()).trace.fired;
  const stall = await stalled(200, "busy");
  expect(stall.samples.length).toBeGreaterThanOrEqual(4);
  expect(stall.samples.length).toBeLessThanOrEqual(stall.ms / 30 + 1);
  for (const sample of stall.samples) {
    expect(sample.state).toBe("running");
    expect(sample.frames.length).toBeGreaterThan(2);
  }
  // A busy Mac takes the core away in some samples, so the best one tells this stall from a wait.
  expect(Math.max(...stall.samples.map((s: any) => s.cpu))).toBeGreaterThan(0.5);
  expect(stall.samples.some((s: any) => s.frames.some((f: string) => /^Hush static Tracer\.debugStall\(ms:wait:\) \+ \d+$/.test(f)))).toBe(true);
  expect(stall.samples.every((s: any, i: number) => s.after >= 30 * (i + 1))).toBe(true);
  expect((await hush.state()).trace.fired).toBeGreaterThan(before);
});

test("a stall that waits is sampled waiting and off the core", async () => {
  const stall = await stalled(200, "wait");
  expect(stall.samples.length).toBeGreaterThanOrEqual(4);
  for (const sample of stall.samples) {
    expect(sample.state).toBe("waiting");
    expect(sample.cpu).toBeLessThan(0.2);
  }
});

test("a block while AppKit handles an event is a stall while handling an event", async () => {
  const stall = await stalled(200, "event");
  expect(stall.phase).toBe("events");
});

test("a block in a view's layout is a stall while drawing", async () => {
  const stall = await stalled(200, "draw");
  expect(stall.ms).toBeLessThan(2000);
  expect(stall.phase).toBe("drawing");
});

test("a stall of 100 ms or more writes one hush.log line naming where it held", async () => {
  await hush.call("debug.stall", { ms: 150, how: "busy" });
  await hush.call("debug.trace", { window: 1 });
  const lines = hush.log().split("\n").filter(l => l.includes("stall: the main thread held"));
  expect(lines.some(l => /held 1[5-9]\d ms in static Tracer\.debugStall\(ms:wait:\)$/.test(l))).toBe(true);
  expect(lines.some(l => / while drawing$/.test(l))).toBe(true);
});

const stallsOfASleepIn = async (mode: string, ms: number) => {
  const began = performance.now();
  await hush.call("debug.stall", { ms, how: "loop", mode }, 30000);
  const { report } = await hush.call("debug.trace", { window: (performance.now() - began) / 1000 });
  return report.entries.filter((e: any) => e.kind === "stall" && e.samples.some((s: any) => s.frames.some((f: string) => f.includes("debugLoop"))));
};

test("a stall right after one of 650 ms is sampled from its start like any other", async () => {
  await hush.call("debug.stall", { ms: 650, how: "busy" });
  const stall = await stalled(200, "busy");
  expect(stall.ms).toBeLessThan(600);
  expect(stall.samples.length).toBeGreaterThanOrEqual(4);
  expect(stall.samples[0].after).toBeLessThan(90);
});

test("a busy block that ends in a sleep in a run loop mode nobody watched is one closed stall as long as the block", async () => {
  await hush.call("debug.stall", { ms: 1500, how: "loop", mode: "hush.debug.after", busy: 300 }, 20000);
  const { report } = await hush.call("debug.trace", { window: 5 });
  const busy = (e: any) => e.kind === "stall" && e.samples.some((s: any) => s.frames.some((f: string) => f.includes("debugStall(ms:wait:)")));
  const stall = report.entries.filter(busy).at(-1);
  expect(stall.open).toBeUndefined();
  expect(stall.phase).toBeDefined();
  expect(stall.ms).toBeGreaterThanOrEqual(200);
  expect(stall.ms).toBeLessThan(1000);
  expect(stall.samples.length).toBeGreaterThanOrEqual(4);
});

test("a sleep in a run loop mode nobody watched is no stall, and from then on the watch covers that mode", async () => {
  expect(await stallsOfASleepIn("hush.debug.first", 700)).toEqual([]);
  const covers = () => hush.log().split("\n").filter(line => line.includes("stall watch: now watches run loop mode hush.debug.first")).length;
  expect(covers()).toBe(1);
  expect(await stallsOfASleepIn("hush.debug.first", 700)).toEqual([]);
  expect(covers()).toBe(1);
});

test("a 3.5 s sleep in a run loop mode nobody watched saves no hang report, and the watch thread parks for the rest of it", async () => {
  const hangs = (s: any) => s.trace.reports.filter((name: string) => name.endsWith("-hang.json")).length;
  const before = await hush.state();
  expect(await stallsOfASleepIn("hush.debug.long", 3500)).toEqual([]);
  const after = await hush.state();
  expect(hangs(after)).toBe(hangs(before));
  expect(after.trace.fired - before.trace.fired).toBeLessThan(15);
});
