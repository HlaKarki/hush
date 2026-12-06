// Run from verify/ with `bun tools/launch-report.ts [runs]`, and HUSH_BUNDLE picks the build as it does for a scenario.
import { loadavg } from "node:os";
import { Hush } from "../lib/hush";

const runs = Number(process.argv[2] ?? 5);
const own = (frame: string) => frame.startsWith("Hush ");
const bare = (frame: string) => frame.replace(/ \+ \d+$/, "").replace(/^Hush /, "");

const inside = new Map<string, number>();
const leaves = new Map<string, number>();
const calls = new Map<string, number>();
let samples = 0;
const held: number[] = [];

for (let run = 0; run < runs; run++) {
  const hush = await Hush.launch("launchreport");
  await hush.waitFor("window on screen", s => s.window?.visible);
  await Bun.sleep(1000);
  const { report } = await hush.call("debug.trace", { window: 60 });
  await hush.quit();
  hush.dropProfile();

  const shown = report.entries.find((e: any) => e.kind === "log" && /^space \S+ shows /.test(e.text))?.at ?? 0;
  const stalls = report.entries.filter((e: any) => e.kind === "stall" && e.at <= shown);
  held.push(stalls.reduce((sum: number, s: any) => sum + s.ms, 0));
  console.log(`run ${run + 1}: ${stalls.map((s: any) => `${Math.round(s.ms)} ms ${s.phase ?? "open"}`).join(", ") || "no stall"} before the Space showed`);
  for (const stall of stalls) {
    for (const sample of stall.samples) {
      samples++;
      for (const name of new Set<string>(sample.frames.filter(own).map(bare))) inside.set(name, (inside.get(name) ?? 0) + 1);
      const leaf = `${sample.state}: ${bare(sample.frames[0])}`;
      leaves.set(leaf, (leaves.get(leaf) ?? 0) + 1);
      const at = sample.frames.findIndex(own);
      const call = at < 0 ? "no Hush frame" : [bare(sample.frames[at]), ...sample.frames.slice(Math.max(0, at - 4), at).reverse().map(bare)].join("  >  ");
      calls.set(call, (calls.get(call) ?? 0) + 1);
    }
  }
}

const table = (counts: Map<string, number>, rows: number) =>
  [...counts].sort((a, b) => b[1] - a[1]).slice(0, rows).map(([name, count]) => `${String(Math.round((count / samples) * 100)).padStart(4)}%  ${name}`).join("\n");

const sorted = [...held].sort((a, b) => a - b);
console.log(`\n${runs} launches at load ${loadavg()[0].toFixed(1)}: the main thread held ${Math.round(sorted[0])} to ${Math.round(sorted.at(-1)!)} ms in stalls before the Space showed, median ${Math.round(sorted[Math.floor(sorted.length / 2)])} ms, over ${samples} samples.`);
console.log(`\nShare of those samples with each Hush function on the stack (a caller counts its callees):\n${table(inside, 40)}`);
console.log(`\nShare by the innermost Hush function and the 4 calls under it:\n${table(calls, 25)}`);
console.log(`\nShare by the innermost frame:\n${table(leaves, 12)}`);
process.exit(0);
