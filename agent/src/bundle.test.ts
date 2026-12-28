import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { bundle } from "../bundle";
import * as bun from "./edge/bun";

const dir = mkdtempSync(join(tmpdir(), "hush-bundle-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

function source(name: string, text: string): string {
  const path = join(dir, name);
  writeFileSync(path, text);
  return path;
}

const failure = (path: string) => bundle(path).then(() => "", (error: Error) => error.message);

test("a source that imports a package nobody installed or a module of bun fails with its name", async () => {
  expect(await failure(source("package.ts", `import pad from "left-pad";\nconsole.log(pad);`))).toContain(`"left-pad"`);
  expect(await failure(source("builtin.ts", `import { readFileSync } from "node:fs";\nconsole.log(readFileSync);`))).toContain("builtin.ts imports node:fs, which only bun has");
});

test("a source that calls the runtime fails with the call", async () => {
  for (const [call, text] of [["process.", "process.exit(0)"], ["Bun.", "Bun.sleep(1)"], ["import.meta", "console.log(import.meta.url)"],
    ["import(", "import(globalThis.name)"], ["require(", "globalThis.require(globalThis.name)"]] as const) {
    expect(await failure(source("call.ts", `${text};\nexport {};`))).toContain(`the bundle still holds ${call}`);
  }
});

test("a bundle runs as one plain script, gives back what its entry handed over, and names no global", async () => {
  const code = await bundle(source("start.ts", `declare let handed: unknown;\nconst twice = (n: number) => n * 2;\nhanded = { twice };`));
  const before = Object.keys(globalThis);
  expect((0, eval)(code).twice(4)).toBe(8);
  expect(Object.keys(globalThis)).toEqual(before);
});

test("the agent bundles whole over another edge, with nothing of bun's in it", async () => {
  const edge = source("edge.ts", Object.keys(bun).map(name => name === "urlMatcher"
    ? `export { urlMatcher } from "${join(import.meta.dir, "edge/playwright.ts")}";` : `export const ${name}: any = "stub ${name}";`).join("\n"));
  const code = await bundle(source("agent.ts", `import { Server } from "${join(import.meta.dir, "serve.ts")}";
import { play } from "${join(import.meta.dir, "player.ts")}";
import { Tools } from "${join(import.meta.dir, "tools.ts")}";
declare let handed: unknown;
handed = { Server, play, Tools };`), edge);
  expect(code).toContain("stub openPipe");
  expect(code).toContain("urlMatches");
});
