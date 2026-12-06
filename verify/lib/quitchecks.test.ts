import { expect, test } from "bun:test";
import { byHand, fix } from "./quitchecks";

const old = `import { Hush, webkit } from "../lib/hush";
afterAll(async () => {
  const quit = await hush.quit();
  expect(quit.exit).toBe(0);
  expect(quit.crashes).toEqual([]);
  expect(quit.failLines).toEqual([]);
  expect(quit.frontmostWasHush).toBe(false);
  hush.dropProfile();
});`;

test("each way a scenario reads a quit's fields counts, and a process exit or an expectQuit call doesn't", () => {
  expect(byHand(old).map(f => f.line)).toEqual([4, 5, 6, 7]);
  expect(byHand(`expect((await hush.quit()).failLines).toEqual([]);`)).toHaveLength(1);
  expect(byHand(`expect(await dst.quit()).toMatchObject({ exit: 0, crashes: [], failLines: [], frontmostWasHush: false });`)).toHaveLength(1);
  expect(byHand(`const fails = (quit: QuitResult) => quit.failLines.map(line => line);`)).toHaveLength(1);
  expect(byHand(`process.exit(0);\n// quit.failLines holds the log's FAIL lines\nexpectQuit(quit, {\n  failLines: [expect.stringContaining("a (paren")],\n});`)).toEqual([]);
});

test("the plain checks move to one expectQuit call, which the import then names", () => {
  expect(fix(old)).toBe(`import { Hush, expectQuit, webkit } from "../lib/hush";
afterAll(async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});`);
  expect(fix(`import { Hush } from "../lib/hush";\n  expect(quit.exit).toBe(2);\n  expect(elapsed).toBeLessThan(5);\n  expect(quit.failLines).toEqual([]);`))
    .toBe(`import { Hush, expectQuit } from "../lib/hush";\n  expectQuit(quit, { exit: 2 });\n  expect(elapsed).toBeLessThan(5);`);
  // A check for a FAIL line the test expects is the test's own, so it stays for a hand edit.
  const expected = `  expect(quit.exit).toBe(0);\n  expect(quit.failLines).toHaveLength(1);`;
  expect(byHand(fix(expected))).toHaveLength(2);
  const tails = `  expect(quit.exit).toBe(0);\n  expect(fails(quit)).toEqual(["FAIL x"]);`;
  expect(fix(tails)).toBe(tails);
  const apart = `  expect(quit.exit).toBe(2);\n  a();\n  b();\n  c();\n  d();\n  expect(quit.failLines).toEqual([]);\n}\nexpect(quit.crashes).toEqual([]);`;
  expect(fix(apart)).toBe(`  expectQuit(quit, { exit: 2 });\n  a();\n  b();\n  c();\n  d();\n}\nexpectQuit(quit);`);
});
