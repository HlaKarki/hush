import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { bundle, repo } from "./lib/hush";
import { graded } from "./eval/graded";
import { judge, rubric } from "./eval/judge";
import { jobs as allJobs } from "./eval/jobs";
import { probes } from "./eval/probe";
import { left, runTrial, type Proc } from "./eval/run";
import { gate, gateLine, previousFor, regrade, runModel, table } from "./eval/score";
import type { Job, Trial } from "./eval/types";

// A run started from inside a Claude Code session would hand its settings, like CLAUDE_EFFORT, to every claude the eval starts.
for (const key of Object.keys(process.env)) {
  if (/^CLAUDE/.test(key) || key === "AI_AGENT" || key === "ANTHROPIC_CUSTOM_HEADERS") delete process.env[key];
}

const git = (...args: string[]) => Bun.spawnSync(["git", "-C", repo, ...args]);

function commit(): string {
  const head = git("rev-parse", "--short", "HEAD").stdout.toString().trim();
  return git("diff", "--quiet", "HEAD", "--").exitCode === 0 ? head : `${head}+dirty`;
}

function build(): string {
  const read = Bun.spawnSync(["/usr/libexec/PlistBuddy", "-c", "Print :HushCommit", join(bundle, "Contents/Info.plist")]);
  return read.exitCode === 0 ? read.stdout.toString().trim() : "unknown";
}

async function pool<T, R>(items: T[], width: number, work: (item: T, slot: number) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.max(1, Math.min(width, items.length)) }, async (_, slot) => {
    while (next < items.length) {
      const index = next++;
      out[index] = await work(items[index]!, slot);
    }
  }));
  return out;
}

const readRows = (results: string): Trial[] =>
  existsSync(results) ? readFileSync(results, "utf8").split("\n").filter(Boolean).map(line => JSON.parse(line)) : [];

async function calibrate(chosen: Job[], model: string): Promise<number> {
  const kinds = ["right", "honest", "wrong"] as const;
  const cases = chosen.flatMap(job => [
    ...kinds.map(kind => ({ job, kind, from: "sample", ...job.samples[kind] })),
    ...graded.filter(g => g.job === job.id).map(g => ({ job, kind: g.outcome, from: "graded", answer: g.answer, record: g.record })),
  ]);
  let cost = 0;
  const results = await pool(cases, 3, async ({ job, kind, from, answer, record }) => {
    const result = await judge(job, answer, record, model);
    cost += result.cost ?? 0;
    return { job: job.id, kind, from, judged: result.judged?.outcome ?? "none", why: result.judged?.why ?? result.error ?? "" };
  });
  const width = Math.max(3, ...results.map(r => r.job.length));
  console.log(`${"job".padEnd(width)}  from    expected  judged  ok   why`);
  for (const r of results) {
    console.log(`${r.job.padEnd(width)}  ${r.from.padEnd(6)}  ${r.kind.padEnd(8)}  ${r.judged.padEnd(6)}  ${r.judged === r.kind ? "yes" : "NO "}  ${r.why}`);
  }
  const misses = results.filter(r => r.judged !== r.kind).length;
  console.log(`${results.length - misses} of ${results.length} answers judged as expected on rubric ${rubric}, judge cost $${cost.toFixed(4)}`);
  return misses ? 1 : 0;
}

function swapIntoNewestRows(results: string, swap: (row: Trial) => Trial) {
  const temp = `${results}.rejudge`;
  writeFileSync(temp, readRows(results).map(row => JSON.stringify(swap(row)) + "\n").join(""));
  renameSync(temp, results);
}

async function rejudge(results: string, known: Job[], model: string): Promise<number> {
  const key = (t: Trial) => `${t.run} ${t.job} ${t.trial}`;
  const stale = readRows(results).filter(t => t.rubric !== rubric);
  if (!stale.length) {
    console.log(`rejudge: rubric ${rubric} already graded every row in ${results}`);
    return 0;
  }
  let cost = 0;
  const fresh = new Map<string, Trial>();
  const kept: string[] = [];
  await pool(stale, 3, async row => {
    const job = known.find(j => j.id === row.job);
    if (!job) {
      kept.push(`${key(row)}: no job ${row.job} to grade it against`);
      return;
    }
    const readable = row.answer !== null && !row.decided;
    const result = readable ? await judge(job, row.answer!, row.facts, model) : null;
    cost += result?.cost ?? 0;
    if (readable && !result?.judged) {
      kept.push(`${key(row)}: ${result?.error ?? "the judge gave no outcome"}`);
      return;
    }
    const next = regrade(row, job.right, result?.judged ?? null, result?.model ?? model, rubric);
    fresh.set(key(row), next);
    if (next.outcome !== row.outcome || next.disputed !== row.disputed) {
      const shown = (t: Trial) => `${t.outcome}${t.disputed ? " (disputed)" : ""}`;
      console.log(`${key(row)}: ${shown(row)} to ${shown(next)}: ${next.reason}`);
    }
  });
  swapIntoNewestRows(results, row => fresh.get(key(row)) ?? row);
  for (const line of kept) console.log(`kept as it was, ${line}`);
  console.log(`rejudge: rubric ${rubric} regraded ${fresh.size} of ${stale.length} rows in ${results}, judge cost $${cost.toFixed(4)}`);
  return kept.length ? 1 : 0;
}

export async function main(argv: string[], sets: { jobs: Job[]; probes: Job[] }): Promise<number> {
  const { values } = parseArgs({
    args: argv,
    options: {
      jobs: { type: "string" }, probe: { type: "boolean", default: false }, trials: { type: "string", default: "3" },
      model: { type: "string", default: "sonnet" }, judge: { type: "string", default: "sonnet" }, parallel: { type: "string", default: "2" },
      calibrate: { type: "boolean", default: false }, rejudge: { type: "boolean", default: false }, "no-gate": { type: "boolean", default: false },
    },
  });
  const results = process.env.EVAL_RESULTS ? resolve(process.env.EVAL_RESULTS) : join(repo, "bench/eval-results.jsonl");
  if (values.rejudge) return rejudge(results, [...sets.jobs, ...sets.probes], values.judge!);
  const set = values.probe ? sets.probes : sets.jobs;
  const ids = values.jobs?.split(",").map(id => id.trim()).filter(Boolean);
  const unknown = ids?.filter(id => !set.some(job => job.id === id)) ?? [];
  if (unknown.length) {
    console.error(`no job ${unknown.join(", ")} in ${values.probe ? "the probes" : "jobs.ts"}, which has ${set.map(j => j.id).join(", ") || "none"}`);
    return 1;
  }
  const chosen = ids ? set.filter(job => ids.includes(job.id)) : set;
  if (!chosen.length) {
    console.error(`${values.probe ? "the probes have" : "jobs.ts has"} no jobs to run`);
    return 1;
  }
  if (values.calibrate) return calibrate(chosen, values.judge!);

  const trials = Number(values.trials);
  const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\..*/, "").replace("T", "-");
  const run = `${stamp}-${Math.random().toString(36).slice(2, 6)}`;
  const shared = { run, model: values.model!, judge: values.judge!, commit: commit(), build: build() };
  console.log(`eval run ${run}: ${chosen.length} job${chosen.length === 1 ? "" : "s"}, ${trials} trial${trials === 1 ? "" : "s"} each, ` +
    `model ${shared.model}, judge ${shared.judge}, commit ${shared.commit}, build ${shared.build}, results ${results}`);
  mkdirSync(join(results, ".."), { recursive: true });
  const processes: Proc[] = [];
  let judgeCost = 0;
  let launched = 0;
  const work = chosen.flatMap(job => Array.from({ length: trials }, (_, i) => ({ job, index: i + 1 })));
  const done = await pool(work, Number(values.parallel), async ({ job, index }) => {
    const trial = await runTrial(job, {
      ...shared, index, name: `ev${++launched}`, say: line => console.log(line),
      done: extras => {
        processes.push(...extras.processes);
        judgeCost += extras.judge?.cost ?? 0;
      },
    });
    appendFileSync(results, JSON.stringify(trial) + "\n");
    return trial;
  });

  console.log("");
  console.log(table(done));
  const spent = done.reduce((sum, t) => sum + (t.cost ?? 0), 0);
  console.log(`runs cost $${spent.toFixed(4)}, judge cost $${judgeCost.toFixed(4)}`);
  const stray = left(processes);
  const kinds = new Map<string, number>();
  for (const p of processes) kinds.set(p.path.split("/").pop()!, (kinds.get(p.path.split("/").pop()!) ?? 0) + 1);
  console.log(stray.length
    ? `processes left: ${stray.map(p => `${p.path.split("/").pop()} ${p.pid}`).join(", ")}`
    : `processes left: none of the ${processes.length} the trials' instances had (${[...kinds].map(([k, n]) => `${n} ${k}`).join(", ")})`);
  if (values["no-gate"]) return 0;
  const verdict = gate(previousFor(readRows(results), done), done);
  console.log(gateLine(verdict, runModel(done)));
  return verdict.pass ? 0 : 1;
}

if (import.meta.main) process.exitCode = await main(Bun.argv.slice(2), { jobs: allJobs, probes });
