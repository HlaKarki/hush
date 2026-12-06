import { afterAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, repo } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S54 Chats outlive Hush: every Ask Claude chat lands in chats.json within half a second of a change, and a launch brings
// each back with its turns, its tab, its model pick, its unread dot and its recording. A chat that was running reads Stopped,
// and Try Again or a follow-up resumes claude's session. Each tab's panel comes back open where the user left it open, with the
// question typed there and not sent. A killed Hush keeps what it saved, a new chat never takes an old chat's number, and
// a file Hush can't read moves aside to chats.broken.json. A fake claude stands in.
const fixtures = serveFixtures();
const fake = join(repo, "verify/.build/fake-claude");
mkdirSync(join(repo, "verify/.build"), { recursive: true });
writeFileSync(fake, `#!/bin/sh\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
chmodSync(fake, 0o755);
const args = ["--hush-claude", fake, "--hush-url", fixtures.url("/hello")];
let hush: Hush;

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const run = (s: any, name: string) => s.runs.find((r: any) => r.name === name);
const agentRow = (s: any, name: string) => s.answerCard.historyMenu?.groups.flatMap((g: any) => g.rows).find((r: any) => r.name === name);
const launched = (n: number) => JSON.parse(readFileSync(join(hush.dir, "ask", String(n), "argv.json"), "utf8")).argv as string[];
// The fake writes its arguments once it starts, after Hush already shows the turn running.
async function resumed(n: number) {
  const args = () => existsSync(join(hush.dir, "ask", String(n), "argv.json")) ? launched(n) : [];
  for (let i = 0; i < 100 && !args().includes("--resume"); i++) await Bun.sleep(50);
  return args()[args().indexOf("--resume") + 1];
}
const tabID = (s: any, title: string) => s.tabs.general.open.find((t: any) => t.title === title).id;
// A tab's row takes its page's title a main-queue turn after the page does, so a step waits for the row too.
const shows = (s: any, title: string) => s.page?.title === title && s.tabs.general.open.some((t: any) => t.title === title);
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

async function openPanel() {
  await hush.key("e", "cmd");
  return hush.waitFor("the panel open", s => s.answerCard.open && s.answerCard.shown && s.answerCard.inField);
}

// The plus button's bar lists this Space's other tabs most recent first, and Return adds the first.
async function addChip(s: any, count: number) {
  await hush.click(...center(s.answerCard.add));
  await hush.waitFor("the Add Tab to Chat bar", s => s.commandBar.shown && s.commandBar.placeholder === "Add Tab to Chat" && s.commandBar.rows.length > 0);
  await hush.key("return");
  return hush.waitFor(`${count} chips`, s => !s.commandBar.shown && s.answerCard.chips.length === count);
}

async function askInPanel(question: string, name: string, state: string) {
  await openPanel();
  await hush.type(question);
  await hush.key("return");
  return hush.waitFor(`${name} ${state}`, s => run(s, name)?.state === state && run(s, name).session != null);
}

async function showTab(s: any, id: string) {
  await hush.click(...center(row(s, id).frame));
  return hush.waitFor("the tab shown", s => s.tabs.general.active === id);
}

test("a quit, a kill and an unreadable file each leave Ask Claude chats as the contract says", async () => {
  hush = await Hush.launch("chats", { cdp: false, args });
  await hush.waitFor("the start tab", s => shows(s, "Hello"));
  writeFileSync(join(hush.dir, "claude-settings.json"), JSON.stringify({ model: "claude-test-model" }));
  const file = join(hush.dir, "chats.json");

  // Tab Hello: a finished chat with Sonnet picked for its next turns.
  let s = await askInPanel("say The page says hello", "ask:1", "done");
  const hello = tabID(s, "Hello");
  await hush.menu(...center(s.answerCard.model.frame), "Sonnet");
  await hush.waitFor("the Sonnet pick", s => s.answerCard.model?.title === "Sonnet");
  const first = run(await hush.state(), "ask:1");

  // Tab Second: a chat that records a frame mid-turn and finishes while its panel is closed, so it comes back unread.
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("the second tab", s => shows(s, "Second") && !s.answerCard.open);
  const second = tabID(s, "Second");
  await askInPanel("say Looked⏸ around", "ask:2", "running");
  const shot = readFileSync(await hush.capture("chats-shot")).toString("base64");
  await hush.call("run.step", { run: "ask:2", step: { tool: "execute", args: { task: "lent-1" }, to: fixtures.url("/second") }, title: "Second", shot });
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open);
  writeFileSync(join(hush.dir, "ask/2/go"), "");
  s = await hush.waitFor("ask:2 done", s => run(s, "ask:2")?.state === "done");
  expect(run(s, "ask:2").frames).toEqual([expect.objectContaining({ title: "Second", shot: "0.jpg" })]);
  const script = run(s, "ask:2").script;
  expect(script).not.toBeNull();

  // Tab Third: a chat still running when Hush quits.
  await hush.newTab(fixtures.url("/third"));
  s = await hush.waitFor("the third tab", s => shows(s, "Third") && !s.answerCard.open);
  const third = tabID(s, "Third");
  s = await askInPanel("say Thinking⏸ more", "ask:3", "running");
  const held = run(s, "ask:3");
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open);

  // Tab Find: no chat yet, with a tab added for its first question and its panel left open.
  await hush.newTab(fixtures.url("/find"));
  s = await hush.waitFor("the find tab", s => shows(s, "Find") && !s.answerCard.open);
  const find = tabID(s, "Find");
  s = await openPanel();
  s = await addChip(s, 2);
  expect(s.answerCard.chips.map((c: any) => c.tab)).toEqual([find, third]);

  // Back on Hello the panel opens again, since the user left it open there, and keeps a question the user typed and didn't send.
  s = await showTab(s, hello);
  s = await hush.waitFor("Hello's panel", s => s.answerCard.open && s.answerCard.run === "ask:1");
  // A finished chat takes a tab for its next question.
  s = await addChip(s, 2);
  expect(s.answerCard.chips.map((c: any) => c.tab)).toEqual([hello, find]);
  await hush.click(...center(s.answerCard.field));
  await hush.type("say The footer is plain");
  await hush.waitFor("the question typed", s => s.answerCard.text === "say The footer is plain");
  // A crash loses at most half a second, so the file holds the typed question by now.
  await Bun.sleep(700);
  const saved = JSON.parse(readFileSync(file, "utf8"));
  expect(saved).toMatchObject({ version: 1, last: 3, tabs: { [hello]: 1, [second]: 2, [third]: 3 }, panels: { [hello]: "say The footer is plain" } });
  expect(saved.chats[0].tabs).toEqual([{ tab: find, title: "Find", site: "127.0.0.1" }]);
  expect(saved.panelTabs).toEqual({ [find]: [{ tab: third, title: "Third", site: "127.0.0.1" }] });
  expect(saved.chats.map((c: any) => [c.number, c.run.state, c.unread])).toEqual([[1, "done", false], [2, "done", true], [3, "running", false]]);
  // A half-written message stays out of the file.
  expect(Object.keys(saved.chats[2].run)).not.toContain("draft");
  expect(Object.keys(saved.chats[2].run)).not.toContain("live");

  let quit = await hush.quit();
  expectQuit(quit);
  expect(alive(held.pid)).toBe(false);
  expect(JSON.parse(readFileSync(file, "utf8")).chats[2].run.state).toBe("stopped");

  // The next launch shows Hello with its panel open on its chat and the unsent question, and every chat in the dropdown.
  hush = await Hush.launch("chats", { cdp: false, args, dir: hush.dir });
  s = await hush.waitFor("Hello's panel again", s => s.page?.title === "Hello" && s.answerCard.open && s.answerCard.run === "ask:1"
    && s.answerCard.text === "say The footer is plain");
  expect(s.answerCard.turns).toEqual([expect.objectContaining({ question: "say The page says hello", state: "done", answer: "The page says hello" })]);
  expect(s.answerCard.chips.map((c: any) => [c.tab, c.title, c.removable])).toEqual([[hello, "Hello", false], [find, "Find", true]]);
  expect(s.answerCard.model.title).toBe("Sonnet");
  s = await hush.chatList();
  expect(s.answerCard.historyMenu.groups.map((g: any) => [g.title, g.rows.map((r: any) => [r.name, r.mark, r.spins])])).toEqual([
    ["Today", [["ask:3", null, false], ["ask:2", "unread", false], ["ask:1", "check", false]]]]);
  expect(run(s, "ask:1")).toMatchObject({ session: first.session, origin: { tab: hello }, originOpen: true });
  expect(run(s, "ask:3")).toMatchObject({ state: "stopped", session: held.session, pid: null, origin: { tab: third } });
  // Run as Script and Repeat stay on the row, since the chat keeps the script it saved.
  expect(run(s, "ask:2")).toMatchObject({ script, origin: { tab: second } });
  // An unread answer shows on its row and no longer on the toolbar's button.
  expect(s.toolbar.ask.dot).toBeNull();
  await hush.capture("chats-back");

  // Pin moves a chat under Pinned whatever the day, and Unpin puts it back among the day's chats.
  await hush.chatMenu("ask:2", "Pin");
  s = await hush.waitFor("ask:2 under Pinned", s => s.answerCard.historyMenu?.groups[0]?.title === "Pinned");
  expect(s.answerCard.historyMenu.groups.map((g: any) => [g.title, g.rows.map((r: any) => r.name)])).toEqual([
    ["Pinned", ["ask:2"]], ["Today", ["ask:3", "ask:1"]]]);
  await hush.hover(...center(s.answerCard.historyMenu.search.frame));
  s = await hush.waitFor("the ⋯ gone from ask:2", s => agentRow(s, "ask:2")?.more == null);
  await hush.capture("chats-pinned");
  expect(JSON.parse(readFileSync(file, "utf8")).chats.find((c: any) => c.number === 2).pinned).toBe(true);
  await hush.chatMenu("ask:2", "Unpin");
  s = await hush.waitFor("ask:2 back under Today", s => s.answerCard.historyMenu?.groups[0]?.title === "Today");
  expect(s.answerCard.historyMenu.groups.map((g: any) => [g.title, g.rows.map((r: any) => r.name)])).toEqual([
    ["Today", ["ask:3", "ask:2", "ask:1"]]]);

  // Rename names the chat in its header, its row and its banners, and the file keeps it.
  await hush.chatMenu("ask:1", "Rename…");
  s = await hush.waitFor("the rename ask", s => s.ask?.title === "Rename Chat" && s.ask.text === "say The page says hello");
  await hush.capture("chats-rename");
  await hush.type("My chat");
  await hush.key("return");
  s = await hush.waitFor("the chat renamed", s => s.answerCard.titleButton.text === "My chat");
  expect(agentRow(s, "ask:1")?.title).toBe("My chat");
  expect(JSON.parse(readFileSync(file, "utf8")).chats.find((c: any) => c.number === 1).title).toBe("My chat");
  await hush.capture("chats-renamed");
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);

  // The follow-up resumes claude's session on the model picked before the quit. A launch focuses the page, as a tab switch does.
  await hush.click(...center(s.answerCard.field));
  await hush.waitFor("the field focused", s => s.answerCard.inField);
  await hush.key("return");
  s = await hush.waitFor("the follow-up's answer", s => run(s, "ask:1")?.turns === 2 && run(s, "ask:1").state === "done");
  expect(await resumed(1)).toBe(first.session);
  expect(launched(1)).toContain("sonnet");
  expect(s.answerCard.turns.map((t: any) => t.answer)).toEqual(["The page says hello", "The footer is plain"]);
  expect(s.answerCard.titleButton.text).toBe("My chat");

  // The unread chat's row shows its tab and chat, and its recording still has the frame's picture.
  await hush.click(...center((await hush.chatRow("ask:2")).frame));
  s = await hush.waitFor("ask:2 beside Second", s => s.tabs.general.active === second && s.answerCard.run === "ask:2"
    && run(s, "ask:2").unread === false);
  await hush.key("e", "cmd", "opt");
  s = await hush.waitFor("the recording", s => s.recording?.run === "ask:2");
  expect(s.recording).toMatchObject({ count: 1, label: "Working in 127.0.0.1", dots: null, picture: { none: false } });
  expect(s.recording.picture.size.w).toBe(800);
  await hush.capture("chats-recording");
  await hush.key("escape");

  // Try Again on the stopped chat, from its row menu, resumes its session in its own tab, and its row spins while it runs.
  await hush.chatMenu("ask:3", "Try Again");
  s = await hush.waitFor("ask:3 running while ask:2 shows", s => run(s, "ask:3")?.state === "running" && s.answerCard.run === "ask:2");
  s = await hush.chatList();
  expect(agentRow(s, "ask:3")).toMatchObject({ mark: "running", spins: true });
  await hush.hover(...center(s.answerCard.historyMenu.search.frame));
  s = await hush.waitFor("the ⋯ gone from ask:3", s => agentRow(s, "ask:3")?.more == null);
  await hush.capture("chats-running-row");
  expect(await resumed(3)).toBe(held.session);
  // The row turns to its unread answer while the dropdown stays open, and the search keeps the keys.
  writeFileSync(join(hush.dir, "ask/3/go"), "");
  s = await hush.waitFor("ask:3 done under the open dropdown", s => run(s, "ask:3")?.state === "done"
    && agentRow(s, "ask:3")?.mark === "unread" && s.answerCard.historyMenu?.search.focused === true);
  expect(agentRow(s, "ask:3")).toMatchObject({ spins: false });
  await hush.click(...center(agentRow(s, "ask:3").frame));
  s = await hush.waitFor("ask:3 beside Third", s => s.tabs.general.active === third && s.answerCard.run === "ask:3"
    && s.answerCard.historyMenu === null);
  expect(run(s, "ask:3").answer).toBe("Thinking more");

  // The tab with no chat still holds the tab added for its first question, with its panel open as the user left it.
  s = await showTab(s, find);
  // Third can still be loading after the relaunch with its address as its title, so the check waits for the chip to follow the title.
  s = await hush.waitFor("Find's panel", s => s.answerCard.open && s.answerCard.tab === find
    && s.answerCard.chips.map((c: any) => c.title).join() === "Find,Third");
  expect(s.answerCard).toMatchObject({ run: null, placeholder: "Ask about these tabs" });
  expect(s.answerCard.chips.map((c: any) => [c.tab, c.title, c.removable])).toEqual([[find, "Find", false], [third, "Third", true]]);

  // A new chat takes the next number, and a killed Hush keeps it, since a turn's end writes the file at once.
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("a new Hello tab", s => s.tabs.general.open.filter((t: any) => t.title === "Hello").length === 2);
  await askInPanel("say Fourth", "ask:4", "done");
  expect(await hush.kill()).toEqual([]);
  hush = await Hush.launch("chats", { cdp: false, args, dir: hush.dir });
  s = await hush.waitFor("the chats after a kill", s => s.runs.length === 4);
  expect(s.runs.map((r: any) => [r.name, r.state, r.answer])).toEqual([
    ["ask:1", "done", "The footer is plain"], ["ask:2", "done", "Looked around"], ["ask:3", "done", "Thinking more"], ["ask:4", "done", "Fourth"]]);
  // The name the user gave ask:1 comes back after the kill, and an empty one gives back its question.
  s = await hush.chatList();
  expect(agentRow(s, "ask:1")?.title).toBe("My chat");
  await hush.chatMenu("ask:1", "Rename…");
  s = await hush.waitFor("the rename ask after the kill", s => s.ask != null && s.ask.text === "My chat");
  await hush.key("a", "cmd");
  await hush.key("delete");
  await hush.key("return");
  s = await hush.waitFor("the question back", s => agentRow(s, "ask:1")?.title === "say The page says hello");
  expect(JSON.parse(readFileSync(file, "utf8")).chats.find((c: any) => c.number === 1).title).toBeUndefined();
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);

  // A model and an effort picked where no chat exists yet go into chats.json, so a quit keeps them for the next chat.
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("a third Hello tab", s => s.tabs.general.open.filter((t: any) => t.title === "Hello").length === 3);
  s = await openPanel();
  expect(s.answerCard.run).toBeNull();
  expect(s.answerCard.model).toMatchObject({ title: "claude-test-model", effort: null });
  await hush.menu(...center(s.answerCard.model.frame), "Haiku");
  s = await hush.waitFor("the Haiku pick", s => s.answerCard.model?.title === "Haiku");
  await hush.menu(...center(s.answerCard.model.frame), "Effort > Low");
  s = await hush.waitFor("the Low pick", s => s.answerCard.model?.effort === "low");
  await Bun.sleep(700);
  expect(JSON.parse(readFileSync(file, "utf8"))).toMatchObject({ pick: "haiku", effort: "low" });
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open);
  const fresh = (await hush.state()).tabs.general.active;
  quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("chats", { cdp: false, args, dir: hush.dir });
  await hush.waitFor("the fresh tab shown", s => s.tabs.general.active === fresh && s.page?.title === "Hello" && !s.answerCard.open);
  s = await openPanel();
  expect(s.answerCard.run).toBeNull();
  expect(s.answerCard.model).toMatchObject({ title: "Haiku", effort: "low" });
  await hush.type("say Fifth");
  await hush.key("return");
  s = await hush.waitFor("ask:5 done", s => run(s, "ask:5")?.state === "done");
  const fifth = launched(5);
  expect(fifth[fifth.indexOf("--model") + 1]).toBe("haiku");
  expect(fifth[fifth.indexOf("--effort") + 1]).toBe("low");

  // A chat in Campus, which the next launch hasn't opened: its row opens it loose beside General's page, and a reply shows its own tab first.
  await hush.key("2", "ctrl");
  s = await hush.waitFor("Campus", s => s.space === "campus" && s.page?.title === "Hello" && !s.page.loading && !s.answerCard.open);
  const away = s.tabs.campus.active;
  await askInPanel("say Away", "ask:6", "done");
  const awaySession = run(await hush.state(), "ask:6").session;
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general" && s.page != null);
  quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("chats", { cdp: false, args, dir: hush.dir });
  s = await hush.waitFor("General with Campus unopened", s => s.space === "general" && s.page?.title === "Hello" && s.answerCard.run === "ask:5");
  expect(s.spaces.find((p: any) => p.id === "campus").loaded).toBe(false);
  await hush.click(...center((await hush.chatRow("ask:6")).frame));
  s = await hush.waitFor("ask:6 loose", s => s.answerCard.loose === "ask:6" && s.answerCard.run === "ask:6");
  expect(s.space).toBe("general");
  expect(s.answerCard).toMatchObject({ canSend: true, originNote: { kind: "elsewhere", button: { title: "Show Tab" } } });
  await hush.click(...center(s.answerCard.field));
  await hush.type("say Home again");
  await hush.key("return");
  s = await hush.waitFor("the reply's answer in Campus", s => s.space === "campus" && run(s, "ask:6")?.turns === 2 && run(s, "ask:6").state === "done");
  expect(run(s, "ask:6")).toMatchObject({ answer: "Home again", origin: { tab: away, space: "campus" } });
  expect(s.answerCard).toMatchObject({ run: "ask:6", loose: null, originNote: null });
  expect(s.tabs.campus.active).toBe(away);
  expect(await resumed(6)).toBe(awaySession);
  await hush.key("1", "ctrl");
  await hush.waitFor("General again", s => s.space === "general" && s.page != null);
  quit = await hush.quit();
  expectQuit(quit);

  // A file Hush can't read moves aside and the next chat still takes a number no folder holds.
  writeFileSync(file, "{\"chats\": ");
  hush = await Hush.launch("chats", { cdp: false, args, dir: hush.dir });
  s = await hush.waitFor("the start", s => s.page != null);
  expect(s.runs).toEqual([]);
  expect(readFileSync(join(hush.dir, "chats.broken.json"), "utf8")).toBe("{\"chats\": ");
  expect(hush.log()).toContain("chats.json unreadable");
  expect(existsSync(join(hush.dir, "recordings", "2"))).toBe(false);
  await askInPanel("say Fresh", "ask:7", "done");
  expect(JSON.parse(readFileSync(file, "utf8")).chats.map((c: any) => c.number)).toEqual([7]);
}, 150000);
