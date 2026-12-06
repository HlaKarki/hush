import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// A quit checked field by field stops at its first failing field, so scripts/check fails on a scenario that skips expectQuit, and --fix moves the plain checks.

const quitField = /(?<!process)\.(exit|crashes|failLines|frontmostWasHush)\b|\b(failLines|frontmostWasHush)\s*:/;

// A string can hold a paren, so the scan skips strings while it finds where an expectQuit call ends.
function blankCalls(source: string, name: string): string {
  let out = "";
  let i = 0;
  for (let at = source.indexOf(`${name}(`, i); at >= 0; at = source.indexOf(`${name}(`, i)) {
    out += source.slice(i, at);
    let depth = 0;
    let j = at + name.length;
    for (; j < source.length; j++) {
      const c = source[j];
      if (c === '"' || c === "'" || c === "`") {
        for (j++; j < source.length && source[j] !== c; j++) if (source[j] === "\\") j++;
      } else if (c === "(") depth++;
      else if (c === ")" && --depth === 0) break;
    }
    out += source.slice(at, j + 1).replace(/[^\n]/g, " ");
    i = j + 1;
  }
  return out + source.slice(i);
}

export function byHand(source: string): { line: number; text: string }[] {
  const lines = source.split("\n");
  return blankCalls(source, "expectQuit").split("\n").flatMap((line, index) =>
    !line.trim().startsWith("//") && quitField.test(line) ? [{ line: index + 1, text: lines[index].trim() }] : []);
}

const plain: Record<string, RegExp> = { crashes: /^toEqual\(\[\]\)$/, failLines: /^toEqual\(\[\]\)$/, frontmostWasHush: /^toBe\(false\)$/, exit: /^toBe\((\d+)\)$/ };
const call = (subject: string, exit: string) => `expectQuit(${subject}${exit === "0" ? "" : `, { exit: ${exit} }`});`;

export function fix(source: string): string {
  const lines = source.split("\n");
  const gone = new Set<number>();
  const field = /^(\s*)expect\((\w+)\.(exit|crashes|failLines|frontmostWasHush)\)\.(.*);$/;
  for (let i = 0; i < lines.length; i++) {
    const first = lines[i].match(field);
    if (!first || gone.has(i)) continue;
    const [, indent, subject] = first;
    // One quit's checks run to the end of their block, and a new assignment starts the next quit's.
    const group = [i];
    let end = i + 1;
    for (; end < lines.length; end++) {
      if (lines[end].trim() && lines[end].search(/\S/) < indent.length) break;
      if (new RegExp(`\\b${subject}\\s*=[^=]`).test(lines[end])) break;
      const next = lines[end].match(field);
      if (next && next[1] === indent && next[2] === subject) group.push(end);
    }
    const checks = group.map(k => lines[k].match(field)!);
    if (!checks.every(([, , , name, matcher]) => plain[name].test(matcher))) continue;
    // A FAIL line the test expects is read nearby through another call, so that quit stays for a hand edit.
    const near = lines.slice(i, Math.min(group.at(-1)! + 3, end)).filter((_, k) => !group.includes(i + k));
    if (near.some(line => quitField.test(line) || new RegExp(`\\(${subject}\\)`).test(line))) continue;
    const exit = checks.find(c => c[3] === "exit")?.[4].match(plain.exit)![1] ?? "0";
    lines[i] = `${indent}${call(subject, exit)}`;
    for (const k of group.slice(1)) gone.add(k);
  }
  const fixed = lines.filter((_, k) => !gone.has(k)).map(line => line
    .replace(/expect\(\((await [\w.]+\.quit\(\))\)\.(exit\)\.toBe\(0\)|crashes\)\.toEqual\(\[\]\)|failLines\)\.toEqual\(\[\]\));$/, (_, subject) => call(subject, "0"))
    .replace(/expect\((.+?)\)\.toMatchObject\(\{ exit: (\d+), crashes: \[\], failLines: \[\], frontmostWasHush: false \}\);$/, (_, subject, exit) => call(subject, exit))
    .replace(/expect\(\[(\w+)\.exit, \1\.crashes, \1\.failLines\]\)\.toEqual\(\[0, \[\], \[\]\]\);$/, (_, subject) => call(subject, "0")));
  const text = fixed.join("\n");
  if (text === source) return text;
  return text.replace(/^import \{ ([^}]*) \} from "\.\.\/lib\/hush";$/m, (whole, names: string) => {
    const list = names.split(", ");
    if (list.includes("expectQuit")) return whole;
    list.splice(list.indexOf("Hush") + 1, 0, "expectQuit");
    return `import { ${list.join(", ")} } from "../lib/hush";`;
  });
}

if (import.meta.main) {
  const dir = join(import.meta.dir, "../scenarios");
  const files = readdirSync(dir).filter(name => name.endsWith(".ts")).sort();
  if (process.argv.includes("--fix")) {
    for (const name of files) {
      const path = join(dir, name);
      const source = readFileSync(path, "utf8");
      const fixed = fix(source);
      if (fixed !== source) writeFileSync(path, fixed);
    }
  }
  const found = files.flatMap(name => byHand(readFileSync(join(dir, name), "utf8")).map(f => `scenarios/${name}:${f.line}: ${f.text}`));
  for (const line of found) console.log(line);
  console.log(found.length ? `${found.length} quit checks by hand, move them to expectQuit` : `no quit checked by hand in ${files.length} files`);
  process.exit(found.length ? 1 : 0);
}
