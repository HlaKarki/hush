import { readFileSync } from "node:fs";
import { join } from "node:path";

const bundle = () => readFileSync(join(import.meta.dir, "../../node_modules/playwright-core/lib/coreBundle.js"), "utf8");

// Playwright keeps the script it injects into a page as one string literal.
export function pageSource(): string {
  const text = bundle();
  const start = text.indexOf("source3 = '");
  if (start < 0) throw new Error("playwright-core's coreBundle.js has no injected script source, so the WebKit driver can't load");
  const open = start + "source3 = ".length;
  let end = open + 1;
  for (; end < text.length; end++) {
    if (text[end] === "\\") { end++; continue; }
    if (text[end] === "'") break;
  }
  return new Function(`return ${text.slice(open, end + 1)}`)();
}

// The body of a function that returns Playwright's urlMatches. The matcher names helpers from other parts of the bundle, so the first line stands in for them.
export function matcherSource(): string {
  const text = bundle();
  const mark = "\n// packages/isomorphic/urlMatch.ts\n";
  const start = text.indexOf(mark);
  const end = text.indexOf("\n// packages/", start + mark.length);
  if (start < 0 || end < 0) throw new Error("playwright-core's coreBundle.js has no URL matcher where Hush reads it, so no URL pattern can match");
  return `const isString = value => typeof value === "string" || value instanceof String, init_stringUtils = () => {}, __esm = files => Object.values(files)[0];
${text.slice(start, end)}
init_urlMatch();
return urlMatches;`;
}
