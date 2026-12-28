// Builds what a Hush app carries of the agent: `bun agent/bundle.ts agent|page <folder>`.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { isBuiltin } from "node:module";
import { join, relative, resolve } from "node:path";
import { matcherText } from "./src/edge/playwright";
import { pageScripts } from "./src/webkit/injected";

const root = import.meta.dir;
const runtimeCall = /\b(?:require|import)\(|\bimport\.meta\b|\bprocess\.|\bBun\./;

// One plain script with nothing of bun or node in it. The entry sets `handed`, which the script gives back when it runs,
// and `edge` is the file that stands behind `#edge`.
export async function bundle(entry: string, edge = join(root, "src/edge/host.ts")): Promise<string> {
  // Bun names a module by its path from the current folder, so two builds match only from the same one.
  process.chdir(root);
  const built = await Bun.build({
    entrypoints: [entry], format: "iife", target: "browser", banner: `(() => { "use strict"; let handed;`, footer: "return handed; })()",
    plugins: [{
      name: "agent",
      setup(build) {
        build.onResolve({ filter: /.*/ }, ({ path, importer }) => {
          if (isBuiltin(path)) throw new Error(`${relative(root, importer)} imports ${path}, which only bun has`);
          return path === "#edge" ? { path: edge } : undefined;
        });
        build.onLoad({ filter: /\/src\/edge\/playwright\.ts$/ }, () => ({ loader: "js", contents: `export function urlMatcher() {\n${matcherText()}\n}` }));
      },
    }],
  }).catch((error: Error | AggregateError) => {
    throw new Error("errors" in error ? error.errors.map(({ message }) => message).join(", ") : error.message);
  });
  const code = await built.outputs[0]!.text();
  const left = runtimeCall.exec(code);
  if (left) throw new Error(`the bundle still holds ${left[0]} in ${code.slice(code.lastIndexOf("\n", left.index) + 1, code.indexOf("\n", left.index)).trim().slice(0, 120)}`);
  return code;
}

const sha256 = (text: string) => new Bun.CryptoHasher("sha256").update(text).digest("hex");

export function pageFile(): string {
  return JSON.stringify(pageScripts());
}

export function stampFile(agent: string): string {
  return `enum AgentStamp {\n    static let agent = "${sha256(agent)}"\n    static let page = "${sha256(pageFile())}"\n}\n`;
}

async function main(kind: string | undefined, folder: string | undefined) {
  if ((kind !== "agent" && kind !== "page") || !folder) throw new Error("run it as bun agent/bundle.ts agent|page <folder>");
  if (!existsSync(join(root, "node_modules/playwright-core"))) throw new Error("agent/ has no packages, so run bun install in it");
  const into = resolve(folder);
  const files: Record<string, string> = {};
  if (kind === "page") files["agent-page.json"] = pageFile();
  else {
    const entry = join(root, "src/start.ts");
    if (!existsSync(entry)) throw new Error("agent/src/start.ts isn't written yet, so there is no agent to bundle for the app");
    files["agent.js"] = await bundle(entry);
    files["AgentStamp.swift"] = stampFile(files["agent.js"]);
  }
  mkdirSync(into, { recursive: true });
  for (const [name, text] of Object.entries(files)) {
    const path = join(into, name);
    // A file with a new date would make Xcode build again, so one that didn't change stays as it is.
    if (!existsSync(path) || readFileSync(path, "utf8") !== text) writeFileSync(path, text);
  }
}

if (import.meta.main) {
  await main(process.argv[2], process.argv[3]).catch((error: Error) => {
    console.error(`bundle.ts: ${error.message.replaceAll("\n", " ")}`);
    process.exit(1);
  });
}
