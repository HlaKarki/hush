import { afterAll, expect, test } from "bun:test";
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { Hush, expectQuit, repo } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S39 archive: an open tab the user hasn't shown for --hush-archive-after seconds moves to History > Archived Tabs with its page
// gone, while the shown tab and a pinned tab stay. Cmd+T finds it, Return brings it back after the open tabs, and a relaunch keeps the archive and its icons.
// Shift+Fn+Delete on its row forgets it, and the quit saves the emptied archive. A chat whose tab archived offers Reopen, which brings the tab back.
const fixtures = serveFixtures();
const args = ["--hush-url", fixtures.url("/hello"), "--hush-archive-after", "3"];
let hush: Hush;
let dir: string;
let lateHidden = 0;

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) await hush.quit();
  hush?.dropProfile();
});

async function quitClean() {
  const quit = await hush.quit();
  expectQuit(quit);
}

const general = (s: any) => s.tabs.general;
const titles = (tabs: any[]) => tabs.map(t => t.title);

test("a hidden open tab archives with its page gone, while the shown tab and a pinned tab stay", async () => {
  hush = await Hush.launch("archive", { args });
  dir = hush.dir;
  await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading);
  await hush.newTab(fixtures.url("/third"));
  await hush.waitFor("Third", s => s.page?.title === "Third" && !s.page.loading);
  await hush.key("d", "cmd", "shift");
  await hush.waitFor("Third pinned", s => general(s).pinned.length === 1);
  // Late has an icon, so the archived tab test 3 relaunches with shows whether its icon comes back.
  await hush.newTab(fixtures.url("/late"));
  let s = await hush.waitFor("Late", s => s.page?.title === "Late title" && !s.page.loading);
  const late = general(s).active;

  s = await hush.waitFor("Hello archived", s => titles(general(s).archived).includes("Hello"));
  expect(titles(general(s).open)).toEqual(["Late title"]);
  expect(titles(general(s).pinned)).toEqual(["Third"]);
  expect(general(s).active).toBe(late);
  expect(general(s).archived[0].loaded).toBe(false);
});

test("Cmd+T finds the archived tab, and Return brings it back after the open tabs", async () => {
  let s = await hush.state();
  const hello = general(s).archived[0].id;
  // The bar opened by a click has to fill History itself, and Cmd+V's refill must keep the items it listed.
  await hush.call("debug.clipboard", { text: "hello" });
  await hush.click(...center(s.sidebar.newTab));
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.key("v", "cmd");
  s = await hush.waitFor("the archived tab's row",
    s => s.commandBar.text === "hello" && s.commandBar.rows.some((r: any) => r.detail === "Archived Tabs"));
  const at = s.commandBar.rows.findIndex((r: any) => r.detail === "Archived Tabs");
  expect(s.commandBar.rows[at]).toMatchObject({ kind: "command", title: "Hello" });
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
  // The row takes the title a moment after the page has it, so the wait covers both.
  s = await hush.waitFor("Hello back after Late", s => !s.commandBar.shown && general(s).active === hello && s.page?.title === "Hello"
    && general(s).open.at(-1)?.title === "Hello");
  lateHidden = Date.now();
  expect(titles(general(s).open)).toEqual(["Late title", "Hello"]);
  expect(general(s).open[1].id).toBe(hello);
  expect(general(s).archived).toEqual([]);
});

test("a tab archives only once it has gone unshown for the wait, and a relaunch keeps the archive and its icon", async () => {
  let s = await hush.waitFor("Late archived once hidden", s => titles(general(s).archived).includes("Late title"));
  // Late's clock starts when it stops showing, so the archive can't come sooner than the 3 s wait after that.
  expect(Date.now() - lateHidden).toBeGreaterThan(2000);
  expect(general(s).archived[0].icon).toBe(true);
  await quitClean();
  const saved = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  expect(titles(saved.spaces.general.archived)).toEqual(["Late title"]);
  expect(saved.archiveAfter).toBeUndefined();

  hush = await Hush.launch("archive", { dir, args });
  // The page's title can arrive before the tab list's, so wait for both.
  s = await hush.waitFor("General back", s => s.page?.title === "Hello" && general(s)?.archived.length === 1 && general(s).open[0]?.title === "Hello");
  expect(titles(general(s).archived)).toEqual(["Late title"]);
  expect(titles(general(s).open)).toEqual(["Hello"]);
  await hush.waitFor("the archived tab's icon", s => general(s).archived[0].icon === true);
  await quitClean();
});

test("Never from Tabs > Archive Tabs After stops the archive, and the pick outlasts a quit", async () => {
  hush = await Hush.launch("archive", { dir, args });
  let s = await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading);
  expect(s.archiveAfter).toBe(3);
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type("never");
  s = await hush.waitFor("the Never row", s => s.commandBar.rows.some((r: any) => r.detail === "Archive Tabs After"));
  const at = s.commandBar.rows.findIndex((r: any) => r.detail === "Archive Tabs After");
  expect(s.commandBar.rows[at]).toMatchObject({ kind: "command", title: "Never" });
  for (let i = 0; i < at; i++) await hush.key("down");
  await hush.key("return");
  await hush.waitFor("Never picked", s => !s.commandBar.shown && s.archiveAfter === 0);

  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second" && !s.page.loading);
  // The flag's 3 s would have archived Hello by now.
  await Bun.sleep(4000);
  s = await hush.state();
  expect(titles(general(s).open)).toEqual(["Hello", "Second"]);
  expect(titles(general(s).archived)).toEqual(["Late title"]);

  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("late");
  s = await hush.waitFor("the archived Late row", s => s.commandBar.rows.some((r: any) => r.detail === "Archived Tabs"));
  const late = s.commandBar.rows.findIndex((r: any) => r.detail === "Archived Tabs");
  expect(s.commandBar.rows[late]).toMatchObject({ kind: "command", title: "Late title", deletable: true });
  for (let i = 0; i < late; i++) await hush.key("down");
  await hush.key("forwarddelete", "shift");
  s = await hush.waitFor("the archive empty", s =>
    general(s).archived.length === 0 && !s.commandBar.rows.some((r: any) => r.detail === "Archived Tabs"));
  expect(s.commandBar.text).toBe("late");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.commandBar.shown);
  await quitClean();
  const saved = JSON.parse(readFileSync(join(dir, "tabs.json"), "utf8"));
  expect(saved.archiveAfter).toBe(0);
  expect(saved.spaces.general.archived).toEqual([]);

  hush = await Hush.launch("archive", { dir });
  s = await hush.waitFor("General back", s => general(s)?.open.length === 2);
  expect(s.archiveAfter).toBe(0);
  await quitClean();
});

test("Reopen on a chat whose tab archived brings the tab back with its chat", async () => {
  const fake = join(repo, "verify/.build/fake-claude");
  mkdirSync(dirname(fake), { recursive: true });
  writeFileSync(fake, `#!/bin/sh\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
  chmodSync(fake, 0o755);
  hush.dropProfile();
  hush = await Hush.launch("archivechat", { cdp: false, args: [...args, "--hush-claude", fake] });
  let s = await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading);
  const asked = general(s).active;
  await hush.key("e", "cmd");
  s = await hush.waitFor("the panel", s => s.answerCard.open && s.answerCard.shown);
  await hush.click(...center(s.answerCard.field));
  await hush.type("say Asked in Hello");
  await hush.key("return");
  s = await hush.waitFor("the answer", s => s.answerCard.turns[0]?.state === "done" && s.lends.length === 0);
  const chat = s.answerCard.run;
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("Hello archived", s => s.page?.title === "Second" && general(s).archived.some((t: any) => t.id === asked));
  expect(s.runs.find((r: any) => r.name === chat)).toMatchObject({ originOpen: false, origin: { tab: asked } });

  await hush.key("e", "cmd");
  await hush.waitFor("the panel beside Second", s => s.answerCard.open && s.answerCard.shown);
  await hush.click(...center((await hush.chatRow(chat)).frame));
  s = await hush.waitFor("the chat without its tab", s => s.answerCard.run === chat && s.answerCard.loose === chat);
  expect(s.answerCard.originNote).toMatchObject({ kind: "closed", button: { title: "Reopen" } });
  await hush.click(...center(s.answerCard.originNote.button.frame));
  s = await hush.waitFor("Hello back with its chat", s => s.page?.title === "Hello" && general(s).active === asked
    && s.answerCard.run === chat && s.answerCard.loose === null && s.answerCard.originNote === null);
  expect(general(s).open.at(-1).id).toBe(asked);
  expect(general(s).archived.map((t: any) => t.id)).not.toContain(asked);
  await quitClean();
});
