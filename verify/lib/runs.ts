import { chmodSync, existsSync, lstatSync, mkdirSync, readdirSync, renameSync, rmSync, statSync, symlinkSync, utimesSync } from "node:fs";
import { basename, join, relative, sep } from "node:path";

export type Run = { name: string; at: number };

// A flake can take dozens of reruns to show again, so a day of runs stays to compare the passes against the failure.
export function staleRuns(runs: Run[], now: number, keep: number, current: string): string[] {
  const dayAgo = now - 24 * 3600 * 1000;
  const newestFirst = [...runs].sort((a, b) => b.at - a.at);
  return newestFirst.slice(keep).filter(run => run.at <= dayAgo && run.name !== current).map(run => run.name);
}

export function pruneRuns(root: string, runDir: string, keep: number) {
  if (!existsSync(root)) return;
  const current = relative(root, runDir).split(sep)[0];
  // A reused run folder keeps its old date, so the date moves to now or another test process could prune it.
  if (current !== "..") utimesSync(join(root, current), new Date(), new Date());
  const runs = readdirSync(root, { withFileTypes: true })
    .filter(entry => entry.isDirectory())
    .map(entry => ({ name: entry.name, at: statSync(join(root, entry.name)).mtimeMs }));
  for (const old of staleRuns(runs, Date.now(), keep, current)) removeRun(join(root, old));
}

// A scenario killed between a chmod and its undo leaves a folder nothing can empty, so every folder in the run turns writable first.
function removeRun(path: string) {
  try { return rmSync(path, { recursive: true, force: true }); } catch {}
  const open = (dir: string) => {
    chmodSync(dir, 0o755);
    for (const entry of readdirSync(dir, { withFileTypes: true })) if (entry.isDirectory()) open(join(dir, entry.name));
  };
  open(path);
  rmSync(path, { recursive: true, force: true });
}

// Spotlight indexes every profile a test writes unless a folder on its path ends in .noindex, so the run folder is a link to one and socket paths stay as short.
export function keepUnindexed(root: string) {
  const real = root + ".noindex";
  const now = lstatSync(root, { throwIfNoEntry: false });
  if (now?.isSymbolicLink()) return;
  if (now?.isDirectory()) {
    if (existsSync(real)) return;
    renameSync(root, real);
  } else mkdirSync(real, { recursive: true });
  // Another test process can make the link first, so a link that is already there is fine.
  try { symlinkSync(basename(real), root); } catch (error: any) { if (error.code !== "EEXIST") throw error; }
}
