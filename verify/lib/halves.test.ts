import { expect, test } from "bun:test";
import { halves, learned, readWeights } from "./halves";

const files = ["./scenarios/a.test.ts", "./scenarios/b.test.ts", "./scenarios/c.test.ts", "./scenarios/d.test.ts", "./scenarios/e.test.ts"];

test("with nothing learned the halves alternate", () => {
  expect(halves(files, new Map())).toEqual([
    ["./scenarios/a.test.ts", "./scenarios/c.test.ts", "./scenarios/e.test.ts"],
    ["./scenarios/b.test.ts", "./scenarios/d.test.ts"],
  ]);
});

test("the two heaviest files land in different halves", () => {
  const weights = readWeights("90 scenarios/a.test.ts\n80 scenarios/c.test.ts\n10 scenarios/b.test.ts\n10 scenarios/d.test.ts\n10 scenarios/e.test.ts\n");
  expect(halves(files, weights)).toEqual([
    ["./scenarios/a.test.ts", "./scenarios/d.test.ts"],
    ["./scenarios/b.test.ts", "./scenarios/c.test.ts", "./scenarios/e.test.ts"],
  ]);
});

test("a file with no time yet weighs the mean of the others", () => {
  const weights = readWeights("60 scenarios/a.test.ts\n20 scenarios/b.test.ts\n");
  expect(halves(files.slice(0, 3), weights)).toEqual([["./scenarios/a.test.ts"], ["./scenarios/b.test.ts", "./scenarios/c.test.ts"]]);
});

test("a report's suite times replace the old ones, and a file that's gone drops out", () => {
  const report = `<testsuites><testsuite name="scenarios/a.test.ts" file="scenarios/a.test.ts" tests="3" time="41.5" hostname="x"></testsuite></testsuites>`;
  const weights = learned(readWeights("12 scenarios/a.test.ts\n30 scenarios/b.test.ts\n9 scenarios/gone.test.ts\n"), [report], f => f !== "scenarios/gone.test.ts");
  expect([...weights]).toEqual([["scenarios/a.test.ts", 41.5], ["scenarios/b.test.ts", 30]]);
});
