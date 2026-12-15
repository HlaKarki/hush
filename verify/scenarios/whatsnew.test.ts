import { afterAll, beforeAll, expect, test } from "bun:test";
import { copyFileSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";

// S62 What's New: a first launch writes every changelog line to changelog.json and shows no card. A record that lacks lines shows the
// card with their headlines, See All opens hush://changelog with the releases and records every line, and a Hush from before the record
// (spaces.json but no changelog.json) shows the newest release's lines. The Hush menu holds the item and the command bar finds it.
const changelog = readFileSync(join(dirname(import.meta.path), "../../CHANGELOG.md"), "utf8");

type Line = { release: string; group: string | null; text: string };
const lines: Line[] = [];
{
  let release = "";
  let kind = "";
  let group: string | null = null;
  for (const raw of changelog.split("\n")) {
    const line = raw.trim();
    if (line.startsWith("### ")) [kind, group] = [line.slice(4), null];
    else if (line.startsWith("## ")) [release, kind, group] = [line.slice(3), "", null];
    else if (line.startsWith("- ")) lines.push({ release, group, text: line.slice(2).trim() });
    else if (kind && line.endsWith(":")) group = line.slice(0, -1);
  }
}
const releases = [...new Set(lines.map(l => l.release))];

const headlinesOf = (unseen: Line[]) => {
  const titles: string[] = [];
  for (const l of unseen) {
    const title = l.group ?? l.text.replaceAll("`", "");
    if (!l.group || !titles.includes(title)) titles.push(title);
  }
  return { headlines: titles.slice(0, 3), more: Math.max(0, titles.length - 3) };
};

let hush: Hush;
const file = (name: string) => join(hush.dir, name);
const record = (): string[] => JSON.parse(readFileSync(file("changelog.json"), "utf8"));
const every = [...new Set(lines.map(l => l.text))].sort();

const keep = async (label: string) => {
  const path = await hush.capture(label);
  const folder = process.env.HUSH_WHATSNEW_SHOTS;
  if (folder) {
    mkdirSync(folder, { recursive: true });
    copyFileSync(path, join(folder, `${label}.png`));
  }
};

const launch = async (dir?: string) => {
  hush = await Hush.launch("whatsnew", { dir });
  await hush.call("debug.appearance", { name: "light" });
  await hush.waitFor("the window", s => s.window?.visible);
};

beforeAll(() => launch());

afterAll(async () => {
  if (hush?.alive()) expectQuit(await hush.quit());
  hush?.dropProfile();
});

test("a first launch shows no card and records every line", async () => {
  expect(lines.length).toBeGreaterThan(3);
  const s = await hush.state();
  expect(s.whatsNew).toBeNull();
  expect(record()).toEqual(every);
  expect(hush.log()).not.toContain("FAIL changelog");
});

test("a record that lacks lines shows the card with their headlines, and See All opens the page and records every line", async () => {
  expectQuit(await hush.quit());
  expect(existsSync(file("spaces.json"))).toBe(true);
  const missing = [lines[0], lines.find(l => l.group)!];
  const unseen = lines.filter(l => missing.some(m => m.text === l.text));
  writeFileSync(file("changelog.json"), JSON.stringify(every.filter(t => !unseen.some(l => l.text === t))));
  await launch(hush.dir);
  const s = await hush.waitFor("the card", s => s.whatsNew?.shown);
  expect(s.whatsNew.headlines).toEqual(headlinesOf(unseen).headlines);
  expect(s.whatsNew.more).toBe(headlinesOf(unseen).more);
  expect(s.whatsNew.closeTip).toBe("Close");
  const sidebar = s.sidebar.frame;
  expect(s.whatsNew.frame.x).toBeGreaterThanOrEqual(sidebar.x);
  expect(s.whatsNew.frame.x + s.whatsNew.frame.w).toBeLessThanOrEqual(sidebar.x + sidebar.w);
  await keep("whatsnew-card");

  const tabs = s.tabs.general.open.length;
  const see = s.whatsNew.seeAll;
  await hush.click(see.x + see.w / 2, see.y + see.h / 2);
  const after = await hush.waitFor("the changelog tab", s => s.page?.url === "hush://changelog" && s.tabs.general.open.length === tabs + 1);
  expect(after.whatsNew.shown).toBe(false);
  const page = await hush.waitForPage("the changelog page", p => p.url() === "hush://changelog");
  await page.waitForFunction(() => document.querySelector("h2") !== null);
  const text = await page.evaluate(() => ({
    title: document.querySelector("h1")!.textContent,
    releases: [...document.querySelectorAll("h2")].map(e => e.textContent),
    items: document.querySelectorAll("li").length,
  }));
  expect(text.title).toBe("What's New in Hush");
  expect(text.releases).toEqual(releases);
  expect(text.items).toBe(lines.length);
  await keep("whatsnew-page");
  await hush.waitFor("the record", () => JSON.stringify(record()) === JSON.stringify(every));
  expect(hush.log()).not.toContain("FAIL changelog");
});

test("a Hush from before the record shows the newest release's lines", async () => {
  expectQuit(await hush.quit());
  await launch(hush.dir);
  expect((await hush.state()).whatsNew).toBeNull();
  expectQuit(await hush.quit());
  rmSync(file("changelog.json"));
  await launch(hush.dir);
  const s = await hush.waitFor("the card", s => s.whatsNew?.shown);
  const newest = lines.filter(l => l.release === releases[0]);
  expect(s.whatsNew.headlines).toEqual(headlinesOf(newest).headlines);
  expect(s.whatsNew.more).toBe(headlinesOf(newest).more);
  const older = lines.filter(l => l.release !== releases[0]).map(l => l.text);
  expect(record().sort()).toEqual([...new Set(older)].sort());
});

test("the Hush menu holds What's New in Hush, and the command bar finds it by changelog and release notes", async () => {
  const menu = await hush.mainMenu("Hush");
  expect(menu.items.slice(0, 2)).toEqual(["About Hush", "What's New in Hush"]);
  for (const query of ["changelog", "release notes"]) {
    const tabs = (await hush.state()).tabs.general.open.length;
    await hush.key("t", "cmd");
    await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
    await hush.type(query);
    let s = await hush.waitFor("the item's row", s => s.commandBar.rows.some((r: any) => r.kind === "command" && r.title === "What's New in Hush"));
    for (let i = 0; i < 8 && s.commandBar.rows[s.commandBar.selected].title !== "What's New in Hush"; i++) {
      await hush.key("down");
      s = await hush.state();
    }
    await hush.key("return");
    await hush.waitFor("the changelog tab", s => !s.commandBar.shown && s.page?.url === "hush://changelog" && s.tabs.general.open.length === tabs + 1);
    await hush.key("w", "cmd");
    await hush.waitFor("the tab closed", s => s.tabs.general.open.length === tabs);
  }
});

test("Close hides the card and records every line", async () => {
  const s = await hush.state();
  expect(s.whatsNew.shown).toBe(true);
  const close = s.whatsNew.close;
  await hush.click(close.x + close.w / 2, close.y + close.h / 2);
  await hush.waitFor("the card gone", s => s.whatsNew.shown === false);
  await hush.waitFor("the record", () => JSON.stringify(record()) === JSON.stringify(every));
});
