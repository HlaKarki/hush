import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { UrlMatcher } from "./edge";

export type { UrlMatcher } from "./edge";
export type Bundle = { text: string; version: string };

export function installedBundle(): Bundle {
  const folder = join(import.meta.dir, "../../node_modules/playwright-core");
  return {
    text: readFileSync(join(folder, "lib/coreBundle.js"), "utf8"),
    version: JSON.parse(readFileSync(join(folder, "package.json"), "utf8")).version,
  };
}

// Playwright keeps the script it injects into a page as a string that one generated file sets.
export function pageSource(bundle = installedBundle()): string {
  return cut<string>(bundle, "the script Hush runs in every page", "packages/playwright-core/src/generated/injectedScriptSource.ts", "", part => {
    const names = [...part.matchAll(/^var (source\d*);$/gm)].map(found => found[1]!);
    if (names.length !== 1) throw new Error(`it has ${names.length} source variables`);
    return names[0]!;
  }, source => {
    if (typeof source !== "string" || !source.includes("InjectedScript: () => InjectedScript")) throw new Error("its source has no InjectedScript");
    if (!source.includes("const result = (_b = (_a = this._lastAriaSnapshotForQuery) == null ? void 0 : _a.elements) == null ? void 0 : _b.get(selector);")) throw new Error("its source looks a ref up another way");
  }).value;
}

// The matcher names helpers from other files of the bundle, so these stand in for them.
const helpers = `const isString = value => typeof value === "string" || value instanceof String, init_stringUtils = () => {};`;

// Each pattern takes another way through the matcher, so a helper the cut leaves out fails here before any page needs it.
const probes = () => [
  "http://a/b", "**/b.{js,css}", "/b?c=*", "{http,https}://a/\\*", "about:blank", /b/, (url: URL) => url.pathname === "/b", new URLPattern({ pathname: "/b" }),
];

export const urlMatcher = (bundle = installedBundle()): UrlMatcher => cutMatcher(bundle).value;

// The body of a function that returns the matcher, for the bundled agent, which has none of Playwright's files.
export const matcherText = (): string => cutMatcher(installedBundle()).text;

function cutMatcher(bundle: Bundle) {
  return cut<UrlMatcher>(bundle, "its URL matcher", "packages/isomorphic/urlMatch.ts", helpers, () => "urlMatches", matcher => {
    if (typeof matcher !== "function") throw new Error("urlMatches is not a function");
    for (const match of probes()) {
      for (const url of ["http://a/b", "not a url"]) {
        if (typeof matcher(undefined, url, match) !== "boolean") throw new Error(`urlMatches gives no answer for ${match}`);
      }
    }
  });
}

// Runs one file's part of the bundle, since loading all of it takes far longer. `check` throws unless the value that `name` picks from the part is right.
function cut<T>({ text, version }: Bundle, what: string, file: string, standIns: string, name: (part: string) => string,
                check: (value: unknown) => void): { text: string; value: T } {
  try {
    const parts = text.split(`\n// ${file}\n`);
    if (parts.length !== 2) throw new Error(`it has ${parts.length - 1} parts named ${file}`);
    const end = parts[1]!.indexOf("\n// packages/");
    if (end < 0) throw new Error(`nothing marks the end of ${file}`);
    const part = parts[1]!.slice(0, end);
    const init = `init_${file.slice(file.lastIndexOf("/") + 1, -".ts".length)}`;
    const body = `const __esm = files => Object.values(files)[0];\n${standIns}\n${part}\n${init}();\nreturn ${name(part)};`;
    const value = new Function(body)();
    check(value);
    return { text: body, value };
  } catch (error) {
    throw new Error(`playwright-core ${version} doesn't hold ${what} the way Hush reads it: ${(error as Error).message}`, { cause: error });
  }
}
