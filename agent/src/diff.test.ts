import { expect, test } from "bun:test";
import { compareSnapshots } from "./diff";
import { clipChange } from "./session";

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
  expect(text).toEndWith(`\n[400 of ${dashboard.length} characters shown, so read a part with locator.ariaSnapshot() in execute]`);
  expect(text.lastIndexOf("\n")).toBe(400);
});

test("a snapshot past the cap with no main landmark, and a diff, cut where they reach the cap", () => {
  for (const change of [{ kind: "full", text: menus }, { kind: "diff", text: dashboard }] as const) {
    expect(textOf(clipChange(change, 400))).toStartWith(`${change.text.slice(0, 400)}\n[`);
  }
  expect(clipChange({ kind: "full", text: dashboard }, dashboard.length)).toEqual({ kind: "full", text: dashboard });
});
