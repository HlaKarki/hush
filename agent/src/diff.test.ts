import { expect, test } from "bun:test";
import { compareSnapshots } from "./diff";
import { clip, clipChange } from "./session";

const textOf = (change: ReturnType<typeof clipChange>) => change.kind === "none" ? "" : change.text;

const form = `- generic [ref=e1]:
  - heading "Sign in" [level=1] [ref=e2]
  - group [ref=e3]:
    - textbox "Email" [ref=e4]
    - textbox "Password" [ref=e5]
  - button "Continue" [ref=e6]
  - paragraph [ref=e7]: Need help?
  - list [ref=e20]:
    - listitem [ref=e21]: Courses
    - listitem [ref=e22]: Grades
    - listitem [ref=e23]: Calendar`;

test("the first snapshot of a page comes back in full", () => {
  expect(compareSnapshots(undefined, form)).toEqual({ kind: "full", text: form });
});

test("an unchanged page reports no change", () => {
  expect(compareSnapshots(form, form)).toEqual({ kind: "none" });
});

test("a changed field shows the old and new line under its ancestors", () => {
  const typed = form.replace(`textbox "Email" [ref=e4]`, `textbox "Email" [ref=e4]: sam@example.edu`);
  expect(compareSnapshots(form, typed)).toEqual({
    kind: "diff",
    text: [
      `  - generic [ref=e1]:`,
      `    - group [ref=e3]:`,
      `-     - textbox "Email" [ref=e4]`,
      `+     - textbox "Email" [ref=e4]: sam@example.edu`,
    ].join("\n"),
  });
});

test("an added line and a removed line in different places each sit under their ancestors", () => {
  const after = form
    .replace(`    - textbox "Email" [ref=e4]`, `    - textbox "Email" [ref=e4]\n    - alert [ref=e8]: Wrong password`)
    .replace(`\n  - paragraph [ref=e7]: Need help?`, ``);
  expect(compareSnapshots(form, after)).toEqual({
    kind: "diff",
    text: [
      `  - generic [ref=e1]:`,
      `    - group [ref=e3]:`,
      `+     - alert [ref=e8]: Wrong password`,
      `-   - paragraph [ref=e7]: Need help?`,
    ].join("\n"),
  });
});

test("focus moving from the page to a field shows each changed line once under the ancestors they share", () => {
  const before = form.replace(`- generic [ref=e1]:`, `- generic [active] [ref=e1]:`);
  const after = form.replace(`textbox "Email" [ref=e4]`, `textbox "Email" [active] [ref=e4]: sam@example.edu`);
  expect(compareSnapshots(before, after)).toEqual({
    kind: "diff",
    text: [
      `- - generic [active] [ref=e1]:`,
      `+ - generic [ref=e1]:`,
      `    - group [ref=e3]:`,
      `-     - textbox "Email" [ref=e4]`,
      `+     - textbox "Email" [active] [ref=e4]: sam@example.edu`,
    ].join("\n"),
  });
});

test("a page that changed almost everywhere comes back in full", () => {
  const other = `- generic [ref=e9]:\n  - heading "Dashboard" [level=1] [ref=e10]\n  - link "Grades" [ref=e11]`;
  expect(compareSnapshots(form, other)).toEqual({ kind: "full", text: other });
});

const rows = (from: number, count: number) => Array.from({ length: count }, (_, i) => `  - button "Row ${i}" [ref=e${from + i}]`).join("\n");

test("two small changes far apart on a long page come back as those lines alone", () => {
  const before = `- generic [active] [ref=e1]:\n${rows(10, 10_000)}\n  - button "Open" [ref=e2]`;
  const after = `- generic [ref=e1]:\n${rows(10, 10_000)}\n  - button "Closed" [ref=e2]`;
  expect(compareSnapshots(before, after)).toEqual({
    kind: "diff",
    text: [
      `- - generic [active] [ref=e1]:`,
      `+ - generic [ref=e1]:`,
      `-   - button "Open" [ref=e2]`,
      `+   - button "Closed" [ref=e2]`,
    ].join("\n"),
  });
});

test("lines added and removed deep in a long page with repeated lines leave the rest out", () => {
  const block = (name: string) => `  - group "${name}":\n${rows(name === "a" ? 10 : 9000, 5000).replace(/^/gm, "  ")}\n${"    - separator\n".repeat(50)}    - text: end ${name}`;
  const before = `- generic [ref=e1]:\n${block("a")}\n  - link "Gone" [ref=e3]\n${block("b")}`;
  const after = `- generic [ref=e1]:\n  - link "New" [ref=e4]\n${block("a")}\n${block("b").replace("    - text: end b", "    - text: the end")}`;
  expect(compareSnapshots(before, after)).toEqual({
    kind: "diff",
    text: [
      `  - generic [ref=e1]:`,
      `+   - link "New" [ref=e4]`,
      `-   - link "Gone" [ref=e3]`,
      `    - group "b":`,
      `-     - text: end b`,
      `+     - text: the end`,
    ].join("\n"),
  });
});

test("a long page whose every line changed comes back in full", () => {
  const after = `- generic [ref=e1]:\n${rows(20_000, 10_000)}`;
  expect(compareSnapshots(`- generic [ref=e1]:\n${rows(10, 10_000)}`, after)).toEqual({ kind: "full", text: after });
});

const plain = (count: number) => Array.from({ length: count }, () => `    - listitem: Free`);

test("a changed first and last row among 20,000 equal ones come back as those rows alone", () => {
  const page = (first: string, last: string) =>
    [`- list [ref=e1]:`, `    - listitem: ${first}`, ...plain(19_998), `    - listitem: ${last}`].join("\n");
  expect(compareSnapshots(page("Mon", "Sun"), page("Tue", "Sat"))).toEqual({
    kind: "diff",
    text: [
      `  - list [ref=e1]:`,
      `-     - listitem: Mon`,
      `+     - listitem: Tue`,
      `-     - listitem: Sun`,
      `+     - listitem: Sat`,
    ].join("\n"),
  });
});

test("five long runs of equal rows come back as the first and last row that changed in each", () => {
  const parts = [2, 3, 4, 5, 6];
  const page = (state: string) => [
    `- main [ref=e1]:`,
    ...parts.flatMap(part => [`  - list [ref=e${part}]:`, `    - listitem: ${state} first`, ...plain(1_898), `    - listitem: ${state} last`]),
  ].join("\n");
  expect(compareSnapshots(page("old"), page("new"))).toEqual({
    kind: "diff",
    text: [
      `  - main [ref=e1]:`,
      ...parts.flatMap(part => [
        `    - list [ref=e${part}]:`,
        `-     - listitem: old first`,
        `+     - listitem: new first`,
        `-     - listitem: old last`,
        `+     - listitem: new last`,
      ]),
    ].join("\n"),
  });
});

test("1,200 rows replaced on a long page and one line changed far above them leave the kept rows out", () => {
  const page = (title: string, from: number) => `- heading "${title}" [ref=e1]\n${rows(10, 10_000)}\n${rows(from, 1_200)}\n- text: End`;
  const marked = (mark: string, from: number) => rows(from, 1_200).replace(/^/gm, `${mark} `);
  expect(compareSnapshots(page("Inbox (1)", 20_000), page("Inbox (2)", 30_000))).toEqual({
    kind: "diff",
    text: [
      `- - heading "Inbox (1)" [ref=e1]`,
      `+ - heading "Inbox (2)" [ref=e1]`,
      marked("-", 20_000),
      marked("+", 30_000),
    ].join("\n"),
  });
});

const groups = (count: number, from: number) => Array.from({ length: count }, (_, i) => [...rows(from + i * 5, 5).split("\n"), `  - separator`]);
const groupPage = (all: string[][]) => `- list [ref=e1]:\n${rows(10, 4_000)}\n${all.flat().join("\n")}`;
const mark = (sign: string, lines: string[]) => lines.map(line => `${sign} ${line}`);

test("100 groups of new rows between equal separators leave every separator out", () => {
  const [old, now] = [groups(100, 20_000), groups(100, 30_000)];
  expect(textOf(compareSnapshots(groupPage(old), groupPage(now))).split("\n")).toEqual([
    `  - list [ref=e1]:`,
    ...old.flatMap((group, i) => [...mark("-", group.slice(0, 5)), ...mark("+", now[i]!.slice(0, 5))]),
  ]);
});

test("150 such groups are past the bound, so the stretch comes back whole, its equal separators included", () => {
  const [old, now] = [groups(150, 20_000), groups(150, 30_000)];
  const change = compareSnapshots(groupPage(old), groupPage(now));
  expect(change.kind).toBe("diff");
  expect(textOf(change).split("\n")).toEqual([
    `  - list [ref=e1]:`,
    ...mark("-", old.flat().slice(0, -1)),
    ...mark("+", now.flat().slice(0, -1)),
  ]);
});

test("where two shortest answers exist,the removed lines come before the added ones", () => {
  const page = (lines: string[]) => [`- list [ref=e1]:`, ...lines.map(name => `  - text: ${name}`), rows(10, 50)].join("\n");
  expect(textOf(compareSnapshots(page(["a", "b", "c", "a", "b", "b", "a"]), page(["c", "b", "a", "b", "a", "c"])))).toBe([
    `  - list [ref=e1]:`,
    `-   - text: a`,
    `-   - text: b`,
    `-   - text: a`,
    `+   - text: a`,
    `+   - text: c`,
  ].join("\n"));
});

const menus = Array.from({ length: 40 }, (_, i) => `    - link "Menu ${i}" [ref=e${i + 10}]`).join("\n");
const dashboard = `- generic [ref=e1]:
  - navigation [ref=e2]:
${menus}
  - generic [ref=e3]:
    - main [ref=e4]:
      - heading "Configuration" [level=1] [ref=e5]
      - switch "Crawler Hints" [ref=e6]
  - contentinfo [ref=e7]: Terms`;

test("a snapshot past the cap keeps the main landmark before the rest, and says how much of it shows", () => {
  const clipped = clipChange({ kind: "full", text: dashboard }, 400);
  expect(clipped.kind).toBe("full");
  const text = textOf(clipped);
  expect(text).toStartWith(`    - main [ref=e4]:
      - heading "Configuration" [level=1] [ref=e5]
      - switch "Crawler Hints" [ref=e6]
- generic [ref=e1]:
  - navigation [ref=e2]:
    - link "Menu 0" [ref=e10]`);
  expect(text.split("switch \"Crawler Hints\"")).toHaveLength(2);
  const shown = text.lastIndexOf("\n");
  expect(text.slice(shown)).toBe(`\n[${shown} of ${dashboard.length} characters shown, so read a part with locator.ariaSnapshot() in execute]`);
  expect(shown).toBeWithin(350, 401);
});

test("a snapshot past the cap with no main landmark, and a diff, keep the lines that fit whole", () => {
  for (const change of [{ kind: "full", text: menus }, { kind: "diff", text: dashboard }] as const) {
    const whole = change.text.slice(0, change.text.lastIndexOf("\n", 400));
    expect(textOf(clipChange(change, 400))).toStartWith(`${whole}\n[`);
  }
  expect(clipChange({ kind: "full", text: dashboard }, dashboard.length)).toEqual({ kind: "full", text: dashboard });
});

const buttons = Array.from({ length: 12 }, (_, n) => `- button "Row" [ref=k7q2e${n + 1}]`).join("\n");
const paragraph = `- main [ref=k7q2e1]:\n  - paragraph [ref=k7q2e2]: ${"word ".repeat(30)}[ref=k7q2e34]`;

test("a cut keeps a word that only looks like a ref unless it splits the word", () => {
  const text = `${"word ".repeat(20)}image12 and more`, end = text.indexOf(" and");
  expect(clip(text, end)).toBe(`${text.slice(0, end)}[9 more characters cut]`);
  expect(clip(`${"word ".repeat(20)}spaceship`, 105)).toBe(`${"word ".repeat(20)}space[4 more characters cut]`);
});

test.each([
  ["a snapshot", buttons],
  ["a snapshot with a long line", paragraph],
  ["a snapshot the code returned in an object", JSON.stringify({ buttons })],
  ["a list of refs the code returned", JSON.stringify(buttons.match(/k7q2e\d+/g))],
  ["refs on lines of a text in an object", JSON.stringify({ refs: buttons.match(/k7q2e\d+/g)!.join("\n") })],
  ["refs between tabs of a text in an object", JSON.stringify({ refs: buttons.match(/k7q2e\d+/g)!.join("\t") })],
  ["an error's text", "waiting for aria-ref=k7q2e12 ".repeat(8)],
])("a cut of %s never ends in a part of a ref", (_, text) => {
  const splits = (shown: string) => [...text.matchAll(/k7q2e\d+/g)].some(({ 0: ref, index }) => index < shown.length && shown.length < index + ref.length);
  const caps = Array.from({ length: text.length - 60 }, (_, n) => n + 60);
  const cuts = caps.flatMap(cap => [clip(text, cap), textOf(clipChange({ kind: "full", text }, cap))]);
  expect(cuts.map(cut => cut.replace(/\n?\[\d+ (more|of) [^\]]*\]$/, "")).filter(splits)).toEqual([]);
});
