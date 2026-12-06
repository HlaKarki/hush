// scripts/check runs the scenarios as two halves at once, so each half takes the files that even out the time the last check measured.
import { existsSync, readFileSync, writeFileSync } from "fs";

export type Weights = Map<string, number>;

const key = (file: string) => file.replace(/^\.\//, "");

export function readWeights(text: string): Weights {
  const weights: Weights = new Map();
  for (const line of text.split("\n")) {
    const m = line.match(/^(\d+(?:\.\d+)?) (\S+)$/);
    if (m) weights.set(m[2], Number(m[1]));
  }
  return weights;
}

export function halves(files: string[], weights: Weights): [string[], string[]] {
  const known = files.flatMap(f => weights.get(key(f)) ?? []);
  const guess = known.length ? known.reduce((a, b) => a + b, 0) / known.length : 1;
  const heaviest = files.map((f, i) => ({ f, i, w: weights.get(key(f)) ?? guess })).sort((a, b) => b.w - a.w || a.i - b.i);
  const sides: { at: number[]; total: number }[] = [{ at: [], total: 0 }, { at: [], total: 0 }];
  for (const { i, w } of heaviest) {
    const side = sides[1].total < sides[0].total ? sides[1] : sides[0];
    side.at.push(i);
    side.total += w;
  }
  const back = (at: number[]) => at.sort((a, b) => a - b).map(i => files[i]);
  return [back(sides[0].at), back(sides[1].at)];
}

// A junit suite's time runs from the file's load through its last hook, so it counts the instance's launch and quit.
export function learned(old: Weights, reports: string[], exists: (file: string) => boolean): Weights {
  const weights: Weights = new Map(old);
  for (const report of reports) {
    for (const m of report.matchAll(/<testsuite [^>]*file="([^"]+)"[^>]*time="([\d.]+)"/g)) weights.set(m[1], Number(m[2]));
  }
  return new Map([...weights].filter(([file]) => exists(file)).sort(([a], [b]) => a.localeCompare(b)));
}

if (import.meta.main) {
  const [verb, path, ...rest] = process.argv.slice(2);
  const old = existsSync(path) ? readWeights(readFileSync(path, "utf8")) : new Map();
  if (verb === "a" || verb === "b") {
    console.log(halves(rest, old)[verb === "a" ? 0 : 1].join("\n"));
  } else if (verb === "learn") {
    const weights = learned(old, rest.filter(existsSync).map(r => readFileSync(r, "utf8")), existsSync);
    writeFileSync(path, [...weights].map(([file, w]) => `${w.toFixed(1)} ${file}\n`).join(""));
  } else {
    throw new Error(`usage: halves.ts a|b <weights> <files...>, or halves.ts learn <weights> <reports...>`);
  }
}
