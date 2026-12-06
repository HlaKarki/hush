import { expect, test } from "bun:test";
import { chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { keepUnindexed, pruneRuns, staleRuns } from "./runs";

const hour = 3600 * 1000;
const now = 1000 * hour;
const run = (name: string, hoursOld: number) => ({ name, at: now - hoursOld * hour });

test("a run older than a day goes, whatever its name", () => {
  const runs = [run("20261119-101500", 30), run("x1787", 26), run("c292", 2)];
  expect(staleRuns(runs, now, 0, "c292").sort()).toEqual(["20261119-101500", "x1787"]);
});

test("a run younger than a day stays", () => {
  expect(staleRuns([run("x1", 23.9), run("x2", 0.1)], now, 0, "other")).toEqual([]);
});

test("the newest runs stay even when they are old", () => {
  const runs = [run("a", 50), run("b", 40), run("c", 30), run("d", 60)];
  expect(staleRuns(runs, now, 2, "other").sort()).toEqual(["a", "d"]);
});

test("the run in use stays even when it is old", () => {
  const runs = [run("mine", 90), run("old", 80)];
  expect(staleRuns(runs, now, 0, "mine")).toEqual(["old"]);
});

const scratch = () => mkdtempSync(join(realpathSync(tmpdir()), "runs-"));

test("a checkout with no run folder gets a link to a folder Spotlight skips", () => {
  const dir = scratch();
  keepUnindexed(join(dir, "runs"));
  expect(lstatSync(join(dir, "runs")).isSymbolicLink()).toBe(true);
  expect(realpathSync(join(dir, "runs"))).toBe(join(dir, "runs.noindex"));
  rmSync(dir, { recursive: true });
});

test("a plain run folder moves behind the link with its runs, and a second call changes nothing", () => {
  const dir = scratch();
  mkdirSync(join(dir, "runs/c1"), { recursive: true });
  writeFileSync(join(dir, "runs/c1/hush.log"), "kept");
  keepUnindexed(join(dir, "runs"));
  keepUnindexed(join(dir, "runs"));
  expect(lstatSync(join(dir, "runs")).isSymbolicLink()).toBe(true);
  expect(readFileSync(join(dir, "runs/c1/hush.log"), "utf8")).toBe("kept");
  expect(existsSync(join(dir, "runs.noindex/c1/hush.log"))).toBe(true);
  rmSync(dir, { recursive: true });
});

test("a plain run folder beside a folder already named for Spotlight stays as it is", () => {
  const dir = scratch();
  mkdirSync(join(dir, "runs/c1"), { recursive: true });
  mkdirSync(join(dir, "runs.noindex"));
  keepUnindexed(join(dir, "runs"));
  expect(lstatSync(join(dir, "runs")).isDirectory()).toBe(true);
  rmSync(dir, { recursive: true });
});

test("a stale run that a killed scenario left read-only still goes, and the run in use stays", () => {
  const dir = scratch();
  const locked = join(dir, "old/hush/Engine");
  mkdirSync(join(locked, "User Data"), { recursive: true });
  writeFileSync(join(locked, "User Data/kept"), "");
  chmodSync(locked, 0o555);
  mkdirSync(join(dir, "mine"));
  const twoDaysAgo = new Date(Date.now() - 48 * hour);
  utimesSync(join(dir, "old"), twoDaysAgo, twoDaysAgo);
  utimesSync(join(dir, "mine"), twoDaysAgo, twoDaysAgo);
  pruneRuns(dir, join(dir, "mine/sub"), 0);
  expect([existsSync(join(dir, "old")), existsSync(join(dir, "mine"))]).toEqual([false, true]);
  rmSync(dir, { recursive: true });
});
