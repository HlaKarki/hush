import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { Hush, expectQuit, macprobe, repo, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center, row } from "../lib/sidebar";

// S49 Ask Claude: Cmd+E or the toolbar's button opens a panel beside the page, and a question typed there or in the
// command bar runs claude -p with only the hush tools and the shown tab lent to that chat. Its row in the panel's Chats list
// and the panel follow the run to an answer, a stop or a failure. The panel shows the shown tab's chat, or an empty state on
// a tab with none, and a row opens its chat beside the tab it was asked on. A row never switches Space: a chat whose tab
// sits in another Space opens loose beside the shown page with a Show Tab note, and one whose tab closed opens loose with a
// note that a reply goes to the shown page, with Reopen while the tab can come back. That reply lends the shown tab and
// takes the whole chat over to it. The list puts running chats first, newest first, and its Clear drops the finished
// ones. The header shows the row's state with Copy, Stop, New Chat and close, and a follow-up resumes the session on that
// tab, its answer showing as claude writes it, with the panel following the end only while the user reads there.
// A chat acts in the tab it was asked from: a glow and a pill show from its first act, the user's click on the outlined control
// is the OK, and any other click or key of theirs waits for the pill's Take over. The chat's next step then waits for Hand back,
// and the pill's Stop stops the chat. The pill keeps off the outlined control. A fake claude stands in.
const fixtures = serveFixtures();
const fake = join(repo, "verify/.build/fake-claude");
mkdirSync(join(repo, "verify/.build"), { recursive: true });
// Hush runs claude by path, so a wrapper hands the fake to this bun and leaves the environment Hush gave it in the chat's folder.
writeFileSync(fake, `#!/bin/sh\n/usr/bin/env > env.txt\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
chmodSync(fake, 0o755);
// Bun runs the file BUN_OPTIONS names before its script, so the marker shows up if Hush hands its own environment to a run.
const preload = join(runDir, "preload.js"), preloadMarker = join(runDir, "preload-ran");
const planted = { BUN_OPTIONS: `--preload ${preload}` };
// This name moves every temp folder macOS answers with into a folder of its value.
const moved = { DIRHELPER_USER_DIR_SUFFIX: "revprobe" };
const temp = Bun.spawnSync(["getconf", "DARWIN_USER_TEMP_DIR"]).stdout.toString().trim();
// macOS makes a missing one and locks it against removal, so the plain ones made here come first and go at the end.
const movedFolders = ["0", "C", "T"].map(kind => mkdirSync(join(temp, "..", kind, moved.DIRHELPER_USER_DIR_SUFFIX), { recursive: true })).filter(made => made !== undefined);
let hush: Hush;

beforeAll(async () => {
  writeFileSync(preload, `require("node:fs").writeFileSync(${JSON.stringify(preloadMarker)}, "");\n`);
  // A bun that stops reading the variable would pass the marker check for nothing, so this proves the trick still works.
  Bun.spawnSync([process.execPath, "-e", "0"], { env: planted });
  expect(existsSync(preloadMarker)).toBe(true);
  rmSync(preloadMarker);
  hush = await Hush.launch("ask", { cdp: false, env: { ...planted, ...moved }, args: ["--hush-claude", fake, "--hush-url", fixtures.url("/hello"), "--host-resolver-rules=MAP wrap.test 127.0.0.1, MAP pay.test 127.0.0.1"] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
  writeFileSync(join(hush.dir, "claude-settings.json"), JSON.stringify({ model: "claude-test-model" }));
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  for (const folder of movedFolders) rmSync(folder, { recursive: true });
  expectQuit(quit);
  hush.dropProfile();
});

const bar = (s: any) => s.commandBar;
// Up from the first row wraps to the ask row, which sits last.
const askRow = async () => {
  await hush.key("up");
  await hush.waitFor("the ask row selected", s => bar(s).rows.at(-1)?.kind === "ask" && bar(s).rows.at(-1).fill === "selected");
  await hush.key("return");
};
const run = (s: any, name: string) => s.runs.find((r: any) => r.name === name);
// The rows live in the title's dropdown, so a check on one opens it first.
const agent = (s: any, name: string) => s.answerCard.historyMenu?.groups.flatMap((g: any) => g.rows).find((a: any) => a.name === name);
const names = (s: any) => (s.answerCard.historyMenu?.groups ?? []).flatMap((g: any) => g.rows).map((a: any) => a.name);
const launched = (n: number) => JSON.parse(readFileSync(join(hush.dir, "ask", String(n), "argv.json"), "utf8"));
// The page a lend last handed over, from the lend's own log.
const lentURL = (name: string) => readFileSync(join(hush.dir, "tasks", name, "log.jsonl"), "utf8").trim().split("\n")
  .map(line => JSON.parse(line)).filter(entry => entry.event === "lent").at(-1)?.url;
const switchTab = async () => {
  await hush.key("tab", "ctrl");
  await hush.flags();
};
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

async function ask(job: string) {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => bar(s).shown && bar(s).inField && bar(s).text === "");
  await hush.type(job);
  return hush.waitFor("the Ask row", s => bar(s).rows.at(-1)?.title === job);
}

// Cmd+E closes the panel wherever the focus is.
async function closePanel() {
  await hush.key("e", "cmd");
  return hush.waitFor("the panel closed", s => !s.answerCard.open && !s.answerCard.shown);
}

async function openPanel() {
  await hush.key("e", "cmd");
  return hush.waitFor("the panel open", s => s.answerCard.open && s.answerCard.shown);
}

// A chat goes from the row menu's Delete, which closes it and the dropdown under it.
async function remove(name: string) {
  await hush.chatMenu(name, "Delete");
  return hush.waitFor("the chat gone", s => !run(s, name));
}

// The tests share one instance, so a body that fails midway drops its chats and closes the panel before the next one starts.
const tidy = (body: () => Promise<void>) => async () => {
  try {
    await body();
  } catch (error) {
    try {
      for (const { name, state } of (await hush.state()).runs) {
        if (state === "running") {
          await hush.chatMenu(name, "Stop");
          await hush.waitFor("the chat stopped", s => run(s, name)?.state === "stopped" && s.lends.length === 0);
        }
        await remove(name);
      }
      if ((await hush.state()).answerCard.open) await closePanel();
    } catch (left) {
      console.error(`the cleanup failed too: ${left}`.slice(0, 300));
    }
    throw error;
  }
};

test("Cmd+E opens a panel beside the page whose field asks Claude about the shown tab with only the hush tools and none of Hush's own environment, the answer shows in the run's row and the panel, a follow-up resumes it on the model picked in the panel and shows as Claude writes it, the panel follows the shown tab's chat, and Copy Answer and Remove work", async () => {
  const job = "say The page says hello";
  let s = await ask(job);
  const hello = s.tabs.general.open.find((t: any) => t.title === "Hello").id;
  const row = bar(s).rows.at(-1);
  // Tab completes an address or steps through the rows, so no row offers it as the way to ask.
  expect(row).toMatchObject({ kind: "ask", title: job, detail: "Ask Claude", target: { ask: job }, key: null, keyFrame: null });
  expect(bar(s).rows.filter((r: any) => r.key != null)).toHaveLength(0);
  await hush.capture("ask-row");
  await hush.key("escape");
  s = await hush.waitFor("the bar closed", s => !bar(s).shown);
  const full = s.sidebar.card;
  expect(s.toolbar.ask).toMatchObject({ label: "Ask Claude ⌘E" });
  expect(s.toolbar.ask.frame.x).toBeGreaterThan(s.toolbar.reload.frame.x);
  expect(s.toolbar.ask.frame).toMatchObject({ w: s.toolbar.reload.frame.w, h: s.toolbar.reload.frame.h });
  expect(s.toolbar.ask.words).toBeUndefined();

  // Cmd+E opens the panel on the shown tab, which has no chat yet, and the page card makes room for it.
  // The panel comes in from the right while the card's edge moves with it, so the clock is held half-way through the show.
  const docks = (s: any) => s.motion.filter((m: any) => m.view === "panelDock")
    .map((m: any) => [m.kind, Math.round(m.duration * 1000) / 1000, Math.round((m.offset ?? -1) * 1000) / 1000, m.reduced]);
  await hush.call("debug.motion", { clear: true, freeze: true });
  await hush.key("e", "cmd");
  await hush.call("debug.motion", { advance: 0.1 });
  s = await hush.state();
  expect(s.answerCard.dock).toBeCloseTo(0.7713, 3);
  expect(s.answerCard).toMatchObject({ open: true, shown: true, frame: { w: 360 } });
  expect(s.answerCard.frost).toMatchObject({ shown: true, tint: s.tint });
  // The scroll fades sit on the glass, so they take the wash and leave no neutral band.
  expect(s.answerCard.fadeColor).toBe(s.answerCard.frost.wash);
  expect(s.sidebar.card).toMatchObject({ x: full.x, w: full.w - 284 });
  expect(s.answerCard.frame.x).toBe(s.sidebar.card.x + s.sidebar.card.w + 8);
  await hush.capture("ask-panel-arriving");
  // A second press sends it back from where it shows with its chat still in it, and a third brings it in again.
  await hush.key("e", "cmd");
  s = await hush.state();
  expect(s.answerCard).toMatchObject({ open: false, shown: true, empty: { heading: "Ask about this page" } });
  await hush.key("e", "cmd");
  s = await hush.state();
  expect(docks(s)).toEqual([["show", 0.2, 0, false], ["hide", 0.116, 0.771, false], ["show", 0.046, 0.771, false]]);
  await hush.call("debug.motion", { freeze: false });
  s = await hush.waitFor("the panel in place", s => s.answerCard.open && s.answerCard.dock === null && s.sidebar.card.w === full.w - 368);
  s = await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.empty != null && s.answerCard.inField);
  expect(s.answerCard).toMatchObject({ shown: true, run: null, tab: hello, status: "New chat", placeholder: "Ask about this page",
    empty: { heading: "Ask about this page",
             line: "Claude reads the tab beside you, and can act in it when you ask." },
    canSend: true, newChat: null, needsYou: null, turns: [] });
  expect(s.answerCard.titleButton.text).toBe("New chat");
  expect(s.answerCard.titleButton.dot).toBeNull();
  expect(s.answerCard.titleButton.frame.w).toBeGreaterThan(60);
  // The title text and the empty state's heading and line share the panel's 24 pt content edge.
  expect(s.answerCard.titleButton.textFrame.x).toBe(s.answerCard.panel.x + 24);
  expect(s.answerCard.empty.headingFrame.x).toBe(s.answerCard.panel.x + 24);
  expect(s.answerCard.empty.lineFrame.x).toBe(s.answerCard.panel.x + 24);
  // The model menu lists the models and then the effort levels, and shows the account's model alone until an effort is picked.
  expect(s.answerCard.model).toMatchObject({ title: "claude-test-model", effort: null,
    items: ["claude-test-model", "Fable", "Opus", "Sonnet", "Haiku", "", "Effort"],
    efforts: ["Default", "Low", "Medium", "High", "XHigh", "Max"] });
  expect(s.answerCard.model.frame.y).toBeGreaterThan(s.answerCard.field.y);
  expect(s.answerCard.model.frame.x + s.answerCard.model.frame.w).toBeLessThanOrEqual(s.answerCard.send.frame.x);
  expect(s.answerCard.send).toMatchObject({ stop: false, enabled: false });
  expect(s.answerCard.close).not.toBeNull();
  const panelFrame = s.answerCard.frame, card = s.sidebar.card;
  expect(panelFrame).toMatchObject({ w: 360, y: card.y, h: card.h, x: card.x + card.w + 8 });
  expect(panelFrame.x + panelFrame.w).toBe(full.x + full.w);
  expect(card).toMatchObject({ x: full.x, w: full.w - 368 });
  // The panel slides in with its contents, so nothing fades on top of the slide, and the user's close slides it out in less time.
  const enters = (s: any) => s.motion.filter((m: any) => m.view === "answerCard" && m.kind === "enter");
  expect(enters(s)).toEqual([]);
  await hush.capture("ask-panel-empty");
  await hush.type(job);
  await hush.key("return");
  // The run lent the shown tab and gives it back once it ends.
  s = await hush.waitFor("the answer", s => run(s, "ask:1")?.state === "done" && s.lends.length === 0);
  expect(run(s, "ask:1")).toMatchObject({ job, answer: "The page says hello", error: null, lend: "lent-1", tasks: [] });
  expect(run(s, "ask:1")).toMatchObject({ detail: "The page says hello", unread: false });
  // A test Hush is never the active app, so the answer posts a banner even with its chat in view, and a chat in view leaves no dot.
  expect(s.notifications).toEqual([{ run: "ask:1", title: "Claude answered", subtitle: job, body: "The page says hello" }]);
  expect(s.toolbar.ask).toMatchObject({ label: "Ask Claude ⌘E", spins: false, dot: null });
  // The chat's row carries the check for the shown chat, and its spinner turns to Done with no swap.
  s = await hush.chatList();
  expect(agent(s, "ask:1")).toMatchObject({ title: job, mark: "check", spins: false });
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await hush.capture("ask-done");

  const { argv, env, pid, responsible } = launched(1);
  expect(responsible).toBe(pid);
  // The run's bun ran nothing planted in Hush, and Hush named every variable it got. The wrapper's shell adds PWD, SHLVL and _.
  expect(existsSync(preloadMarker)).toBe(false);
  const given = new Map(readFileSync(join(hush.dir, "ask/1/env.txt"), "utf8").trim().split("\n")
    .map(line => [line.slice(0, line.indexOf("=")), line.slice(line.indexOf("=") + 1)] as const));
  expect([...given.keys()].filter(name => !["PWD", "SHLVL", "_"].includes(name)).sort()).toEqual(["HOME", "LOGNAME", "PATH", "SHELL", "TMPDIR", "USER"]);
  const [user, , , , , , , , home, shell] = Bun.spawnSync(["id", "-P"]).stdout.toString().trim().split(":");
  expect(["USER", "LOGNAME", "HOME", "SHELL", "TMPDIR", "PATH"].map(name => given.get(name))).toEqual([user, user, home, shell, temp, "/usr/bin:/bin:/usr/sbin:/sbin"]);
  const after = (flag: string) => argv[argv.indexOf(flag) + 1];
  expect(argv.slice(0, 4)).toEqual(["-p", "--output-format", "stream-json", "--verbose"]);
  for (const flag of ["--restricted", "--disable-slash-commands", "--strict-mcp-config", "--include-partial-messages"]) {
    expect(argv).toContain(flag);
  }
  // A follow-up resumes the session, so claude keeps the transcript on disk.
  expect(argv).not.toContain("--no-session-persistence");
  expect(after("--tools")).toBe("");
  expect(after("--setting-sources")).toBe("");
  expect(after("--allowedTools")).toBe("mcp__hush__*");
  expect(after("--model")).toBe("claude-test-model");
  // No effort was picked for the first question, so claude runs on its own.
  expect(argv).not.toContain("--effort");
  expect(after("--append-system-prompt")).toContain("task lent-1");
  expect(after("--append-system-prompt")).toContain("narrow panel beside the page");
  expect(argv.slice(-2)).toEqual(["--", job]);
  expect(JSON.parse(after("--mcp-config"))).toEqual({ mcpServers: { hush: {
    type: "stdio", command: join(homedir(), ".bun/bin/bun"), args: [join(repo, "agent/src/main.ts")],
    env: { HUSH_SOCKET: join(hush.dir, "control.sock"), HUSH_RUN: "ask:1" },
  } } });
  // A call waits as long as the user does, so Hush leaves Claude Code's own tool timeout alone.
  expect(env.MCP_TOOL_TIMEOUT).toBeNull();

  // The panel shows the chat it asked, and the field takes focus back for a follow-up once the answer lands.
  s = await hush.waitFor("the chat", s => s.answerCard.run === "ask:1" && s.answerCard.inField && s.answerCard.canSend);
  expect(s.answerCard).toMatchObject({ empty: null, tab: hello, chats: { [hello]: "ask:1" }, placeholder: "Ask a follow-up", live: null,
    status: "Done", needsYou: null,
    turns: [{ question: job, state: "done", answer: "The page says hello", error: null, steps: ["The page says hello"],
              draft: null, sources: [], failure: null }] });
  // The turn's one work line reads its own clock, and its action row names the model and when it ended.
  const first = s.answerCard.turns[0];
  expect(first.work).toMatchObject({ text: "Worked for 2s ›", open: false });
  expect(first.actions).toMatchObject({ shown: true });
  expect(first.actions.copy).not.toBeNull();
  expect(first.actions.retry).toBeNull();
  expect(first.actions.label).toStartWith("claude-test-model, ");
  expect(first.actions.label).toMatch(/\d{1,2}:\d{2}\s[AP]M$/);
  expect(s.answerCard.titleButton).toMatchObject({ text: job, dot: null });
  expect(s.answerCard.send).toMatchObject({ stop: false, enabled: false });
  expect(s.answerCard.newChat).not.toBeNull();
  await hush.hover(...center(s.answerCard.close));
  expect((await hush.state()).lit).toEqual(["Close"]);
  await hush.hover(...center(s.answerCard.newChat));
  expect((await hush.state()).lit).toEqual(["New Chat"]);
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);
  // The answer redraws in place, so nothing fades in the panel after its slide.
  expect(enters(s)).toEqual([]);
  // Copy sits in the newest turn's own row and puts that turn's answer on the pasteboard.
  await hush.click(...center(s.answerCard.turns[0].actions.copy));
  s = await hush.waitFor("the turn's Copy", s => s.clipboard === "The page says hello" && s.answerCard.turns[0].actions.copied);
  // The copy mark stays a moment, then the icon comes back for another copy.
  await Bun.sleep(1600);
  s = await hush.waitFor("the copy mark gone", s => !s.answerCard.turns[0].actions.copied);
  // Escape gives the keys back to the page and leaves the chat in view.
  await hush.key("escape");
  s = await hush.waitFor("the page focused", s => s.page?.focused && !s.answerCard.inField);
  expect(s.answerCard).toMatchObject({ open: true, shown: true, run: "ask:1" });
  // Cmd+E closes the panel, and the page card takes the room back.
  s = await closePanel();
  expect(s.sidebar.card).toEqual(full);
  // The user's close slides the panel out in less time than it came in.
  expect(docks(s).at(-1)).toEqual(["hide", 0.15, 1, false]);
  const slid = docks(s).length;
  // Reduce Motion lands the card at once and keeps only a short fade for the panel.
  await hush.call("debug.motion", { reduced: true });
  await hush.key("e", "cmd");
  s = await hush.waitFor("the panel again", s => s.answerCard.open && s.answerCard.run === "ask:1" && s.answerCard.inField);
  expect(enters(s).map((m: any) => [m.scale, m.reduced, m.duration])).toEqual([[null, true, 0.1]]);
  expect(docks(s)).toHaveLength(slid);
  await hush.call("debug.motion", { reduced: false });
  // The model menu on the composer starts on the account's model, and a pick runs the job's next turns on another.
  expect(s.answerCard.model).toMatchObject({ title: "claude-test-model", effort: null,
    items: ["claude-test-model", "Fable", "Opus", "Sonnet", "Haiku", "", "Effort"],
    efforts: ["Default", "Low", "Medium", "High", "XHigh", "Max"] });
  expect(s.answerCard.model.frame.y).toBeGreaterThan(s.answerCard.field.y);
  expect(s.answerCard.model.frame.x + s.answerCard.model.frame.w).toBeLessThanOrEqual(s.answerCard.send.frame.x);
  await hush.menu(...center(s.answerCard.model.frame), "Sonnet");
  s = await hush.waitFor("the Sonnet pick", s => s.answerCard.model?.title === "Sonnet" && s.answerCard.inField);
  // An effort pick joins the model, so the next turn's claude gets both flags and the menu names the effort after the model.
  await hush.menu(...center(s.answerCard.model.frame), "Effort > High");
  s = await hush.waitFor("the High pick", s => s.answerCard.model?.effort === "high" && s.answerCard.inField);
  expect(s.answerCard.model.title).toBe("Sonnet");
  const session = run(s, "ask:1").session;
  const second = fixtures.url("/second");
  const answer = ["## Second", `**Bold** answer, see [Second](${second})`, `- [one](${second}#one)`, "  carries on",
    `  - [nested](${second}#nested) \`code\``, `2. [two](${second}#two)`, "",
    "| Space | Tabs |", "|---|---|", "| General | **12** |", "> quoted", "```swift", "let x = 1", "```"].join("\n");
  // The fake holds its stream at the marker, so the card shows the answer half-written while claude still writes it.
  const head = answer.slice(0, answer.indexOf("  carries on"));
  const follow = `say ${(head + "\u23F8" + answer.slice(head.length)).replaceAll("\n", "\\n")}`;
  await hush.type(follow);
  // The circle arms with a question in the field, and a click on it sends the same as Return.
  s = await hush.waitFor("the armed send", s => s.answerCard.text === follow && s.answerCard.send.enabled);
  await hush.click(...center(s.answerCard.send.frame));
  s = await hush.waitFor("the half-written answer", s => s.answerCard.turns[1]?.draft === head);
  expect(s.answerCard.turns[1]).toMatchObject({ question: follow, state: "running", answer: null, steps: [] });
  // A running turn reads "Working for" and the step Claude is on now, with its older steps folded away.
  expect(s.answerCard.turns[1].work.text).toStartWith("Working for ");
  // A turn's steps stay folded away until the user opens its work line: only the answer holds "The page says hello".
  expect(s.answerCard.turns[0].work.open).toBe(false);
  expect(s.answerCard.rendered.split("\n").filter((line: string) => line === "The page says hello")).toHaveLength(1);
  // The composer's one circle reads as Stop while the turn runs, and goes back to Send once it ends.
  expect(s.answerCard).toMatchObject({ canSend: false });
  expect(s.answerCard.send).toMatchObject({ stop: true });
  expect(s.answerCard.send.enabled).toBe(false);
  // The button's bubble types while a chat runs.
  expect(s.toolbar.ask).toMatchObject({ spins: true, dot: null, label: "Ask Claude ⌘E\n1 chat running" });
  // The run reads the first line Claude is writing, since claude sends the message's text only as it ends.
  expect(run(s, "ask:1")).toMatchObject({ state: "running", detail: "Second" });
  const firstLabel = s.answerCard.turns[0].actions.label;
  expect(s.answerCard.rendered).toBe([job, "\uFFFC Worked for 2s ›", "The page says hello", `\uFFFC   ${firstLabel}`,
    follow, `\uFFFC ${s.answerCard.turns[1].work.text}`, "Second", "Bold answer, see Second", "•\tone"].join("\n"));
  await hush.capture("ask-card-half");
  writeFileSync(join(hush.dir, "ask", "1", "go"), "");
  s = await hush.waitFor("the follow-up's answer", s => s.answerCard.turns[1]?.state === "done" && s.lends.length === 0 && s.answerCard.canSend);
  expect(run(s, "ask:1")).toMatchObject({ job, answer, session, lend: "lent-1" });
  expect(s.answerCard.send).toMatchObject({ stop: false, enabled: false });
  // The run and the card show Claude's Markdown without its marks, and an item's next line keeps the item's indent.
  expect(run(s, "ask:1")).toMatchObject({ state: "done", detail: "Second" });
  expect(s.answerCard.turns).toMatchObject([
    { question: job, state: "done", answer: "The page says hello", error: null, steps: ["The page says hello"], draft: null, sources: [] },
    { question: follow, state: "done", answer, error: null, steps: ["Second"], draft: null, sources: [] },
  ]);
  expect(s.answerCard.turns.map((t: any) => t.work.text)).toEqual(["Worked for 2s ›", "Worked for 2s ›"]);
  // Only the newest ended turn shows its row, and that row names the model claude reported and when the turn ended.
  // The older turn's hidden row keeps its characters.
  const secondLabel = s.answerCard.turns[1].actions.label;
  expect(secondLabel).toStartWith("Sonnet 5.5, ");
  expect(s.answerCard.turns[0].actions).toBeNull();
  expect(s.answerCard.rendered).toBe([job, "\uFFFC Worked for 2s ›", "The page says hello", `\uFFFC   ${firstLabel}`,
    follow, "\uFFFC Worked for 2s ›", "Second", "Bold answer, see Second",
    "•\tone\u2028carries on", "•\tnested code", "2.\ttwo", "Space", "Tabs", "General", "12", "quoted", "let x = 1",
    `\uFFFC   ${secondLabel}`].join("\n"));
  await hush.capture("s2-done-folded");
  // A click on the work line opens that turn's steps, and a second click folds them.
  s = await hush.state();
  expect(s.answerCard.turns[1].work.open).toBe(false);
  await hush.click(...center(s.answerCard.turns[1].work.frame));
  s = await hush.waitFor("the newest turn's steps open", s => s.answerCard.turns[1].work.open);
  expect(s.answerCard.rendered.split("\n").filter((line: string) => line === "Second")).toHaveLength(2);
  await hush.capture("s2-done-open");
  await hush.click(...center(s.answerCard.turns[1].work.frame));
  s = await hush.waitFor("the newest turn's steps folded", s => !s.answerCard.turns[1].work.open);
  expect(s.answerCard.rendered.split("\n").filter((line: string) => line === "Second")).toHaveLength(1);
  // An older turn's row shows only while the pointer sits over that turn, so the card scrolls the turn into view first.
  for (let i = 0; i < 8 && (await hush.state()).answerCard.scroll.top > 0; i++) {
    await hush.wheel(985, 300, 0, { dy: 12 });
  }
  s = await hush.waitFor("the thread at its top", s => s.answerCard.scroll.top === 0);
  await hush.hover(...center(s.answerCard.turns[0].work.frame));
  s = await hush.waitFor("the older turn's row under the pointer", s => s.answerCard.turns[0].actions != null);
  expect(s.answerCard.turns[0].actions.copy).not.toBeNull();
  expect(s.answerCard.turns[1].actions).not.toBeNull();
  await hush.capture("s2-older-hover");
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  s = await hush.waitFor("the older row hidden again", s => s.answerCard.turns[0].actions == null);
  // A table draws as a grid as wide as its text, each cell on one line, not stretched across the card,
  // with a line under each row but the last and none between columns.
  const cells = s.answerCard.cells;
  expect(cells.map((cell: any) => cell.lines)).toEqual([["bottom"], ["bottom"], [], []]);
  expect(cells.map((cell: any) => [cell.row, cell.column])).toEqual([[0, 0], [0, 1], [1, 0], [1, 1]]);
  for (const cell of cells) expect(cell.frame.h).toBeLessThan(34);
  expect(cells[1].frame.y).toBe(cells[0].frame.y);
  expect(cells[1].frame.x).toBeGreaterThan(cells[0].frame.x);
  expect(cells[2].frame.y).toBeGreaterThan(cells[0].frame.y);
  expect(cells[3].frame.x + cells[3].frame.w - cells[2].frame.x).toBeLessThan(s.answerCard.panel.w / 2);
  // The user's questions sit in bubbles on the right, a quote gets a bar and a code block sits on a padded panel.
  const boxes = s.answerCard.boxes;
  expect(boxes.map((box: any) => box.kind)).toEqual(["question", "question", "quote", "code"]);
  const [short, long, quote, code] = boxes;
  const panel = s.answerCard.panel;
  for (const box of [quote, code]) {
    const left = box.frame.x - panel.x;
    expect(left).toBeLessThan(30);
    expect(Math.abs(left - (panel.x + panel.w - box.frame.x - box.frame.w))).toBeLessThan(2);
  }
  // A bubble hugs a short question and wraps a long one at 80% of the text's width.
  const inset = code.frame.x - panel.x;
  for (const bubble of [short, long]) expect(Math.abs(panel.x + panel.w - bubble.frame.x - bubble.frame.w - inset)).toBeLessThan(2);
  expect(short.frame.w).toBeLessThan(panel.w / 2);
  expect(short.frame.h).toBeLessThan(34);
  expect(long.frame.w).toBeGreaterThan(panel.w / 2);
  expect(long.frame.w).toBeLessThanOrEqual(code.frame.w * 0.8 + 2);
  expect(long.frame.h).toBeGreaterThan(40);
  expect(long.frame.y + long.frame.h).toBeLessThanOrEqual(cells[0].frame.y);
  expect(quote.frame.y).toBeGreaterThan(cells[2].frame.y + cells[2].frame.h);
  expect(code.frame.y).toBeGreaterThan(quote.frame.y + quote.frame.h);
  expect(code.frame.h).toBeGreaterThan(45);
  // The panel's top strip names the fence's language, and its Copy copies the code as written.
  expect(code).toMatchObject({ language: "swift", copyTitle: "Copy" });
  // The table's first column starts at the text's edge, where the code panel starts too.
  expect(Math.abs(cells[0].frame.x - code.frame.x)).toBeLessThan(1);
  // Bullets and numbers share one hang, so their text lines up, and a nested item starts under its parent's text.
  const [, one, nested, two] = s.answerCard.links.map((link: any) => link.frame.x);
  expect(Math.abs(two - one)).toBeLessThan(1);
  expect(Math.abs(nested - one - (one - cells[0].frame.x))).toBeLessThan(1);
  expect(code.copy.y).toBeGreaterThanOrEqual(code.frame.y);
  expect(code.copy.y + code.copy.h).toBeLessThanOrEqual(code.frame.y + 25);
  expect(code.frame.x + code.frame.w - (code.copy.x + code.copy.w)).toBeLessThan(12);
  // A question this long puts the code at the panel's end, under the composer.
  await hush.wheel(...center(s.answerCard.scroll.frame), 0, { dy: -12 });
  s = await hush.waitFor("the thread at its end", s => s.answerCard.scroll.atEnd);
  const copy = s.answerCard.boxes.at(-1).copy;
  await hush.hover(...center(copy));
  expect((await hush.state()).lit).toEqual(["Copy"]);
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);
  await hush.click(...center(copy));
  s = await hush.waitFor("the code's Copy", s => s.clipboard === "let x = 1" && s.answerCard.boxes.at(-1)?.copyTitle === "Copied");
  // claude finds a session by its folder, so the follow-up runs in the job's folder and resumes its session.
  const resumed = launched(1).argv;
  expect(resumed[resumed.indexOf("--resume") + 1]).toBe(session);
  expect(resumed).not.toContain("--session-id");
  expect(resumed).not.toContain("--no-session-persistence");
  expect(resumed.slice(-2)).toEqual(["--", follow]);
  expect(resumed[resumed.indexOf("--model") + 1]).toBe("sonnet");
  expect(resumed[resumed.indexOf("--effort") + 1]).toBe("high");
  expect(s.answerCard.model.title).toBe("Sonnet");
  expect(s.answerCard.model.effort).toBe("high");
  expect(s.answerCard.links.map((link: any) => link.url)).toEqual([second, `${second}#one`, `${second}#nested`, `${second}#two`]);
  // A streamed redraw never fades the panel in again.
  expect(enters(s)).toHaveLength(1);
  await hush.capture("ask-panel");
  await hush.click(...center(s.answerCard.links[0].frame));
  // The link opens in a new tab, and each tab keeps its own panel, so the new tab's starts closed.
  // WebKit reports a new tab's address before its page commits, so the checks below wait for its title too.
  s = await hush.waitFor("the link's tab", s => s.page?.url === second && s.page?.title === "Second" && !s.answerCard.open);
  expect(s.answerCard).toMatchObject({ shown: false, run: null });
  await switchTab();
  s = await hush.waitFor("Hello's chat again", s => s.page?.title === "Hello" && s.answerCard.open && s.answerCard.run === "ask:1");
  // A half typed question comes back after a trip to another tab.
  await hush.click(...center(s.answerCard.field));
  await hush.type("half typed");
  await hush.waitFor("the draft", s => s.answerCard.text === "half typed");
  await switchTab();
  await hush.waitFor("Second, still closed", s => s.page?.url === second && !s.answerCard.open);
  await switchTab();
  s = await hush.waitFor("Hello's panel as left", s => s.page?.title === "Hello" && s.answerCard.open && s.answerCard.text === "half typed");
  expect(s.answerCard.run).toBe("ask:1");
  await hush.click(...center(s.answerCard.field));
  await hush.key("a", "cmd");
  await hush.key("delete");
  await hush.waitFor("the draft cleared", s => s.answerCard.text === "");

  // A chat belongs to the tab it was asked on, so its row in another tab's panel shows that tab before the panel shows the chat.
  await switchTab();
  await hush.waitFor("Second, still closed", s => s.page?.url === second && !s.answerCard.open);
  s = await openPanel();
  expect(s.answerCard).toMatchObject({ run: null, empty: { heading: "Ask about this page" } });
  // A question half typed before any chat comes back after a trip to another tab and to another Space.
  await hush.click(...center(s.answerCard.field));
  await hush.type("before a chat");
  await hush.waitFor("the draft in the empty panel", s => s.answerCard.text === "before a chat");
  await switchTab();
  await hush.waitFor("Hello's chat with an empty field", s => s.page?.title === "Hello" && s.answerCard.run === "ask:1" && s.answerCard.text === "");
  await switchTab();
  s = await hush.waitFor("Second's panel after the tab trip", s => s.page?.url === second && s.answerCard.open && s.answerCard.run === null);
  expect(s.answerCard.text).toBe("before a chat");
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus, with no panel", s => s.space === "campus" && s.page !== null && !s.answerCard.open);
  await hush.key("1", "ctrl");
  s = await hush.waitFor("Second's panel after the Space trip", s => s.space === "general" && s.page?.url === second && s.answerCard.open);
  expect(s.answerCard).toMatchObject({ text: "before a chat", run: null, empty: { heading: "Ask about this page" } });
  await hush.click(...center(s.answerCard.field));
  await hush.key("a", "cmd");
  await hush.key("delete");
  s = await hush.waitFor("the empty panel's draft cleared", s => s.answerCard.text === "");
  expect(run(s, "ask:1")).toMatchObject({ originOpen: true,
    origin: { tab: hello, space: "general", title: "Hello", site: new URL(fixtures.url("/hello")).hostname } });
  await hush.click(...center((await hush.chatRow("ask:1")).frame));
  s = await hush.waitFor("the chat beside its own tab", s => s.page?.title === "Hello" && s.answerCard.run === "ask:1" && s.answerCard.inField);
  expect(s.answerCard).toMatchObject({ canSend: true, loose: null, titleButton: { text: job, dot: null } });
  // A question from the command bar goes to the shown tab's chat as a follow-up.
  const third = "say Th\u23F8ird";
  s = await ask(third);
  await askRow();
  s = await hush.waitFor("the third turn half written", s => s.answerCard.turns[2]?.draft === "Th" && s.toolbar.ask.spins);
  expect(s.runs.map((r: any) => r.name)).toEqual(["ask:1"]);
  expect(launched(1).argv.slice(-2)).toEqual(["--", third]);
  // A chat that ends out of view puts a dot on its row and the button, and its banner brings back its tab and chat.
  await switchTab();
  s = await hush.waitFor("Second's empty state", s => s.page?.url === second && s.answerCard.empty != null);
  writeFileSync(join(hush.dir, "ask", "1", "go"), "");
  s = await hush.waitFor("the third turn unread", s => run(s, "ask:1")?.state === "done" && run(s, "ask:1")?.unread);
  // The unread chat shows in the dropdown, and it doesn't need the user, so neither the title nor the button keeps a dot.
  expect(s.answerCard.titleButton).toMatchObject({ text: "New chat", dot: null });
  expect(s.toolbar.ask).toMatchObject({ spins: false, dot: null, label: "Ask Claude ⌘E\n1 new answer" });
  expect(s.notifications).toEqual([{ run: "ask:1", title: "Claude answered", subtitle: job, body: "Third" }]);
  s = await hush.chatList();
  expect(agent(s, "ask:1")).toMatchObject({ mark: "unread", needsYou: false, spins: false });
  await hush.capture("ask-unread");
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await hush.call("debug.notification", { run: "ask:1" });
  s = await hush.waitFor("the chat from its banner", s => s.page?.title === "Hello" && s.answerCard.run === "ask:1"
    && s.answerCard.turns[2]?.state === "done" && s.lends.length === 0);
  expect(s.answerCard.turns[2]).toMatchObject({ question: third, answer: "Third" });
  expect(run(s, "ask:1").unread).toBe(false);
  expect(s.toolbar.ask).toMatchObject({ dot: null, label: "Ask Claude ⌘E" });
  expect(s.notifications).toEqual([]);
  // Both tabs' panels are open, so Second shows its empty state and Hello's chat comes back with Hello.
  await switchTab();
  s = await hush.waitFor("Second's empty state", s => s.page?.url === second && s.answerCard.empty != null);
  await switchTab();
  s = await hush.waitFor("Hello's chat", s => s.page?.title === "Hello" && s.answerCard.run === "ask:1");
  // With its tab closed, the chat shows beside the shown page, and a reply would go to that page, which the note says.
  await hush.key("w", "cmd");
  s = await hush.waitFor("the chat's tab closed", s => s.page?.url === second && run(s, "ask:1")?.originOpen === false
    && s.answerCard.empty != null);
  await hush.click(...center((await hush.chatRow("ask:1")).frame));
  s = await hush.waitFor("the chat without its tab", s => s.answerCard.run === "ask:1" && s.answerCard.loose === "ask:1");
  expect(s.page.url).toBe(second);
  expect(s.answerCard).toMatchObject({ status: "Done", canSend: true, placeholder: "Ask a follow-up",
    originNote: { kind: "closed", text: "This chat's tab is closed, so your reply goes to Second.", button: { title: "Reopen" } } });
  expect(s.answerCard.field).not.toBeNull();
  await hush.capture("ask-card-tab-gone");
  // Reopen brings the tab back, and the panel shows its chat again.
  await hush.click(...center(s.answerCard.originNote.button.frame));
  s = await hush.waitFor("the chat's tab back", s => s.page?.title === "Hello" && run(s, "ask:1")?.originOpen === true
    && s.answerCard.canSend);
  expect(s.tabs.general.active).toBe(hello);
  expect(s.answerCard).toMatchObject({ run: "ask:1", loose: null, originNote: null, placeholder: "Ask a follow-up" });
  // New Chat leaves the chat in the dropdown and shows the empty state, and the chat's row brings it back.
  await hush.click(...center(s.answerCard.newChat));
  s = await hush.waitFor("a new chat", s => s.answerCard.empty != null && s.answerCard.inField);
  expect(s.answerCard.chats).toEqual({});
  expect(run(s, "ask:1")).toMatchObject({ state: "done" });
  await hush.click(...center((await hush.chatRow("ask:1")).frame));
  s = await hush.waitFor("the chat again", s => s.answerCard.run === "ask:1" && s.answerCard.chats[hello] === "ask:1"
    && s.answerCard.historyMenu === null);
  // The row of the chat the panel shows carries the check, and a click on it leaves the panel as it is.
  s = await hush.chatList();
  expect(agent(s, "ask:1")?.mark).toBe("check");
  await hush.click(...center(agent(s, "ask:1").frame));
  s = await hush.state();
  expect(s.answerCard).toMatchObject({ open: true, shown: true, run: "ask:1", historyMenu: null });
  // A fold belongs to its own chat, so the next chat must start folded.
  for (let i = 0; i < 8 && (await hush.state()).answerCard.scroll.top > 0; i++) {
    await hush.wheel(985, 300, 0, { dy: 12 });
  }
  s = await hush.state();
  await hush.click(...center(s.answerCard.turns[0].work.frame));
  s = await hush.waitFor("the first chat's first fold open", s => s.answerCard.turns[0].work.open);

  const copied = await hush.chatMenu("ask:1", "Copy Answer");
  expect(copied.items).toEqual(["Rename…", "Pin", "Copy Answer", "", "Delete"]);
  await hush.waitFor("the answer copied", s => s.clipboard === "Third");
  // The last chat gone, the dropdown closes and the panel shows the tab's empty state.
  s = await remove("ask:1");
  expect(s.answerCard).toMatchObject({ historyMenu: null, run: null, empty: { heading: "Ask about this page" } });
  await closePanel();
});

test("a click on the Ask row starts a job whose task folds into its row, its handoff shows and answers there, a row click peeks it, and Stop ends it all", async () => {
  let s = await ask("task t1 handoff");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(bar(s).rows.at(-1).frame));
  s = await hush.waitFor("t1 started", s => run(s, "ask:2")?.tasks[0] === "t1" && run(s, "ask:2")?.detail === "Starting t1 in General"
    && s.answerCard.run === "ask:2");
  // The chat before this one had a fold open, and this one starts folded.
  expect(s.answerCard.turns[0].work.open).toBe(false);
  expect(run(s, "ask:2")).toMatchObject({ state: "running", lend: "lent-1" });
  expect(s.lends).toMatchObject([{ name: "lent-1", mode: "read" }]);
  // The job's task folds into its row, and the panel slides in on the new chat, so the row comes with it and nothing fades.
  expect(s.runs.map((r: any) => r.name)).toEqual(["ask:2"]);
  expect(s.motion.filter((m: any) => m.kind === "enter")).toEqual([]);
  expect(s.motion.filter((m: any) => m.view === "panelDock").map((m: any) => m.kind)).toEqual(["show"]);
  // A running job spins in its dropdown row and the toolbar's icon.
  expect(s.toolbar.ask).toMatchObject({ spins: true, dot: null, label: "Ask Claude ⌘E\n1 chat running" });
  s = await hush.chatList();
  expect(agent(s, "ask:2")).toMatchObject({ title: "task t1 handoff", mark: "check", needsYou: false, spins: false });
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await hush.capture("ask-running");

  // The panel follows the task too, so a handoff turns its header to Needs you.
  await hush.click(...center((await hush.chatRow("ask:2")).frame));
  s = await hush.waitFor("the running card", s => s.answerCard.shown && s.answerCard.run === "ask:2");
  expect(s.answerCard).toMatchObject({ status: "Running", canSend: false, needsYou: null,
    turns: [{ state: "running", steps: ["Starting t1 in General"] }] });
  expect(s.answerCard.turns[0].work.spins).toBe(true);
  expect([s.answerCard.close, s.answerCard.newChat].map((b: any) => [b.w, b.h])).toEqual([[24, 24], [24, 24]]);
  expect(s.answerCard.send).toMatchObject({ stop: true });
  // The check starts on the user's own tab with the card gone, so it can prove the handoff opens it on its own.
  await hush.call("debug.claudePage", { close: true });
  s = await hush.waitFor("the user's tab with the chat", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === false
    && s.page?.title === "Hello" && s.answerCard.open && s.answerCard.run === "ask:2");
  // The user half types in the command bar, and the handoff's automatic open must not take the keys from it.
  await hush.key("t", "cmd");
  s = await hush.waitFor("the command bar", s => s.commandBar.shown && s.commandBar.inField);
  await hush.type("half typed");
  writeFileSync(join(hush.dir, "ask/2/go"), "");
  s = await hush.waitFor("Needs you in the card", s => s.answerCard.status === "Needs you" && s.tasks[0]?.handoff === "Sign in for me");
  expect(s.answerCard.turns[0].steps).toEqual(["Starting t1 in General", "Waiting for you: Sign in for me"]);
  // The handoff opens the task's page beside the chat, and the thread carries the ask with Cancel and Done.
  s = await hush.waitFor("t1's page and the ask", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === true
    && s.answerCard.needsYou?.kind === "handoff");
  expect(s.answerCard).toMatchObject({ placeholder: "Claude is waiting for you",
    needsYou: { kind: "handoff", text: "Sign in for me", showPage: null } });
  expect(s.answerCard.needsYou.done).not.toBeNull();
  expect(s.answerCard.needsYou.cancel).not.toBeNull();
  // An automatic open leaves the user's keys where they were, so the command bar keeps its text and focus.
  expect(s.commandBar).toMatchObject({ shown: true, inField: true, text: "half typed" });
  await hush.key("escape");
  await hush.waitFor("the command bar closed", s => !s.commandBar.shown);
  // A running turn shows its clock and the step Claude waits on, with the steps folded away.
  expect(s.answerCard.turns[0].work).toMatchObject({ text: expect.stringMatching(/^Working for \d+s$/), open: false });
  expect(s.answerCard.turns[0].work.page).toBeNull();
  // The mark moves while Claude works and holds still while it waits for the user.
  expect(s.answerCard.turns[0].work.spins).toBe(false);
  expect(s.answerCard.rendered).toContain("Waiting for you: Sign in for me");
  await hush.capture("ask-card-needs-you");
  await hush.capture("s2-running");
  // The work line's clock ticks while the turn runs and the panel shows it.
  const seconds = (text: string) => Number(/(\d+)s/.exec(text)?.[1] ?? 0);
  const before = seconds(s.answerCard.turns[0].work.text);
  await Bun.sleep(2200);
  s = await hush.state();
  expect(seconds(s.answerCard.turns[0].work.text)).toBeGreaterThanOrEqual(before + 2);
  expect(s.answerCard).toMatchObject({ open: true, run: "ask:2" });
  await hush.chatMenu("ask:2", "Back to your tab");
  s = await hush.waitFor("back on the user's tab", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === false);

  s = await hush.waitFor("the handoff", s => run(s, "ask:2")?.detail === "Waiting for you: Sign in for me"
    && s.tasks[0]?.handoff === "Sign in for me");
  expect(s.runs.map((r: any) => r.name)).toEqual(["ask:2"]);
  await hush.capture("ask-needs-you");
  // A chat that needs the user turns the button's dot orange and names the chat in its tooltip.
  expect(s.toolbar.ask).toMatchObject({ spins: false, dot: "orange", label: "Ask Claude ⌘E\ntask t1 handoff needs you" });
  // Another chat that needs the user lights the title's dot, and leaves it once that chat is the shown one.
  // The row click above put the user on t1's page, which Ctrl+Tab would go back to, so Second comes from its row.
  const second = s.tabs.general.open.find((t: any) => t.title === "Second").id;
  await hush.click(...center(row(s, second).frame));
  s = await hush.waitFor("Second while t1 needs the user", s => s.page?.title === "Second" && s.answerCard.empty != null);
  expect(s.answerCard.titleButton).toMatchObject({ text: "New chat", dot: "orange" });
  s = await hush.chatList();
  expect(agent(s, "ask:2")).toMatchObject({ mark: "needsYou", needsYou: true, spins: false });
  await hush.capture("ask-needs-you-row");
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await switchTab();
  s = await hush.waitFor("Hello with t1's card", s => s.page?.title === "Hello" && s.answerCard.run === "ask:2"
    && s.answerCard.status === "Needs you");
  expect(s.answerCard.turns[0].work.page).not.toBeNull();
  expect(s.answerCard.titleButton.dot).toBeNull();
  // The handoff's banner opens the chat beside its tab, then shows the task's page in the card.
  expect(s.notifications).toEqual([{ task: "t1", title: "Claude needs you", subtitle: "t1 in General", body: "Sign in for me" }]);
  await closePanel();
  await hush.call("debug.notification", { task: "t1" });
  s = await hush.waitFor("the chat and t1 from the banner", s => s.answerCard.shown && s.answerCard.run === "ask:2"
    && s.tasks.find((t: any) => t.name === "t1")?.shownInCard === true);
  // The log tells later whether a banner went out, by its target and never by its text.
  const banners = () => hush.log().split("\n").filter(line => / banner /.test(line)).map(line => line.slice(24));
  expect(banners().filter(line => line.endsWith("ask-t1"))).toEqual(["banner posted: ask-t1", "banner clicked: ask-t1"]);
  expect(banners().join("\n")).not.toContain("Sign in");
  await hush.chatMenu("ask:2", "Back to your tab");
  s = await hush.waitFor("back on the user's tab again", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === false);
  // The thread carries the ask, and its Show page is the way back to the card.
  expect(s.answerCard.needsYou).toMatchObject({ kind: "handoff", title: "Needs you", text: "Sign in for me" });
  expect(s.answerCard.needsYou.showPage).not.toBeNull();
  // Show page takes the user back to the card and leaves the ask in the thread.
  await hush.click(...center(s.answerCard.needsYou.showPage));
  s = await hush.waitFor("t1's page from the thread", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === true
    && s.answerCard.needsYou != null);
  await hush.chatMenu("ask:2", "Back to your tab");
  s = await hush.waitFor("back on the user's tab", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === false);
  const done = s.answerCard.needsYou.done;
  expect(done).not.toBeNull();
  await hush.click(...center(done));
  // The user's Done is the chat's newest line until Claude says more, so the row stops asking the user once it redraws, up to 50 ms after the run.
  s = await hush.waitFor("the handoff answered", s => run(s, "ask:2")?.detail === "You finished: Sign in for me"
    && s.tasks[0]?.handoff == null && s.answerCard.needsYou === null
    && s.tasks.find((t: any) => t.name === "t1")?.shownInCard === false);
  expect(run(s, "ask:2")?.live).toBe("You finished: Sign in for me");
  expect(banners().filter(line => line.endsWith("ask-t1")).at(-1)).toBe("banner taken down: ask-t1");
  const answered = JSON.parse(readFileSync(join(hush.dir, "ask/2/handoff.json"), "utf8"));
  expect(answered.result.content[0].text).toStartWith("done: the user finished: Sign in for me");
  writeFileSync(join(hush.dir, "ask/2/go"), "");
  s = await hush.waitFor("Claude going on", s => run(s, "ask:2")?.detail === "Signed in" && s.answerCard.rendered.includes("  Show page"));

  // A running chat's row brings its task's page into the card, so the turn's own way to that page goes.
  await hush.click(...center((await hush.chatRow("ask:2")).frame));
  s = await hush.waitFor("the running card beside t1's page", s => s.answerCard.shown && s.answerCard.run === "ask:2"
    && s.tasks.find((t: any) => t.name === "t1")?.shownInCard === true && !s.answerCard.rendered.includes("Show page"));
  expect(s.answerCard).toMatchObject({ canSend: false, placeholder: "Claude is working", live: "Signed in", status: "Running",
    model: { title: "claude-test-model" },
    turns: [{ question: "task t1 handoff", state: "running", answer: null, error: null,
              steps: ["Starting t1 in General", "Waiting for you: Sign in for me", "You finished: Sign in for me"], draft: "Signed in" }] });
  // claude's message so far shows under the steps before it, and becomes a step itself once the message ends.
  expect(s.answerCard.rendered).toBe(["task t1 handoff", `\uFFFC ${s.answerCard.turns[0].work.text}`, "Signed in"].join("\n"));
  await hush.capture("ask-card-writing");
  // A question from the command bar waits in the field while the chat's turn still runs.
  s = await ask("say Later");
  await askRow();
  s = await hush.waitFor("the waiting question", s => !bar(s).shown && s.answerCard.text === "say Later" && s.answerCard.run === "ask:2");
  expect(s.runs.map((r: any) => r.name)).toEqual(["ask:2"]);
  // Closing the panel drops the waiting question, and the panel opens again on the tab's chat.
  await closePanel();
  s = await openPanel();
  expect(s.answerCard).toMatchObject({ run: "ask:2", text: "" });
  await hush.chatMenu("ask:2", "Take Over");
  // The page comes up with it, since a page taken over out of sight would leave the user nothing to use.
  s = await hush.waitFor("t1 the user's", s => run(s, "ask:2")?.state === "running" && s.tasks[0]?.state === "paused"
    && s.tasks[0].shownInCard && s.answerCard.status === "You have the page");
  // The menu leaves the dropdown open over the chat, and a click on the running chat's row opens the chat and shows its task.
  expect(s.answerCard.historyMenu).not.toBeNull();
  expect(s.answerCard).toMatchObject({ run: "ask:2", canSend: false });
  await hush.click(...center(agent(s, "ask:2").frame));
  s = await hush.waitFor("t1's page beside its chat", s => s.tasks.find((t: any) => t.name === "t1")?.shownInCard === true
    && s.answerCard.historyMenu === null);
  expect(s.answerCard).toMatchObject({ run: "ask:2", canSend: false, placeholder: "Claude is working", text: "" });

  const { pid } = launched(2);
  await hush.chatMenu("ask:2", "Stop");
  s = await hush.waitFor("the run stopped", s => run(s, "ask:2")?.state === "stopped" && s.tasks.length === 0 && s.lends.length === 0
    && s.sidebar.claude === null && s.answerCard.needsYou === null);
  expect(run(s, "ask:2")).toMatchObject({ state: "stopped", detail: "Stopped" });
  expect(JSON.parse(readFileSync(join(hush.dir, "tasks/t1/task.json"), "utf8")).state).toBe("ended");
  const end = performance.now() + 5000;
  while (alive(pid) && performance.now() < end) await Bun.sleep(100);
  expect(alive(pid)).toBe(false);
  // claude exits after Stop, which is what makes a retry possible, so the stopped turn's row must draw again.
  s = await hush.waitFor("the stopped turn's retry", s => s.answerCard.run === "ask:2"
    && s.answerCard.turns[0]?.actions?.retry != null);
  await remove("ask:2");
  await closePanel();
});

test("the card's Stop ends a running job and leaves the card open for a follow-up, whose long answer the card follows only while the user reads its end, and a run that exits without an answer fails with the last line it printed", tidy(async () => {
  let s = await ask("task t3");
  await askRow();
  s = await hush.waitFor("t3 started", s => run(s, "ask:3")?.tasks[0] === "t3");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center((await hush.chatRow("ask:3")).frame));
  s = await hush.waitFor("the running card", s => s.answerCard.shown && s.answerCard.run === "ask:3" && s.answerCard.send.stop);
  await hush.click(...center(s.answerCard.send.frame));
  s = await hush.waitFor("stopped from the card", s => run(s, "ask:3")?.state === "stopped" && s.answerCard.shown
    && s.answerCard.canSend && s.tasks.length === 0 && s.lends.length === 0);
  expect(s.answerCard).toMatchObject({ status: "Stopped", needsYou: null, placeholder: "Ask a follow-up",
    turns: [{ state: "stopped", steps: ["Starting t3 in General"] }], fade: { top: 0, bottom: 0 } });
  // The composer's circle turned to Stop for the turn and back to Send once it ended, dim with the field empty.
  expect(s.answerCard.send).toMatchObject({ stop: false, enabled: false });

  // A long answer streams past the card's height. Scrolled up, the user keeps their place while it streams, and the button
  // back to the end makes the card follow it again.
  const scroll = (s: any) => s.answerCard.scroll;
  // The text fades at an edge with more text past it, as much as the text runs past it up to the strip's 12 pt.
  const fades = (s: any) => ({ top: scroll(s).top < 1 ? 0 : Math.min(1, Math.round(scroll(s).top / 12 * 100) / 100), bottom: 1 });
  const lines = Array.from({ length: 46 }, (_, i) => `Line ${i + 1}`);
  const long = `say ${[[0, 30], [30, 33], [33, 35], [35, 38], [38, 44], [44, 46]].map(([from, to]) => lines.slice(from, to).join("\\n")).join("\u23F8\\n")}`;
  const more = async (count: number) => {
    writeFileSync(join(hush.dir, "ask/3/go"), "");
    return hush.waitFor(`${count} lines in`, s => s.answerCard.turns[1]?.draft === lines.slice(0, count).join("\n"));
  };
  // The field takes focus back once the card can send again.
  await hush.waitFor("the field", s => s.answerCard.inField);
  await hush.type(long);
  await hush.key("return");
  s = await hush.waitFor("30 lines in", s => s.answerCard.turns[1]?.draft === lines.slice(0, 30).join("\n"));
  expect(scroll(s).atEnd).toBe(true);
  expect(scroll(s).top).toBeGreaterThan(0);
  expect(s.answerCard.fade).toEqual({ top: 1, bottom: 0 });
  // The fades sit under the scrollbar, so neither dims its ends.
  expect(s.answerCard.scrollerOverFades).toBe(true);
  expect(s.answerCard.jump).toBeNull();
  expect(run(s, "ask:3").detail).toBe("Line 1");
  const [x, y] = center(scroll(s).frame);
  // The shortest scroll up already ends the following and brings the button, and a scroll back down starts it again.
  const nudged = scroll(s).top;
  await hush.wheel(x, y, 0, { dy: 2, pixels: true });
  s = await hush.waitFor("a short scroll up", s => scroll(s).top < nudged && s.answerCard.jump !== null);
  const short = scroll(s).top;
  s = await more(33);
  expect(scroll(s)).toMatchObject({ top: short, atEnd: false });
  expect(s.answerCard.jump).not.toBeNull();
  await hush.wheel(x, y, 0, { dy: -30 });
  s = await hush.waitFor("scrolled back down", s => scroll(s).atEnd && s.answerCard.jump === null);
  const back = scroll(s).top;
  s = await more(35);
  expect(scroll(s).atEnd).toBe(true);
  expect(scroll(s).top).toBeGreaterThan(back);
  await hush.call("debug.motion", { clear: true });
  await hush.wheel(x, y, 0, { dy: 3, count: 3 });
  // Away from the end, a button offers the way back down, and it grows in since the user didn't press anything for it.
  s = await hush.waitFor("scrolled up", s => !scroll(s).atEnd && s.answerCard.jump != null);
  const jumpMotion = (s: any) => s.motion.filter((m: any) => m.view === "answerCard.jump" || m.view === "answerCard.scroll")
    .map((m: any) => [m.view, m.kind, m.duration]);
  expect(jumpMotion(s)).toEqual([["answerCard.jump", "enter", 0.15]]);
  expect(s.answerCard.fade).toEqual(fades(s));
  const reading = scroll(s).top;
  s = await more(38);
  expect(scroll(s)).toMatchObject({ top: reading, atEnd: false });
  expect(s.answerCard.fade).toEqual(fades(s));
  expect(s.answerCard.jump).not.toBeNull();
  await hush.capture("ask-card-reading");
  // The button's trip steps by the window's clock, so with the clock held a scroll lands midway for certain, and moving the
  // clock past the trip's time shows whether anything still moves the card. A click in the text gives it the keys.
  const midway = async () => {
    const from = scroll(await hush.state()).top;
    await hush.call("debug.motion", { freeze: true });
    await hush.click(...center((await hush.state()).answerCard.jump));
    await hush.call("debug.motion", { advance: 0.15 });
    const s = await hush.waitFor("midway to the end", s => scroll(s).jumping && s.answerCard.jump === null);
    expect(scroll(s).top).toBeGreaterThan(from);
    expect(scroll(s).atEnd).toBe(false);
    return s;
  };
  await hush.click(x, y);
  for (const [name, up] of [["the wheel", () => hush.wheel(x, y, 0, { dy: 1 })], ["Page Up", () => hush.key("pageup")],
                            ["Up", () => hush.key("up")], ["Home", () => hush.key("home")]] as const) {
    const { top } = scroll(await midway());
    await up();
    s = await hush.waitFor(`${name} stopping the trip`, s => scroll(s).top < top && !scroll(s).jumping && s.answerCard.jump !== null);
    const stopped = scroll(s).top;
    await hush.call("debug.motion", { advance: 1 });
    await hush.call("debug.motion", { freeze: false });
    // AppKit eases a key's scroll, so the card may still move up but never back down.
    s = await hush.state();
    expect(scroll(s).top).toBeLessThanOrEqual(stopped);
    expect(scroll(s).following).toBe(false);
  }
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(s.answerCard.jump));
  s = await hush.waitFor("back at the end", s => !scroll(s).jumping && scroll(s).atEnd && s.answerCard.jump === null);
  expect(s.answerCard.fade).toEqual({ top: 1, bottom: 0 });
  expect(jumpMotion(s)).toEqual([["answerCard.jump", "exit", 0.1], ["answerCard.scroll", "scroll", 0.3]]);
  // A taller window that shows the whole chat shows its end too, so text past the edge is followed again, and a shorter
  // window keeps the end in view.
  await hush.wheel(x, y, 0, { dy: 100 });
  s = await hush.waitFor("the chat at its top", s => scroll(s).top === 0 && s.answerCard.jump !== null);
  const { w, h } = s.window.frame;
  await hush.call("debug.windowSize", { width: w, height: h + scroll(s).height - scroll(s).frame.h + 10 });
  await hush.waitFor("the whole chat in view", s => scroll(s).atEnd && s.answerCard.jump === null);
  s = await more(44);
  expect(scroll(s)).toMatchObject({ atEnd: true, following: true });
  expect(scroll(s).top).toBeGreaterThan(0);
  await hush.call("debug.windowSize", { width: w, height: h });
  s = await hush.waitFor("the window's own height", s => s.window.frame.h === h && scroll(s).frame.h < scroll(s).height);
  expect(scroll(s)).toMatchObject({ atEnd: true, following: true });
  expect(s.answerCard.jump).toBeNull();
  const end = scroll(s).top;
  writeFileSync(join(hush.dir, "ask/3/go"), "");
  s = await hush.waitFor("the long answer", s => s.answerCard.turns[1]?.state === "done" && s.lends.length === 0 && s.answerCard.inField);
  expect(s.answerCard.turns[1]).toMatchObject({ question: long, answer: lines.join("\n"), draft: null });
  expect(scroll(s).atEnd).toBe(true);
  expect(scroll(s).top).toBeGreaterThan(end);
  // A new turn shows the user's follow-up, wherever they were reading.
  await hush.wheel(x, y, 0, { dy: 3, count: 3 });
  s = await hush.waitFor("scrolled up again", s => !scroll(s).atEnd && s.answerCard.jump != null && s.answerCard.inField);
  // A trip to another tab and back keeps the place the user was reading.
  const place = scroll(s).top;
  await switchTab();
  await hush.waitFor("Second's panel", s => s.page?.title === "Second" && s.answerCard.empty != null);
  await switchTab();
  s = await hush.waitFor("the place read, kept", s => s.page?.title === "Hello" && s.answerCard.run === "ask:3" && !scroll(s).atEnd);
  expect(scroll(s).top).toBe(place);
  expect(s.answerCard.jump).not.toBeNull();
  await hush.click(...center(s.answerCard.field));
  s = await hush.waitFor("the field again", s => s.answerCard.inField);
  // Shift+Return adds a line and sends nothing. The field grows upward a line at a time, and past 6 lines it keeps its height.
  const one = s.answerCard.field;
  const text = scroll(s).frame;
  const picker = s.answerCard.model;
  await hush.type("say Done");
  await hush.key("return", "shift");
  s = await hush.waitFor("a second line in the field", s => s.answerCard.text === "say Done\n");
  expect(s.answerCard.turns).toHaveLength(2);
  const line = s.answerCard.field.h - one.h;
  expect(line).toBeGreaterThan(15);
  expect(s.answerCard.field.y + s.answerCard.field.h).toBe(one.y + one.h);
  expect(scroll(s).frame.h).toBe(text.h - line);
  expect(s.answerCard.model).toEqual(picker);
  for (let i = 0; i < 6; i++) await hush.key("return", "shift");
  s = await hush.waitFor("eight lines in the field", s => s.answerCard.text === "say Done" + "\n".repeat(7));
  expect(s.answerCard.field.h).toBe(one.h + 5 * line);
  expect(s.answerCard.field.y + s.answerCard.field.h).toBe(one.y + one.h);
  await hush.capture("ask-field-lines");
  for (let i = 0; i < 6; i++) await hush.key("delete");
  await hush.type("more");
  const two = "say Done\nmore";
  s = await hush.waitFor("two lines in the field", s => s.answerCard.text === two);
  expect(s.answerCard.field.h).toBe(one.h + line);
  await hush.key("return");
  s = await hush.waitFor("the short answer", s => s.answerCard.turns[2]?.state === "done" && s.lends.length === 0);
  expect(s.answerCard.turns[2]).toMatchObject({ question: two, answer: "Done\nmore" });
  expect(s.answerCard.field).toEqual(one);
  await hush.capture("ask-two-line-question");
  expect(scroll(s).atEnd).toBe(true);
  expect(s.answerCard.jump).toBeNull();
  // Up and Down walk the run's questions, and text the user typed or edited stays theirs.
  await hush.waitFor("the field after the short answer", s => s.answerCard.inField);
  const field = async (key: string, want: string) => {
    await hush.key(key);
    return hush.waitFor(`the field reading ${want.slice(0, 20)}`, s => s.answerCard.text === want);
  };
  await field("up", two);
  await field("up", long);
  await field("up", "task t3");
  await field("up", "task t3");
  await field("down", long);
  await field("down", two);
  await hush.type(" again");
  await hush.waitFor("the edited question", s => s.answerCard.text === two + " again");
  await hush.capture("ask-recalled");
  // An edit ended the walk, and Up from a later line moves the caret a line up.
  await hush.key("up");
  await hush.type("x");
  const edited = "say Donex\nmore again";
  s = await hush.waitFor("the caret moved, the text kept", s => s.answerCard.text === edited);
  // From the first line Up starts a new walk that keeps the edit, and Down past the newest question gives it back.
  await field("up", two);
  await field("up", long);
  await field("down", two);
  await field("down", edited);
  await hush.key("a", "cmd");
  await field("delete", "");
  // The pointer shows an older turn's action row and moves no text: every turn keeps its top and height while the pointer
  // goes from turn to turn, jumps from the last in view back to the first, and leaves.
  const turns = (s: any) => s.answerCard.turns;
  const places = (s: any) => turns(s).map((t: any) => [t.frame.y, t.frame.h]);
  const rows = (s: any) => turns(s).flatMap((t: any, at: number) => t.actions ? [at] : []);
  const leave = () => hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  const offered = (s: any, over?: number) => {
    const newest = turns(s).findLastIndex((t: any) => t.state !== "running");
    return turns(s).flatMap((t: any, at: number) =>
      (at === newest || at === over) && (t.state === "done" || t.state === "stopped") ? [at] : []);
  };
  const still = async () => {
    await leave();
    s = await hush.state();
    const before = places(s), view = scroll(s).frame;
    expect(rows(s)).toEqual(offered(s));
    const seen = turns(s).flatMap((t: any, at: number) => {
      const top = Math.max(t.frame.y, view.y), bottom = Math.min(t.frame.y + t.frame.h, view.y + view.h);
      return bottom - top > 4 ? [{ at, y: (top + bottom) / 2 }] : [];
    });
    for (const { at, y } of [...seen, seen[0]]) {
      await hush.hover(x, y);
      s = await hush.state();
      expect({ over: at, rows: rows(s), places: places(s) }).toEqual({ over: at, rows: offered(s, at), places: before });
    }
    await leave();
    s = await hush.state();
    expect({ rows: rows(s), places: places(s) }).toEqual({ rows: offered(s), places: before });
    return seen.map((turn: any) => turn.at);
  };
  const toTop = async () => {
    await hush.wheel(x, y, 0, { dy: 200 });
    s = await hush.waitFor("the first turn in view", s => scroll(s).top === 0);
  };
  const toEnd = async () => {
    await hush.wheel(x, y, 0, { dy: -200 });
    s = await hush.waitFor("the last turn in view", s => scroll(s).atEnd);
  };
  // These turns all end in a line of plain text, so the room from that line to the next question is one value.
  // A newer question takes only a failure's Try again.
  const heights = (s: any) => turns(s).map((t: any) => t.frame.h);
  const even = (s: any, before: number[]) => {
    const gaps = turns(s).slice(1).map((t: any, at: number) =>
      Math.round((t.frame.y - turns(s)[at].lastLine.y - turns(s)[at].lastLine.h) * 100) / 100);
    expect({ gaps, heights: heights(s).slice(0, before.length) }).toEqual({ gaps: gaps.map(() => gaps[1]), heights: before });
  };
  const answered = heights(await hush.state());
  await hush.type("nothing");
  await hush.key("return");
  s = await hush.waitFor("a failed turn", s => turns(s)[3]?.failure?.retry != null && s.lends.length === 0 && s.answerCard.inField);
  even(s, answered);
  const { retry, details } = turns(s)[3].failure;
  const failed = heights(s).with(3, turns(s)[3].frame.h - (details.y - retry.y));
  await hush.type("say Half\u23F8\\nway");
  await hush.key("return");
  s = await hush.waitFor("the held answer", s => turns(s)[4]?.draft === "Half");
  const held = s;
  expect(scroll(s).atEnd).toBe(true);
  // The first turn was stopped before it answered, so its row holds only a label.
  expect(await still()).toEqual(expect.arrayContaining([2, 3, 4]));
  await toTop();
  expect(await still()).toEqual(expect.arrayContaining([0, 1]));
  // Stopped, the newest turn offers its retry, and an older turn's row offers only its copy.
  await hush.click(...center(s.answerCard.send.frame));
  s = await hush.waitFor("the retry", s => turns(s)[4].actions?.retry != null && s.lends.length === 0);
  even(s, failed);
  even(held, failed);
  expect(turns(held)[3].failure.retry).toBeNull();
  await still();
  await toEnd();
  expect(await still()).toEqual(expect.arrayContaining([2, 3, 4]));
  // A scroll under a pointer that stays put moves the row to the turn that comes under it, both ways.
  // An edit lays out the whole chat, so a row that shows or hides makes none.
  const under = (s: any) => turns(s).findIndex((t: any) => t.frame.y <= y && y < t.frame.y + t.frame.h);
  const low = under(s), { edits } = s.answerCard;
  expect(edits).toBeGreaterThan(0);
  await hush.hover(x, y);
  await toTop();
  expect(low).not.toBe(under(s));
  s = await hush.waitFor("the row under the still pointer", s => String(rows(s)) === String(offered(s, under(s))));
  expect(rows(s)).toContain(under(s));
  await toEnd();
  expect(under(s)).toBe(low);
  s = await hush.waitFor("the row back at the end", s => String(rows(s)) === String(offered(s, low)));
  expect(s.answerCard.edits).toBe(edits);
  const before = places(s);
  const copy = async () => {
    await hush.call("debug.clipboard", { text: "no selection" });
    await hush.key("c", "cmd");
    await hush.flags();
    return (await hush.state()).clipboard;
  };
  // The pointer changes no selected text, and a copy across action rows leaves them out, shown or hidden.
  const copies = async (want: string) => {
    const got: string[] = [];
    for (const go of [leave, ...[2, 3].map(at => () => hush.hover(...center(turns(s)[at].work.frame))), leave]) {
      await go();
      got.push(await copy());
    }
    expect(got).toEqual(got.map(() => want));
  };
  // The row's Copy takes the answer and leaves the selection, when its mark shows and when the mark goes.
  const copied = async (at: number, selected: string) => {
    await hush.click(...center(turns(s)[at].actions.copy));
    await hush.waitFor("the row's Copy", s => s.clipboard === turns(s)[at].answer && turns(s)[at].actions?.copied);
    expect(await copy()).toBe(selected);
    s = await hush.waitFor("the mark gone", s => turns(s)[at].actions?.copied === false);
    expect(await copy()).toBe(selected);
  };
  const words = center(turns(s)[2].lastLine), top = turns(s)[3].frame.y;
  const next = s.answerCard.boxes.find((b: any) => b.kind === "question" && b.frame.y <= top && top < b.frame.y + b.frame.h).frame;
  await hush.click(...words, "left", 2);
  await copies("more");
  await hush.key("a", "cmd");
  const all = await copy();
  expect(all).toContain("more\nnothing\n");
  for (const { actions } of turns(s)) if (actions) expect(all).not.toContain(actions.label);
  await copies(all);
  await hush.click(turns(s)[2].work.frame.x + 1, words[1]);
  await hush.click(next.x + next.w - 2, center(next)[1], "left", 1, ["shift"]);
  await hush.flags();
  await copies("more\nnothing");
  await hush.hover(...center(turns(s)[2].work.frame));
  s = await hush.waitFor("the older turn's row", s => turns(s)[2].actions?.copy != null);
  expect(turns(s)[2].actions.retry).toBeNull();
  await hush.capture("ask-older-row");
  const hidden = center(turns(s)[2].actions.copy);
  await copied(2, "more\nnothing");
  expect(places(s)).toEqual(before);
  expect(s.answerCard.edits).toBe(edits);
  await leave();
  // A hidden row's Copy takes no click, and the row shows where the click left the pointer.
  await hush.call("debug.clipboard", { text: "no click" });
  await hush.click(...hidden);
  s = await hush.waitFor("the row under the click", s => turns(s)[2].actions?.copy != null);
  expect(s.clipboard).toBe("no click");
  await leave();
  // The retry leaves the row of the turn that was last, and the words selected there stay selected.
  const asked = s.answerCard.boxes.findLast((b: any) => b.kind === "question").frame;
  await hush.click(asked.x + 16, center(asked)[1], "left", 2);
  await hush.click(...center(turns(s)[4].actions.retry));
  s = await hush.waitFor("the retried question held", s => turns(s)[5]?.draft === "Half");
  expect(await copy()).toBe("say");
  const ended = before.map(([, height]: number[]) => height);
  even(s, ended);
  writeFileSync(join(hush.dir, "ask/3/go"), "");
  s = await hush.waitFor("the retried answer", s => turns(s)[5].state === "done" && turns(s)[5].answer === "Half\nway" && s.lends.length === 0);
  even(s, ended);
  // The newest turn's row needs no pointer, so its Copy leaves the row up too.
  await hush.waitFor("the field after the retry", s => s.answerCard.inField);
  await hush.click(...center(turns(s)[5].lastLine), "left", 2);
  await copied(5, "way");
  s = await remove("ask:3");
  await hush.click(...center(s.answerCard.close));
  s = await hush.waitFor("the card closed", s => !s.answerCard.shown);

  // claude quits before it names a session twice, so Try Again starts the job over each time.
  const flaked = () => { try { return readFileSync(join(hush.dir, "ask/4/flaked"), "utf8"); } catch { return null; } };
  await ask("flaky 2");
  await askRow();
  s = await hush.waitFor("the failure", s => run(s, "ask:4")?.state === "failed" && s.lends.length === 0);
  const why = "Claude Code quit before it answered: fake claude: no luck";
  expect(run(s, "ask:4")).toMatchObject({ error: why, answer: null, session: null });
  expect(run(s, "ask:4")).toMatchObject({ state: "failed", detail: why });
  s = await hush.waitFor("the failed card", s => s.answerCard.shown && s.answerCard.run === "ask:4"
    && s.answerCard.turns[0]?.failure?.retry != null);
  // A job with no session can never take a follow-up, so its field says so and takes no keys.
  expect(s.answerCard).toMatchObject({ status: "Failed", canSend: false, placeholder: "Claude never started this chat, so it can't continue",
    model: null, turns: [{ state: "failed", error: why,
      failure: { plain: "Claude stopped before it answered.", hint: "Try again to pick up where it stopped.", detailsOpen: false } }] });
  expect(s.answerCard.field).not.toBeNull();
  expect(s.answerCard.scroll.frame.y + s.answerCard.scroll.frame.h).toBeLessThanOrEqual(s.answerCard.composer.y + 1);
  await hush.capture("ask-failed");
  await hush.capture("s2-failed");
  // Details folds the raw error out under the two sentences.
  await hush.click(...center(s.answerCard.turns[0].failure.details));
  s = await hush.waitFor("the error's Details", s => s.answerCard.turns[0].failure.detailsOpen);
  expect(s.answerCard.rendered).toContain(why);
  await hush.capture("ask-failed-details");
  await hush.click(...center(s.answerCard.turns[0].failure.details));
  s = await hush.waitFor("the Details folded again", s => !s.answerCard.turns[0].failure.detailsOpen);
  await hush.click(...center(s.answerCard.turns[0].failure.retry));
  s = await hush.waitFor("the second failure", s => flaked() === "2" && run(s, "ask:4")?.state === "failed" && s.lends.length === 0
    && s.answerCard.turns[0]?.failure?.retry != null);
  expect(s.answerCard.turns).toMatchObject([{ question: "flaky 2", state: "failed", error: why }]);
  s = await closePanel();
  // Try Again from the row reads the chat's own tab, not the one showing.
  expect(run(s, "ask:4").origin.title).toBe("Hello");
  // Only the user closes a tab's panel, so Second's is still open from the first test.
  await switchTab();
  s = await hush.waitFor("on Second, its panel as left", s => s.page?.title === "Second" && s.answerCard.open);
  expect(s.answerCard).toMatchObject({ run: null, empty: { heading: "Ask about this page" } });
  // The failed chat's row marks it red while another chat holds the panel.
  s = await hush.chatList();
  expect(agent(s, "ask:4")).toMatchObject({ mark: "failed", needsYou: false, spins: false });
  await hush.capture("ask-failed-row");
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  const menu = await hush.chatMenu("ask:4", "Try Again");
  expect(menu.items).toEqual(["Try Again", "Rename…", "Pin", "", "Delete"]);
  s = await hush.waitFor("the answer after Try Again", s => run(s, "ask:4")?.state === "done" && s.lends.length === 0);
  expect(run(s, "ask:4")).toMatchObject({ answer: "Worked", error: null, lend: "lent-1" });
  expect(lentURL("lent-1")).toBe(fixtures.url("/hello"));
  await hush.click(...center((await hush.chatRow("ask:4")).frame));
  s = await hush.waitFor("the answered card", s => s.answerCard.shown && s.answerCard.run === "ask:4" && s.page?.title === "Hello");
  expect(s.answerCard).toMatchObject({ status: "Done", turns: [{ question: "flaky 2", state: "done", answer: "Worked" }] });
  expect(s.answerCard.turns[0].actions.retry).toBeNull();
  expect(s.answerCard.turns[0].failure).toBeNull();
  await hush.capture("ask-retried");
  const argv = JSON.parse(readFileSync(join(hush.dir, "ask/4/argv.json"), "utf8")).argv;
  expect(argv).toContain("--session-id");
  expect(argv).not.toContain("--resume");

  // A running chat on Second has the panel to itself, and the title button opens the history of every chat.
  await switchTab();
  s = await hush.waitFor("back on Second", s => s.page?.title === "Second" && s.answerCard.empty != null);
  expect(s.answerCard).toMatchObject({ status: "New chat", title: "New chat", titleButton: { dot: null } });
  expect(s.answerCard.historyMenu).toBeNull();
  await ask("task t5");
  await askRow();
  s = await hush.waitFor("t5 started", s => run(s, "ask:5")?.tasks[0] === "t5" && s.answerCard.run === "ask:5" && run(s, "ask:5"));
  expect(s.runs.map((r: any) => r.name).sort()).toEqual(["ask:4", "ask:5"]);
  expect(s.answerCard).toMatchObject({ status: "Running", titleButton: { dot: null } });
  expect(s.answerCard.titleButton.frame.x).toBeLessThan(s.answerCard.newChat.x);
  await hush.capture("ask-chat-header");
  // The dropdown floats under the header with the running chat above the finished one, over the chat it covers only a part of.
  s = await hush.chatList();
  expect(s.answerCard).toMatchObject({ title: "task t5", run: "ask:5", titleButton: { text: "task t5", dot: null } });
  expect(s.answerCard.newChat).not.toBeNull();
  expect(s.answerCard.field).not.toBeNull();
  expect(s.answerCard.historyMenu.clear).not.toBeNull();
  expect(s.motion.some((m: any) => m.view === "answerCard.history" && m.kind === "enter" && m.duration === 0.15 && m.scale === 0.97)).toBe(true);
  expect(s.answerCard.historyMenu.groups.map((g: any) => g.title)).toEqual(["Today"]);
  expect(names(s)).toEqual(["ask:5", "ask:4"]);
  expect(agent(s, "ask:5")).toMatchObject({ mark: "check", frame: { h: 30 } });
  expect(agent(s, "ask:4")).toMatchObject({ mark: null, frame: { h: 30 } });
  expect(agent(s, "ask:4").frame.y - agent(s, "ask:5").frame.y).toBe(30);
  expect(s.answerCard.historyMenu.frame).toMatchObject({ x: s.answerCard.panel.x + 12, y: s.answerCard.panel.y + 44, w: 300 });
  await hush.capture("ask-history");
  // The row under the pointer offers its ⋯, and the menu it opens holds the row's actions.
  await hush.hover(...center(agent(s, "ask:5").frame));
  s = await hush.waitFor("ask:5's menu button", s => agent(s, "ask:5")?.more != null);
  const shot = await hush.menuShot(...center(agent(s, "ask:5").more), "Rename…", "chat-menu");
  expect(shot.swatches).toEqual([]);
  await hush.capture("ask-history-hover");
  await hush.hover(...center(s.answerCard.historyMenu.search.frame));
  // The title toggles the dropdown back to the chat.
  await hush.click(...center(s.answerCard.titleButton.frame));
  s = await hush.waitFor("the chat back from the dropdown", s => s.answerCard.historyMenu === null && s.answerCard.run === "ask:5"
    && s.answerCard.title === "task t5");
  // A click on Hello's row shows Hello with its chat, and the dropdown goes with it.
  s = await hush.chatList();
  await hush.click(...center(agent(s, "ask:4").frame));
  s = await hush.waitFor("Hello's chat from its row", s => s.page?.title === "Hello" && s.answerCard.run === "ask:4"
    && s.answerCard.historyMenu === null && s.answerCard.inField);
  expect(s.answerCard).toMatchObject({ title: "flaky 2", status: "Done", titleButton: { text: "flaky 2", dot: null } });
  await hush.capture("ask-chat-title");
  // The search field takes the keys: Down walks the rows and Return opens the selected one.
  s = await hush.chatList();
  expect(s.answerCard.historyMenu.search.focused).toBe(true);
  await hush.key("down");
  await hush.waitFor("the first row selected", s => agent(s, "ask:5")?.selected && !agent(s, "ask:4").selected);
  await hush.key("down");
  await hush.waitFor("the second row selected", s => agent(s, "ask:4")?.selected && !agent(s, "ask:5").selected);
  await hush.key("return");
  s = await hush.waitFor("the selected chat open", s => s.answerCard.historyMenu === null && s.answerCard.run === "ask:4" && s.answerCard.inField);
  // Escape closes the dropdown, and a second Escape hands the keys back to the page.
  s = await hush.chatList();
  await hush.key("escape");
  s = await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null && !s.responder.inPage);
  expect(s.answerCard).toMatchObject({ open: true, run: "ask:4" });
  await hush.key("escape");
  s = await hush.waitFor("the keys back in the page", s => s.responder.inPage);
  // Search keeps the rows whose title holds every typed word, in any case, and a click outside closes the dropdown.
  s = await hush.chatList();
  await hush.type("FLAKY");
  s = await hush.waitFor("the search's one row", s => s.answerCard.historyMenu?.search.text === "FLAKY" && names(s).join() === "ask:4");
  expect(s.answerCard.historyMenu.groups.map((g: any) => [g.title, g.rows.length])).toEqual([["Today", 1]]);
  await hush.capture("ask-history-search");
  await hush.type(" task");
  s = await hush.waitFor("the search's no rows", s => s.answerCard.historyMenu?.search.text === "FLAKY task" && names(s).length === 0);
  expect(s.answerCard.historyMenu.groups).toEqual([]);
  expect(s.answerCard.historyMenu.empty).toBe("No chats match");
  await hush.capture("ask-history-search-none");
  await hush.key("a", "cmd");
  await hush.key("delete");
  s = await hush.waitFor("the search cleared", s => s.answerCard.historyMenu?.search.text === "" && names(s).length === 2);
  await hush.click(s.answerCard.panel.x + s.answerCard.panel.w - 10, s.answerCard.panel.y + 200);
  s = await hush.waitFor("a click in the chat closes the dropdown", s => s.answerCard.historyMenu === null && s.answerCard.open);
  // A tab switch closes the dropdown, and so does closing the panel.
  s = await hush.chatList();
  await switchTab();
  s = await hush.waitFor("the tab switch closed the dropdown", s => s.page?.title === "Second" && s.answerCard.historyMenu === null);
  await switchTab();
  s = await hush.waitFor("back on Hello", s => s.page?.title === "Hello");
  s = await hush.chatList();
  await hush.key("e", "cmd");
  s = await hush.waitFor("the panel closed the dropdown", s => !s.answerCard.open && s.answerCard.historyMenu === null);
  await hush.key("e", "cmd");
  s = await hush.waitFor("the panel open again", s => s.answerCard.open && s.answerCard.run === "ask:4");
  // Clear drops the finished chat and keeps the running one, and hides with nothing left to clear.
  s = await hush.chatList();
  // A closed dropdown lets go of its old selection and hover, so the next open starts clean.
  expect(s.answerCard.historyMenu.groups.flatMap((g: any) => g.rows).every((r: any) => !r.selected && !r.hovering)).toBe(true);
  await hush.hover(...center(s.answerCard.historyMenu.clear));
  expect((await hush.state()).lit).toEqual(["Clear finished chats"]);
  // Clear spares a pinned chat, so a chat the user kept through a launch survives the footer too.
  await hush.chatMenu("ask:4", "Pin");
  s = await hush.waitFor("ask:4 under Pinned", s => s.answerCard.historyMenu?.groups[0]?.title === "Pinned");
  await hush.chatMenu("ask:5", "Stop");
  s = await hush.waitFor("t5 stopped", s => run(s, "ask:5")?.state === "stopped" && s.tasks.length === 0 && s.lends.length === 0
    && s.answerCard.historyMenu?.clear != null);
  await hush.click(...center(s.answerCard.historyMenu.clear));
  s = await hush.waitFor("the finished chat spared", s => !run(s, "ask:5") && run(s, "ask:4")
    && s.answerCard.historyMenu?.groups[0]?.title === "Pinned");
  expect(names(s)).toEqual(["ask:4"]);
  expect(s.answerCard.historyMenu.clear).toBeNull();
  await hush.chatMenu("ask:4", "Unpin");
  s = await hush.waitFor("ask:4 unpinned", s => s.answerCard.historyMenu?.groups[0]?.title === "Today"
    && s.answerCard.historyMenu?.clear != null);
  // The last chat cleared, the dropdown closes and the panel goes back to the tab's empty state.
  await hush.click(...center(s.answerCard.historyMenu.clear));
  s = await hush.waitFor("the dropdown gone", s => s.runs.length === 0 && s.answerCard.historyMenu === null);
  expect(s.answerCard).toMatchObject({ title: "New chat", status: "New chat", empty: { heading: "Ask about this page" } });
  // The hidden search field let go of the keys, so the composer has them.
  expect(s.answerCard.inField).toBe(true);
  // The button's trip belongs to the chat it was pressed in, so another tab's chat shown midway keeps the place it was read at.
  const tall = async () => {
    await hush.type(`say ${lines.join("\\n")}`);
    await hush.key("return");
    await hush.waitFor("a tall answer", s => s.answerCard.turns[0]?.state === "done" && s.lends.length === 0 && s.answerCard.inField);
    await hush.wheel(x, y, 0, { dy: 3, count: 3 });
    return hush.waitFor("the tall answer scrolled up", s => s.answerCard.jump !== null);
  };
  const kept = await tall();
  await switchTab();
  s = await hush.waitFor("Second's empty panel", s => s.page?.title === "Second" && s.answerCard.empty != null);
  await hush.click(...center(s.answerCard.field));
  await hush.waitFor("Second's field", s => s.answerCard.inField);
  const left = await tall();
  await midway();
  await switchTab();
  await hush.waitFor("Hello's tall chat", s => s.answerCard.run === kept.answerCard.run);
  await hush.call("debug.motion", { advance: 1 });
  await hush.call("debug.motion", { freeze: false });
  s = await hush.state();
  expect(scroll(s)).toMatchObject({ top: scroll(kept).top, jumping: false, following: false });
  await remove(left.answerCard.run);
  await remove(kept.answerCard.run);
  await closePanel();
}));

test("a chat acts in the tab the user asked from behind a glow and a pill, the user's own click, key, paste and reload there change nothing until Take over, their click on the outlined control is the OK, the chat's next step waits for Hand back, a follow-up acts again until the pill's Stop, and a stop while an OK waits leaves no outline", async () => {
  await hush.newTab(fixtures.url("/todo"));
  let s = await hush.waitFor("the to-do tab", s => s.page?.title === "To do" && !s.page.loading);
  await hush.key("e", "cmd");
  s = await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  // A pick on a panel with no chat has no chat to change, so the chat the user starts next runs on it from its first turn.
  await hush.menu(...center(s.answerCard.model.frame), "Haiku");
  s = await hush.waitFor("the Haiku pick", s => s.answerCard.model?.title === "Haiku" && s.answerCard.inField);
  await hush.menu(...center(s.answerCard.model.frame), "Effort > Low");
  s = await hush.waitFor("the Low pick", s => s.answerCard.model?.effort === "low" && s.answerCard.inField);
  await hush.call("debug.motion", { clear: true });
  await hush.type("drive");
  await hush.key("return");
  s = await hush.waitFor("Claude working in the tab", s => s.drives.length === 1 && s.lends[0]?.drive === "driving"
    && s.lends[0]?.doing === "Adding milk to the list");
  const chat = s.runs.at(-1).name;
  const first = launched(Number(chat.split(":")[1])).argv;
  expect(first[first.indexOf("--model") + 1]).toBe("haiku");
  expect(first[first.indexOf("--effort") + 1]).toBe("low");
  expect(s.answerCard.model.title).toBe("Haiku");
  expect(s.answerCard.model.effort).toBe("low");
  const lend = s.lends[0].name;
  const tab = s.lends[0].tab;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  expect(s.lends).toEqual([{ name: lend, space: "general", tab, page: true, mode: "read", driver: chat, drive: "driving", waiting: false,
                             doing: "Adding milk to the list" }]);
  // The glow covers the page and the pill sits at its bottom center.
  const page = s.drives[0].frame;
  expect(s.drives[0]).toMatchObject({ lend, frame: s.panes[0].frame, edge: "#D97757", glows: true, title: "Claude is working in this tab",
    detail: "Take over to click or type", hint: false, button: { title: "Take over", lit: false }, stop: { title: "Stop" } });
  expect(s.tips).toContainEqual(["Take over", "Take over ⇧⌘L"]);
  expect(Math.abs(s.drives[0].pill.x + s.drives[0].pill.w / 2 - (page.x + page.w / 2))).toBeLessThanOrEqual(1);
  expect(s.drives[0].pill.y + s.drives[0].pill.h).toBe(page.y + page.h - 16);
  expect(s.motion.filter((m: any) => m.view === "drive")).toEqual([{ view: "drive", kind: "enter", duration: 0.18, scale: 0.95, reduced: false }]);
  // The badge says Claude acts there, and the user's own Allow Claude to Act stays off.
  expect((row(s, tab) as any).lent).toBe("Claude can act");
  // The row shows Claude's line in its title's place, and its tooltip keeps the title.
  expect(row(s, tab) as any).toMatchObject({ doing: "Claude: Adding milk to the list", title: "To do" });
  expect((row(s, tab) as any).tip).toBe("To do\nClaude: Adding milk to the list");
  await hush.capture("ask-driving");
  // The glow's blur is drawn once, since a blur over the whole page on every frame of a resize would stutter.
  s = await hush.state();
  const drawn = s.drives[0].glowDraws;
  expect(drawn).toBeGreaterThan(0);
  const size = s.window.frame;
  await hush.call("debug.windowSize", { width: size.w - 120, height: size.h });
  await hush.waitFor("a narrower page", s => s.drives[0]?.frame.w < page.w);
  // A view draws on the next display pass, so the count is read after one.
  await Bun.sleep(300);
  expect((await hush.state()).drives[0].glowDraws).toBe(drawn);
  await hush.call("debug.windowSize", { width: size.w, height: size.h });
  await hush.waitFor("the page back", s => s.drives[0]?.frame.w === page.w);
  // Find and a click in the sidebar are about the user's own window, so they still work.
  await hush.key("f", "cmd");
  await hush.waitFor("the find bar", s => s.find?.shown);
  await hush.key("escape");
  await hush.click(...center(row(await hush.state(), tab).frame));
  s = await hush.state();
  expect(s.lends[0].drive).toBe("driving");
  // The page hears only the user's scroll. Their click, key, paste and reload each say how to take the tab over.
  const heard = async () => (await hush.call("debug.eval", { js: "return window.heard" }) as any).value as string[] | null;
  await hush.call("debug.eval", { js: `window.heard = [];
    for (const kind of ["mousedown", "keydown", "paste", "wheel"]) addEventListener(kind, event => { window.heard.push(event.type); }, true);
    return 1` });
  const pill = s.drives[0].pill;
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.3);
  s = await hush.waitFor("the hint on the pill", s => s.drives[0]?.hint === true);
  expect(s.drives[0]).toMatchObject({ title: "Claude has this tab", detail: "Take over to click or type", pill,
    button: { title: "Take over", lit: true }, said: "Claude has this tab. Take over to click or type." });
  await hush.capture("ask-driving-hint");
  await hush.type("x");
  await hush.key("v", "cmd");
  await hush.key("r", "cmd");
  await hush.wheel(page.x + page.w / 2, page.y + page.h * 0.3, 0, { dy: -10, count: 3 });
  const scrolled = performance.now() + 5000;
  while ((await heard())?.length === 0 && performance.now() < scrolled) await Bun.sleep(50);
  expect([...new Set(await heard())]).toEqual(["wheel"]);
  s = await hush.waitFor("the pill's own words back", s => s.drives[0]?.hint === false, 8000);
  expect(s.drives[0]).toMatchObject({ title: "Claude is working in this tab", pill, button: { title: "Take over", lit: false } });
  expect(s.lends[0].drive).toBe("driving");

  // Claude asks before the send: the pill names it with Reject alone, and a click beside the control changes nothing.
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("Claude asking the user's OK", s => s.lends[0]?.drive === "asking" && s.drives[0]?.button.title === "Reject");
  expect(s.drives[0]).toMatchObject({ title: "Send the list", detail: "Click the outlined control in the page to do it.", glows: true, stop: null });
  expect(s.notifications).toEqual([{ run: chat, title: "Claude wants your OK", subtitle: "drive", body: "Send the list" }]);
  expect((row(s, tab) as any).lent).toBe("Claude wants your OK");
  expect(s.toolbar.ask.dot).toBe("orange");
  await hush.capture("ask-driving-ok");
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.3);
  expect((await hush.state()).lends[0].drive).toBe("asking");
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.75);
  s = await hush.waitFor("the user's OK sent the list", s => s.page?.title === "Sent: milk" && s.lends[0]?.drive === "driving"
    && s.drives[0]?.button.title === "Take over" && existsSync(join(dir, "approve.json")));
  expect(JSON.parse(readFileSync(join(dir, "approve.json"), "utf8"))).toStartWith("approved");
  expect(s.notifications).toEqual([]);
  s = await hush.waitFor("the user's OK in the chat", s => run(s, chat)?.live === "You approved");

  // The user takes the tab over from the pill: the glow goes, the pill stays where it was, and the page has their keys.
  await hush.click(...center(s.drives[0].button.frame));
  s = await hush.waitFor("the tab taken over", s => s.lends[0]?.drive === "taken" && s.drives[0]?.button.title === "Hand back");
  expect(s.drives[0]).toMatchObject({ glows: false, title: "You have this tab", detail: "Hand it back when you're done", pill,
    button: { title: "Hand back", lit: true, fill: null }, stop: { title: "Stop" }, said: "You have this tab." });
  expect(s.tips).toContainEqual(["Hand back", "Hand back ⇧⌘L"]);
  expect(s.toast?.shown).toBeFalsy();
  expect((row(s, tab) as any).lent).toBe("Claude can read");
  expect(s.lends[0].doing).toBeNull();
  expect(row(s, tab) as any).toMatchObject({ doing: null, tip: null });
  expect(run(s, chat).state).toBe("running");
  expect(s.answerCard).toMatchObject({ status: "You have the page", placeholder: "Claude is working" });
  await hush.capture("ask-taken-over");
  await hush.call("debug.eval", { js: `addEventListener("keydown", event => { document.title = "typed " + event.key; }, { once: true }); return 1` });
  await hush.type("y");
  await hush.waitFor("the user's key in the page", s => s.page?.title === "typed y");

  // Claude's next step waits for the hand back, and a user on another tab hears of it once.
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("Claude waiting for the tab", s => s.lends[0]?.waiting === true && s.drives[0]?.detail === "Claude is waiting for it");
  expect(s.drives[0]).toMatchObject({ title: "You have this tab", pill, button: { title: "Hand back", lit: true, fill: "systemOrangeColor" },
    said: "Claude is waiting for this tab." });
  expect(row(s, tab) as any).toMatchObject({ lent: "Claude is waiting for you", lentTip: "Claude is waiting for you", label: "typed y, Claude is waiting for you" });
  expect(s.toolbar.ask.dot).toBe("orange");
  expect(s.answerCard.placeholder).toBe("Claude is waiting for you");
  expect(s.notifications).toEqual([]);
  await hush.capture("ask-waiting");
  await hush.newTab(fixtures.url("/hello"));
  s = await hush.waitFor("the notice for the other tab", s => s.notifications.length > 0 && s.drives.length === 0);
  expect(s.notifications).toEqual([{ run: chat, title: "Claude is waiting for you", subtitle: "drive", body: "Hand the tab back when you're done with it." }]);
  await hush.click(...center(row(s, tab).frame));
  await hush.waitFor("the tab the user has", s => s.drives[0]?.title === "You have this tab");

  // Hand back lets the step go, and Claude reads the page again before it does anything.
  await hush.call("debug.motion", { clear: true });
  await hush.key("l", "cmd", "shift");
  s = await hush.waitFor("the chat's answer", s => run(s, chat)?.state === "done" && s.lends.length === 0);
  expect(run(s, chat).answer).toBe("Stopped there, handed_back: the user had this page and handed it back, so nothing ran");
  expect(s.notifications.filter((n: any) => n.title === "Claude is waiting for you")).toEqual([]);
  expect(s.motion.filter((m: any) => m.view === "drive")).toEqual([{ view: "drive", kind: "exit", duration: 0.15, scale: null, reduced: false }]);
  expect(run(s, chat).script).toBeNull();
  // A chat that acted in the tab saves no script, and its newest done turn ends at the action row with no line under it.
  s = await hush.waitFor("the action row", s => s.answerCard.turns.at(-1)?.actions?.shown === true);
  expect(s.answerCard.rendered).not.toContain("No Repeat");
  await hush.capture("ask-acted-actions");

  // A follow-up starts over, so Claude acts in the tab again, and the pill's Stop is the chat's Stop.
  await hush.waitFor("the field for a follow-up", s => s.answerCard.run === chat && s.answerCard.canSend !== false && s.answerCard.field != null);
  await hush.click(...center((await hush.state()).answerCard.field));
  await hush.type("drive stay");
  await hush.key("return");
  s = await hush.waitFor("Claude working in the tab again", s => s.drives.length === 1 && s.lends[0]?.drive === "driving");
  const { pid } = launched(Number(chat.split(":")[1]));
  await hush.click(...center(s.drives[0].stop.frame));
  s = await hush.waitFor("the chat stopped from the pill", s => run(s, chat)?.state === "stopped" && s.lends.length === 0 && s.drives.length === 0);
  const end = performance.now() + 5000;
  while (alive(pid) && performance.now() < end) await Bun.sleep(100);
  expect(alive(pid)).toBe(false);

  // The shortcut takes the tab over and hands it back, and the chat's own Stop ends the turn while the user has it.
  await hush.click(...center((await hush.state()).answerCard.field));
  await hush.type("drive stay");
  await hush.key("return");
  await hush.waitFor("Claude working in the tab a third time", s => s.drives.length === 1 && s.lends[0]?.drive === "driving");
  // The size bar's strip and the margin around its frame are the user's tool, so a click there gives no hint.
  await hush.key("r", "ctrl", "cmd");
  s = await hush.waitFor("the size bar over the driven tab", s => s.screenBar != null);
  const shown = (await hush.listPages()).find((p: any) => p.tab === s.tabs.general.active).screen.shown;
  await hush.click(s.screenBar.frame.x + 6, s.screenBar.frame.y + s.screenBar.frame.h / 2);
  await hush.click(shown.x - 30, shown.y + 100);
  await Bun.sleep(400);
  s = await hush.state();
  expect(s.lends[0].drive).toBe("driving");
  expect(s.drives[0].hint).toBe(false);
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.3);
  await hush.waitFor("the hint inside the frame", s => s.drives[0]?.hint === true && s.lends[0]?.drive === "driving");
  await hush.key("r", "ctrl", "cmd");
  await hush.waitFor("the size bar gone", s => s.screenBar == null);
  expect((await hush.mainMenu("Tabs")).items).toContain("Take Over from Claude");
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the tab taken over by the shortcut", s => s.lends[0]?.drive === "taken" && s.drives[0]?.title === "You have this tab");
  expect((await hush.mainMenu("Tabs")).items).toContain("Hand Back to Claude");
  await hush.key("l", "cmd", "shift");
  s = await hush.waitFor("the tab handed back by the shortcut", s => s.lends[0]?.drive === "driving" && s.drives[0]?.glows === true);
  await hush.menu(...center(row(s, tab).frame), "Take Over from Claude");
  s = await hush.waitFor("the tab taken over from its row", s => s.lends[0]?.drive === "taken" && s.answerCard.send.stop);
  await hush.click(...center(s.answerCard.send.frame));
  await hush.waitFor("the chat stopped while the user has the tab", s => run(s, chat)?.state === "stopped" && s.lends.length === 0 && s.drives.length === 0);

  // Reject on the pill answers the ask and leaves Claude working, and a chat stopped while an OK waits leaves no outline behind.
  await hush.click(...center((await hush.state()).answerCard.field));
  await hush.type("drive twice");
  await hush.key("return");
  s = await hush.waitFor("Claude asking again", s => s.lends[0]?.drive === "asking" && s.drives[0]?.button.title === "Reject");
  await hush.click(...center(s.drives[0].button.frame));
  await hush.waitFor("the rejected ask", () => existsSync(join(dir, "reject.json")));
  expect(JSON.parse(readFileSync(join(dir, "reject.json"), "utf8"))).toStartWith("rejected");
  // The card redraws up to 50 ms after the run, so the check waits on the card's own steps.
  s = await hush.waitFor("the user's no in the chat", s => s.answerCard.turns.at(-1)?.steps.at(-1) === "You rejected");
  expect(s.answerCard.turns.at(-1).steps.slice(-2)).toEqual(["Waiting for your approval", "You rejected"]);
  expect(run(s, chat)?.live).toBe("You rejected");
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("Claude asking once more", s => s.lends[0]?.drive === "asking" && s.answerCard.send.stop);
  await hush.click(...center(s.answerCard.send.frame));
  await hush.waitFor("the chat stopped", s => run(s, chat)?.state === "stopped" && s.lends.length === 0 && s.drives.length === 0);
  await hush.key("l", "cmd", "shift");
  s = await hush.waitFor("the tab lent by hand", s => s.lends.length === 1 && s.lends[0].driver == null);
  await hush.menu(...center(row(s, tab).frame), "Allow Claude to Act");
  s = await hush.waitFor("actions on", s => s.lends[0]?.mode === "actions");
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const styles = await mcp.tool("execute", { task: s.lends[0].name,
    code: "return await page.evaluate(() => [...document.querySelectorAll('button')].map(b => b.style.outline).join('|') + '/' + document.querySelectorAll('[data-hush-stage]').length)" });
  expect(styles.text).toStartWith("value: |/0");
  expect(await mcp.close()).toBe(0);
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend gone", s => s.lends.length === 0);
  // The pick stays for the chats the user starts later.
  s = await remove(chat);
  expect(s.answerCard).toMatchObject({ run: null, model: { title: "Haiku" } });
  expect(s.answerCard.empty).not.toBeNull();
  // A question with line breaks titles its chat on one line, in the header and in the title's dropdown.
  await hush.click(...center(s.answerCard.field));
  await hush.waitFor("the empty panel's field", s => s.answerCard.inField);
  const lines = "say One\n\ntwo";
  await hush.type("say One");
  await hush.key("return", "shift");
  await hush.key("return", "shift");
  await hush.type("two");
  await hush.waitFor("three lines in the field", s => s.answerCard.text === lines);
  await hush.key("return");
  s = await hush.waitFor("the chat asked in three lines", s => s.answerCard.run != null && s.answerCard.turns[0]?.state === "done"
    && s.lends.length === 0);
  const asked = s.answerCard.run;
  expect(s.answerCard.turns[0]).toMatchObject({ question: lines, answer: "One\n\ntwo" });
  expect(run(s, asked).job).toBe(lines);
  expect(s.answerCard.title).toBe("say One two");
  await hush.capture("ask-lines-header");
  s = await hush.chatList();
  expect(agent(s, asked)).toMatchObject({ title: "say One two", frame: { h: 30 } });
  await hush.capture("ask-lines-row");
  s = await remove(asked);
  await closePanel();
});

// Claude runs the code in the shown tab and stays at work there, so a test can try what the user's own hands still do around it.
async function driven(code: string) {
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type(`drive run ${code}`);
  await hush.key("return");
  const s = await hush.waitFor("Claude at work in the tab", s => s.drives.length === 1 && s.lends[0]?.drive === "driving");
  return s.runs.at(-1).name as string;
}

async function stopped(chat: string) {
  await hush.click(...center((await hush.state()).drives[0].stop.frame));
  await hush.waitFor("the chat stopped", s => run(s, chat)?.state === "stopped" && s.lends.length === 0 && s.drives.length === 0);
  await remove(chat);
  await closePanel();
}

const letter = async () => (await hush.call("debug.eval", { js: "return document.querySelector('textarea').value" }) as any).value as string;
const lettered = async (what: string, test: (text: string) => boolean) => {
  const end = performance.now() + 5000;
  while (!test(await letter())) {
    if (performance.now() > end) throw new Error(`the letter never read ${what}, it reads ${JSON.stringify(await letter())}`);
    await Bun.sleep(50);
  }
};

test("undo and redo from a field outside the page never reach the page, whether Claude or the user typed there", async () => {
  await hush.newTab(fixtures.url("/compose"));
  await hush.waitFor("the letter", s => s.page?.title === "Compose" && !s.page.loading);
  const chat = await driven(`await page.locator("textarea").click(); await page.keyboard.type("Dear")`);
  await lettered("Dear", text => text === "Dear");
  const outside = async (text: string) => {
    for (const shift of [[], ["shift"]] as "shift"[][]) {
      await hush.key("z", "cmd", ...shift);
      await Bun.sleep(300);
      expect(await letter()).toBe(text);
    }
  };
  await hush.waitFor("the keyboard in the chat's answer", s => s.responder.class === "AnswerText");
  await outside("Dear");
  await hush.key("l", "cmd");
  await hush.waitFor("the address field", s => s.responder.inAddress);
  await outside("Dear");
  // In the page itself they work as ever once the user has it.
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the tab taken over", s => s.lends[0]?.drive === "taken" && s.responder.inPage);
  await hush.type("!");
  await lettered("the user's own key", text => text === "Dear!");
  await hush.key("z", "cmd");
  await lettered("an undo", text => text !== "Dear!");
  await hush.key("z", "cmd", "shift");
  await lettered("a redo", text => text === "Dear!");
  await hush.key("l", "cmd");
  await hush.waitFor("the address field again", s => s.responder.inAddress);
  await outside("Dear!");
  await stopped(chat);
  await hush.key("w", "cmd");
});

test("a page that prints by itself leaves the address the user is typing", async () => {
  await hush.newTab(fixtures.url("/compose"));
  await hush.waitFor("the letter", s => s.page?.title === "Compose" && !s.page.loading);
  const chat = await driven("return 1");
  await hush.key("l", "cmd");
  await hush.waitFor("the address field", s => s.responder.inAddress);
  await hush.type("half");
  await hush.call("debug.eval", { js: "setTimeout(() => print(), 50); return 1" });
  let s = await hush.waitFor("the page's own print", s => s.webDialog.shown?.preview?.pages > 0);
  expect([s.address, s.responder.inAddress]).toEqual(["half", true]);
  await hush.click(...center(s.webDialog.shown.preview.buttons.find((b: any) => b.title === "Cancel").frame));
  s = await hush.waitFor("the page's print gone", s => s.webDialog.shown === null);
  expect([s.address, s.responder.inAddress]).toEqual(["half", true]);
  await stopped(chat);
  await hush.key("w", "cmd");
});

test("the end of the user's own print hands a page Claude drives no keys", async () => {
  await hush.newTab(fixtures.url("/compose"));
  await hush.waitFor("the letter", s => s.page?.title === "Compose" && !s.page.loading);
  const chat = await driven(`await page.locator("textarea").fill("Dear")`);
  await lettered("Dear", text => text === "Dear");
  await hush.key("p", "cmd");
  await hush.waitFor("the user's print", s => s.webDialog.shown?.preview?.pages > 0 && s.responder.inDialog);
  await hush.key("escape");
  await hush.waitFor("the user's print gone", s => s.webDialog.shown === null);
  await hush.type("x");
  await Bun.sleep(300);
  expect(await letter()).toBe("Dear");
  expect((await hush.state()).lends[0].drive).toBe("driving");
  await stopped(chat);
  await hush.key("w", "cmd");
});

test("Escape leaves full screen in a tab a chat drives", async () => {
  await hush.newTab(fixtures.url("/fullscreen"));
  await hush.waitFor("the full screen page", s => s.page?.url === fixtures.url("/fullscreen") && !s.page.loading);
  const chat = await driven(`await page.getByRole("button").click()`);
  await hush.waitFor("the page full screen", s => s.fullScreen.tab !== null);
  await hush.key("escape");
  const s = await hush.waitFor("full screen over", s => s.fullScreen.tab === null);
  expect(s.lends[0].drive).toBe("driving");
  await stopped(chat);
  await hush.key("w", "cmd");
});

test("Back to Pinned URL on a tab a chat drives shows the tab with the hint and loads nothing", async () => {
  await hush.newTab(fixtures.url("/second"));
  let s = await hush.waitFor("Second", s => s.page?.title === "Second" && !s.page.loading);
  const tab = s.tabs.general.active;
  await hush.menu(...center(row(s, tab).frame), "Pin Tab");
  await hush.waitFor("the pinned tab", s => s.tabs.general.pinned.some((t: any) => t.id === tab));
  await hush.open(fixtures.url("/compose"));
  await hush.waitFor("the pinned tab away", s => s.page?.title === "Compose" && !s.page.loading && (row(s, tab) as any).home !== null);
  const chat = await driven("return 1");
  await hush.menu(...center(row(await hush.state(), tab).frame), "Back to Pinned URL");
  s = await hush.waitFor("the hint", s => s.drives[0]?.hint === true);
  expect([s.page.title, s.page.loading, s.lends[0].drive]).toEqual(["Compose", false, "driving"]);
  await hush.newTab(fixtures.url("/hello"));
  s = await hush.waitFor("another tab", s => s.page?.title === "Hello" && !s.page.loading && s.drives.length === 0);
  const other = s.tabs.general.active;
  await hush.click(...center((row(s, tab) as any).home));
  s = await hush.waitFor("the driven tab with the hint", s => s.tabs.general.active === tab && s.drives[0]?.hint === true);
  expect([s.page.title, s.page.loading, s.lends[0].drive]).toEqual(["Compose", false, "driving"]);
  await stopped(chat);
  await hush.menu(...center(row(await hush.state(), other).frame), "Close Tab");
  await hush.waitFor("the other tab closed", s => !s.tabs.general.open.some((t: any) => t.id === other));
  await hush.menu(...center(row(await hush.state(), tab).frame), "Unpin Tab");
  await hush.waitFor("the tab open again", s => s.tabs.general.open.some((t: any) => t.id === tab));
  await hush.key("w", "cmd");
});

test("a page that hangs while a chat drives it takes the user's click on Reload", async () => {
  await hush.newTab(fixtures.url("/hang"));
  await hush.waitFor("the hanging page", s => s.page?.title === "Hang" && !s.page.loading);
  const chat = await driven(`await page.locator("#box").click(); await page.keyboard.press("h")`);
  let s = await hush.waitFor("the prompt", s => s.hung !== null, 25000);
  await hush.click(...center(s.hung.reload));
  s = await hush.waitFor("the page reloaded", s => s.hung === null && s.page?.title === "Hang" && !s.page.loading);
  expect(s.lends[0].drive).toBe("driving");
  await stopped(chat);
  await hush.key("w", "cmd");
});

test("the pill moves to the page's top while an OK waits on a control it would cover, and Reject says what Claude asked", async () => {
  await hush.newTab(fixtures.url("/compose"));
  await hush.waitFor("the letter", s => s.page?.title === "Compose" && !s.page.loading);
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type("drive shadow");
  await hush.key("return");
  let s = await hush.waitFor("Claude asking the user's OK", s => s.lends[0]?.drive === "asking" && s.drives[0]?.button.title === "Reject");
  const chat = s.runs.at(-1).name;
  const page = s.drives[0].frame;
  await hush.capture("ask-pill-top");
  // A narrow pane shows only the button, so its tooltip has the ask's words.
  expect(s.tips).toContainEqual(["Reject", "Claude wants your OK: Send it\nClick the outlined control in the page to do it."]);
  expect(s.drives[0].pill.y).toBe(page.y + 16);
  // Send reaches down to where the pill sits otherwise.
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.94);
  s = await hush.waitFor("the user's OK sent it", s => s.page?.title.startsWith("Sent") && s.lends[0]?.drive === "driving");
  expect(s.drives[0].pill.y + s.drives[0].pill.h).toBe(page.y + page.h - 16);
  await stopped(chat);
  await hush.key("w", "cmd");
});

// A click never leaves its document, so an OK on a control in a frame from another site arms in that frame of the user's tab.
for (const [where, path, shot] of [
  ["a frame from another site", "/checkout?pay.test", "ask-driving-frame-ok"],
  ["a third site's frame inside another's", "/checkout?wrap.test,pay.test", "ask-driving-nested-ok"],
] as const) test(`a chat's OK on a control in ${where} takes the user's click there, and the frame's own script clicks approve nothing`, async () => {
  await hush.newTab(fixtures.url(path));
  let s = await hush.waitFor("the checkout tab", s => s.page?.title === "Checkout" && !s.page.loading);
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type("drive frame");
  await hush.key("return");
  s = await hush.waitFor("Claude asking the user's OK in the frame", s => s.lends[0]?.drive === "asking" && s.drives[0]?.button.title === "Reject");
  const chat = s.runs.at(-1).name;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  expect(s.drives[0]).toMatchObject({ title: "Pay the fee", detail: "Click the outlined control in the page to do it." });
  await hush.waitFor("the frame's script clicks", s => s.page?.title === "Checkout, script clicked, outline at -5px");
  await Bun.sleep(300);
  expect((await hush.state()).lends[0].drive).toBe("asking");
  expect(existsSync(join(dir, "approve.json"))).toBe(false);
  await hush.capture(shot);
  const page = s.drives[0].frame;
  // The frame reaches down to where the pill sits, so the pill waits at the top.
  expect(s.drives[0].pill.y).toBe(page.y + 16);
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.75);
  await hush.waitFor("the user's OK paid", s => s.page?.title === "Paid, Checkout, script clicked, outline at -5px" && existsSync(join(dir, "approve.json")));
  expect(JSON.parse(readFileSync(join(dir, "approve.json"), "utf8"))).toStartWith("approved");
  await hush.waitFor("the chat's answer", s => run(s, chat)?.state === "done" && s.lends.length === 0);
  await remove(chat);
  await closePanel();
  await hush.key("w", "cmd");
  await hush.waitFor("the checkout tab closed", s => !s.tabs.general.open.some((t: any) => t.url.includes("/checkout")));
});

test("a chat's OK asked again after its wait ran out reads the click the user already made", async () => {
  await hush.newTab(fixtures.url("/todo"));
  let s = await hush.waitFor("the to-do tab", s => s.page?.title === "To do" && !s.page.loading);
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type("drive late");
  await hush.key("return");
  s = await hush.waitFor("Claude asking the user's OK", s => s.lends[0]?.drive === "asking" && s.drives[0]?.button.title === "Reject");
  const chat = s.runs.at(-1).name;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  const read = (file: string) => JSON.parse(readFileSync(join(dir, file), "utf8"));
  await hush.waitFor("the wait that ran out", () => existsSync(join(dir, "pending.json")));
  expect(read("pending.json")).toStartWith("approval_pending: ");
  const page = s.drives[0].frame;
  await hush.click(page.x + page.w / 2, page.y + page.h * 0.75);
  await hush.waitFor("the user's OK sent the list", s => s.page?.title.startsWith("Sent"));
  writeFileSync(join(dir, "go"), "");
  await hush.waitFor("the repeated ask's answer", () => existsSync(join(dir, "approve.json")));
  expect(read("approve.json")).toStartWith("approved: the user clicked it: Send the list");
  await hush.waitFor("the chat's answer", s => run(s, chat)?.state === "done" && s.lends.length === 0);
  await remove(chat);
  await closePanel();
  await hush.key("w", "cmd");
});

// The outline sits on a control in an open shadow root, which a sweep of the document alone never reaches.
// WebKit's public script calls run as a click in the page, so the sweep that clears the outline must leave the page no activation.
test("a chat stopped while its OK waits on a control in an open shadow root leaves no outline and no activation on it", async () => {
  await hush.newTab(fixtures.url("/shadow?watch"));
  let s = await hush.waitFor("the shadow tab", s => s.page?.title === "Shadow" && !s.page.loading);
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type("drive shadow");
  await hush.key("return");
  s = await hush.waitFor("Claude asking the user's OK in the shadow root", s => s.lends[0]?.drive === "asking" && s.answerCard.send.stop
    && s.page?.title.startsWith("Shadow, marked, outline "));
  expect(s.page.title).not.toStartWith("Shadow, marked, outline none");
  const chat = s.runs.at(-1).name;
  // hush-agent's snapshot runs as a click, so the stop waits until the page's activation from it runs out.
  s = await hush.waitFor("the agent's activation run out", s => s.page?.title.startsWith("Shadow, marked, outline ") && !s.page.title.endsWith(", active"), 10000);
  await hush.click(...center(s.answerCard.send.frame));
  await hush.waitFor("the chat stopped", s => run(s, chat)?.state === "stopped" && s.lends.length === 0 && s.drives.length === 0);
  try {
    await hush.waitFor("the outline gone", s => s.page?.title === "Shadow, clear, outline none", 3000);
  } finally {
    await remove(chat);
    await closePanel();
    await hush.key("w", "cmd");
    await hush.waitFor("the shadow tab closed", s => !s.tabs.general.open.some((t: any) => t.url.includes("/shadow")));
  }
});

test("picked rows, a folder and the plus button add tabs to the shown tab's chat as chips, up to 8 with the chat's own, and a chip leaves by its X or with its tab", async () => {
  const tabs = (s: any) => s.tabs[s.space];
  const chips = (s: any) => s.answerCard.chips;
  const picked = (s: any) => s.sidebar.rows.filter((r: any) => r.picked).length;
  const made: string[] = [];
  let s: any;
  for (const [path, title] of [["/second?chips", "Second"], ["/third?chips", "Third"], ["/find?chips", "Find"]]) {
    await hush.newTab(fixtures.url(path));
    s = await hush.waitFor(`the ${title} tab`, s => s.page?.title === title && !s.page.loading && tabs(s).open.at(-1).url === fixtures.url(path));
    made.push(tabs(s).open.at(-1).id);
  }
  const [second, third, find] = made;
  expect(s.answerCard.open).toBe(false);
  const pages = s.counts.pages;

  // The row menu counts the shown tab with the picked rows, as Copy Links does, and the chat's own tab leads with no X.
  await hush.click(...center(row(s, second).frame), "left", 1, ["cmd"]);
  await hush.click(...center(row(s, third).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("two rows picked", s => picked(s) >= 2);
  const menu = await hush.menu(...center(row(s, second).frame), "Ask Claude About 3 Tabs");
  expect(menu.items.slice(0, 2)).toEqual(["Ask Claude About 3 Tabs", "Copy 3 Links"]);
  s = await hush.waitFor("the panel with three chips", s => s.answerCard.open && chips(s).length === 3 && s.answerCard.inField);
  expect(chips(s).map((c: any) => [c.tab, c.title, c.removable, c.titleShown, c.tip])).toEqual([
    [find, "Find", false, true, "Find"], [second, "Second", true, true, "Second"], [third, "Third", true, true, "Third"]]);
  expect(s.answerCard).toMatchObject({ run: null, tab: find, placeholder: "Ask about these tabs" });
  // The first question goes to every chip's tab, so the empty state says so and leaves the chips to name them.
  expect(s.answerCard.empty).toMatchObject({ heading: "Ask about these tabs",
                                             line: "Claude reads these tabs, and can act in them when you ask." });
  expect(picked(s)).toBe(0);
  // A pick that fits says nothing, and the toast still up is the last test's.
  expect(s.toast.text ?? "").not.toStartWith("Added");
  // The card sits 10 pt in from the panel, and its chips and the field's text start at 24, above the field.
  const panel = s.answerCard.panel;
  expect(s.answerCard.composer).toMatchObject({ x: panel.x + 10, w: panel.w - 20 });
  expect(s.answerCard.composer.y + s.answerCard.composer.h).toBe(panel.y + panel.h - 10);
  // The field's cell draws its text 2 pt in, so its frame starts at 22 to line the text up at 24.
  expect(s.answerCard.field.x).toBe(panel.x + 22);
  for (const [i, chip] of chips(s).entries()) {
    expect(chip.frame).toMatchObject({ y: chips(s)[0].frame.y, h: 24 });
    expect(chip.frame.x).toBe(i === 0 ? panel.x + 24 : chips(s)[i - 1].frame.x + chips(s)[i - 1].frame.w + 4);
  }
  expect(chips(s)[0].frame.y + 24).toBeLessThan(s.answerCard.field.y);
  // The plus's box starts at 16 so its icon's hover fill reaches past the 24 edge, and the send circle ends at 24 inside.
  expect(s.answerCard.add).toEqual({ x: panel.x + 16, y: s.answerCard.send.frame.y, w: 28, h: 28 });
  expect(s.answerCard.add.y).toBeGreaterThan(s.answerCard.field.y + s.answerCard.field.h);
  expect(s.answerCard.send.frame.x + s.answerCard.send.frame.w).toBe(panel.x + panel.w - 24);
  expect(s.tips).toContainEqual(["Add Tab to Chat", "Add Tab to Chat"]);
  await hush.capture("ask-chips");

  // With no pick the key closes the panel as before, and the tabs wait with the tab until its first question.
  s = await closePanel();
  s = await openPanel();
  expect(chips(s).map((c: any) => c.tab)).toEqual([find, second, third]);

  // The X shows in the icon's place under the pointer, and the chat's own chip never shows one.
  await hush.hover(...center(chips(s)[0].frame));
  await hush.hover(...center(chips(s)[1].frame));
  s = await hush.waitFor("Second's X", s => chips(s)[1].close != null);
  expect(chips(s).map((c: any) => [c.hovering, c.close != null])).toEqual([[false, false], [true, true], [false, false]]);
  const field = s.answerCard.field;
  await hush.capture("ask-chip-hover");
  await hush.click(...center(chips(s)[1].close));
  s = await hush.waitFor("Second out of the chat", s => chips(s).length === 2);
  expect(chips(s).map((c: any) => c.tab)).toEqual([find, third]);
  expect(s.answerCard.field).toEqual(field);

  // The plus button's bar lists only this Space's tabs outside the chat, and Return adds the row.
  await hush.click(...center(s.answerCard.add));
  s = await hush.waitFor("the Add Tab to Chat bar", s => bar(s).shown && bar(s).inField && bar(s).placeholder === "Add Tab to Chat");
  expect(bar(s).rows.length).toBeGreaterThan(0);
  expect(bar(s).rows.every((r: any) => r.kind === "tab" && r.detail === "Add to chat")).toBe(true);
  const listed = bar(s).rows.map((r: any) => r.target.tab);
  expect(listed).toContain(second);
  expect(listed).not.toContain(find);
  expect(listed).not.toContain(third);
  expect(bar(s).footer.primary).toBe("Add to Chat");
  await hush.type("chips");
  s = await hush.waitFor("the one tab left with chips in its address", s => bar(s).answered === "chips" && bar(s).rows.length === 1);
  expect(bar(s).rows[0]).toMatchObject({ kind: "tab", title: "Second", target: { tab: second }, fill: "selected" });
  await hush.capture("ask-chip-bar");
  await hush.key("return", "cmd");
  s = await hush.waitFor("the split refusal", s => s.toast.shown && s.toast.text === "This bar adds a tab to the chat");
  expect(bar(s).shown).toBe(true);
  await hush.key("return");
  s = await hush.waitFor("Second back in the chat", s => !bar(s).shown && chips(s).length === 3 && s.answerCard.inField);
  expect(chips(s).map((c: any) => c.tab)).toEqual([find, third, second]);
  expect(tabs(s).active).toBe(find);

  // A folder past the limit adds its first tabs in list order, and says how many it left out. No added tab loads for it.
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const short = (text: string) => text.match(/\[([0-9a-f]+)\]/)![1];
  const work = short((await mcp.tool("sidebar_add", { space: s.space, folder_name: "Reading" })).text);
  for (let i = 0; i < 9; i++) {
    await mcp.tool("sidebar_add", { space: s.space, url: fixtures.url(`/second?read${i}`), title: `Reading list ${i}`, folder: work });
  }
  await mcp.tool("sidebar_add", { space: s.space, folder_name: "Nothing yet" });
  expect(await mcp.close()).toBe(0);
  s = await hush.waitFor("the folders", s => tabs(s).folders.length === 2 && tabs(s).folders.find((f: any) => f.name === "Reading").items.length === 9);
  const reading = s.sidebar.folders.find((f: any) => f.title === "Reading");
  const nothing = s.sidebar.folders.find((f: any) => f.title === "Nothing yet");
  expect((await hush.menu(...center(nothing.frame), "Chat With Folder")).dim).toContain("Chat With Folder");
  expect((await hush.menu(...center(reading.frame), "Chat With Folder")).dim).not.toContain("Chat With Folder");
  s = await hush.waitFor("the chat full", s => chips(s).length === 8 && s.toast.shown && s.toast.text === "Added the first 5 of 9 tabs");
  expect(s.toast.icon).toBe("info.circle");
  expect(chips(s).slice(3).map((c: any) => c.title)).toEqual([0, 1, 2, 3, 4].map(i => `Reading list ${i}`));
  // Eight chips have no room for titles, so each is its icon with its title as the tooltip, and they stay inside the card.
  expect(chips(s).map((c: any) => [c.frame.w, c.titleShown])).toEqual(Array(8).fill([26, false]));
  expect(chips(s)[7].tip).toBe("Reading list 4");
  expect(s.answerCard.add.x).toBe(panel.x + 16);
  expect(tabs(s).pinned.filter((t: any) => t.title.startsWith("Reading list")).map((t: any) => t.loaded)).toEqual(Array(9).fill(false));
  expect(s.counts.pages).toBe(pages);
  // The muted line sits at the panel's left, above the composer, and wraps inside it, which the capture's clipped check holds.
  expect(s.answerCard.empty).toMatchObject({ heading: "Ask about these tabs" });
  const line = s.answerCard.empty.lineFrame;
  expect(line.x).toBe(panel.x + 24);
  expect(line.x + line.w).toBeLessThanOrEqual(panel.x + panel.w);
  expect(line.y + line.h).toBeLessThanOrEqual(s.answerCard.composer.y);
  await hush.capture("ask-chips-full");
  await hush.hover(...center(chips(s)[7].frame));
  s = await hush.waitFor("the last chip's X in its middle", s => chips(s)[7].close != null);
  expect(center(chips(s)[7].close)).toEqual(center(chips(s)[7].frame));
  await hush.hover(...center(s.answerCard.field));

  // A full chat's plus button says so and opens no bar.
  await hush.click(...center(s.answerCard.add));
  s = await hush.waitFor("the full note", s => s.toast.shown && s.toast.text === "A chat holds up to 8 tabs");
  expect(bar(s).shown).toBe(false);

  // The chat the question starts keeps the tabs, and a closed tab's chip goes with it while the chat shows.
  await hush.click(...center(s.answerCard.field));
  await hush.waitFor("the field", s => s.answerCard.inField);
  const held = s.counts.pages;
  await hush.type("say Read");
  await hush.key("return");
  s = await hush.waitFor("the chat's answer", s => s.answerCard.run != null && s.answerCard.turns[0]?.state === "done" && s.lends.length === 0);
  const chat = s.answerCard.run;
  expect(chips(s).length).toBe(8);
  // A tab that never loaded is lent with no page, so the turn names all seven added tabs and Return makes no page.
  expect(s.counts.pages).toBe(held);
  expect((launched(Number(chat.split(":")[1])).argv as string[]).join("\n").match(/^- lent-\d+: /gm)?.length).toBe(7);
  expect(s.answerCard.placeholder).toBe("Ask a follow-up");
  await hush.menu(...center(row(s, third).frame), "Close Tab");
  s = await hush.waitFor("Third's chip gone", s => chips(s).length === 7);
  expect(chips(s).map((c: any) => c.tab).slice(0, 2)).toEqual([find, second]);
  expect(run(s, chat).state).toBe("done");
  s = await remove(chat);
  await closePanel();
});

test("a chat's added tabs go to claude as read-only lends, a sleeping one wakes and one that never loaded gets its page only when claude reads it, each goes back as it was when the turn ends or stops unless the user showed it, and a follow-up lends them again", async () => {
  const tabs = (s: any) => s.tabs[s.space];
  const life = (s: any, id: string) => tabs(s).open.find((t: any) => t.id === id)?.life;
  const made: string[] = [];
  let s: any;
  for (const [path, title] of [["/second?reads", "Second"], ["/third?reads", "Third"], ["/find?reads", "Find"]]) {
    await hush.newTab(fixtures.url(path));
    s = await hush.waitFor(`the ${title} tab`, s => s.page?.title === title && !s.page.loading && tabs(s).open.at(-1).url === fixtures.url(path));
    made.push(tabs(s).open.at(-1).id);
  }
  const [second, third, find] = made;
  // The pinned tabs the chips test added never loaded, so the last one, whose row shows under the scrolled list's top, is the tab with no page.
  const unopened = tabs(s).pinned.find((t: any) => t.title === "Reading list 8");
  const pinned = (s: any) => tabs(s).pinned.find((t: any) => t.id === unopened.id);
  expect(unopened.loaded).toBe(false);
  expect((await hush.call("debug.sleep", { tab: third })).slept).toBe(true);
  s = await hush.waitFor("Third asleep", s => life(s, third) === "discarded");
  const pages = s.counts.pages;
  await hush.click(...center(row(s, unopened.id).frame), "left", 1, ["cmd"]);
  await hush.click(...center(row(s, second).frame), "left", 1, ["cmd"]);
  await hush.click(...center(row(s, third).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("three rows picked", s => s.sidebar.rows.filter((r: any) => r.picked).length >= 3);
  await hush.menu(...center(row(s, second).frame), "Ask Claude About 4 Tabs");
  s = await hush.waitFor("four chips", s => s.answerCard.open && s.answerCard.chips.length === 4 && s.answerCard.inField);
  expect(s.lends).toEqual([]);

  // Return lends each added tab as it is, so the sleeping one stays asleep and the one that never loaded gets no page.
  await hush.type("read");
  await hush.key("return");
  s = await hush.waitFor("the turn with its reads and the badge on the unopened row", s => s.answerCard.run != null &&
    run(s, s.answerCard.run)?.reads.length === 3 && s.sidebar.rows.find((r: any) => r.id === unopened.id)?.lent != null);
  const chat = s.answerCard.run;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  const own = run(s, chat).lend;
  const [fresh, awake, asleep] = run(s, chat).reads.map((r: any) => r.lend);
  expect(run(s, chat).reads).toEqual([{ tab: unopened.id, lend: fresh, made: true }, { tab: second, lend: awake, made: true },
    { tab: third, lend: asleep, made: true }]);
  // Only the chat's own tab has a driver, so an added tab's lend can't act for any caller.
  expect(s.lends.map((l: any) => [l.name, l.tab, l.page, l.mode, l.driver]).sort()).toEqual(
    [[own, find, true, "read", chat], [fresh, unopened.id, false, "read", null], [awake, second, true, "read", null],
      [asleep, third, true, "read", null]].sort());
  expect(life(s, third)).toBe("discarded");
  expect(pinned(s).loaded).toBe(false);
  expect(s.counts.pages).toBe(pages);
  const seen = () => existsSync(join(dir, "read.json")) ? JSON.parse(readFileSync(join(dir, "read.json"), "utf8")) : {};
  const until = async (what: string, test: () => boolean) => {
    for (let i = 0; i < 300 && !test(); i++) await Bun.sleep(50);
    if (!test()) throw new Error(`timed out waiting for ${what}, read ${JSON.stringify(seen())}`);
  };
  const prompt = () => existsSync(join(dir, "argv.json")) ? (launched(Number(chat.split(":")[1])).argv as string[]).join("\n") : "";
  await until("the launch", () => prompt().includes(`- ${awake}: Second`));
  expect(prompt()).toContain(`- ${fresh}: Reading list 8`);
  expect(prompt()).toContain(`- ${asleep}: Third`);
  expect(prompt()).toContain("They are read-only");

  // Claude's first read of the tab that never loaded makes its page and loads it behind the shown tab.
  writeFileSync(join(dir, "go"), "");
  await until("the read of the unopened tab", () => seen()[fresh] != null);
  expect(seen()[fresh]).toContain("second page");
  s = await hush.state();
  expect(pinned(s)).toMatchObject({ loaded: true, title: "Second" });
  expect(s.lends.find((l: any) => l.name === fresh).page).toBe(true);
  expect(s.counts.pages).toBe(pages + 1);
  expect(tabs(s).active).toBe(find);
  expect(life(s, third)).toBe("discarded");
  expect(hush.log().split(`${fresh} loads its tab for a read`).length).toBe(2);

  // A read of the awake tab leaves the sleeping one asleep.
  writeFileSync(join(dir, "go"), "");
  await until("the read of Second", () => seen()[awake] != null);
  expect(seen()[awake]).toContain("second page");
  expect(life(await hush.state(), third)).toBe("discarded");

  // Claude's first read of the sleeping tab wakes it behind the shown tab and waits for its load.
  writeFileSync(join(dir, "go"), "");
  await until("the read of Third", () => seen()[asleep] != null);
  expect(seen()[asleep]).toContain("third page");
  await until("the refused act", () => seen().refused != null);
  expect(seen().refused).toContain("only snapshot and screenshot work");
  s = await hush.state();
  expect(life(s, third)).toBe("alive");
  expect(tabs(s).active).toBe(find);
  expect(s.counts.pages).toBe(pages + 1);
  expect(hush.log().split(`${asleep} wakes its tab for a read`).length).toBe(2);

  // The turn's end gives every lend back, puts the tab it woke back to sleep and the tab it loaded back to having no page.
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("the turn done, Third asleep again and the unopened tab with no page", s => run(s, chat)?.state === "done" &&
    s.lends.length === 0 && life(s, third) === "discarded" && !pinned(s).loaded && s.counts.pages === pages);
  expect(run(s, chat)).toMatchObject({ answer: "Read 3 tabs", reads: [] });
  expect(pinned(s)).toMatchObject({ url: unopened.url, title: "Reading list 8" });
  expect(life(s, second)).toBe("alive");
  expect(s.answerCard.chips.length).toBe(4);
  // Claude's load of a tab the user never opened is no visit of the user's, so the Space's history drops it once its page closes.
  const visits = async () => ((await hush.call("debug.history", { space: s.space, search: "read8" })) as any).rows.length;
  for (let i = 0; i < 100 && await visits() > 0; i++) await Bun.sleep(50);
  expect(await visits()).toBe(0);

  // A follow-up lends the same tabs again with no second pick, and a stop puts the tab it woke back to sleep too.
  const followUp = async () => {
    rmSync(join(dir, "read.json"));
    rmSync(join(dir, "argv.json"));
    const s = await hush.state();
    await hush.click(...center(s.answerCard.field));
    await hush.waitFor("the field", s => s.answerCard.inField);
    await hush.type("read");
    await hush.key("return");
    const running = await hush.waitFor("the follow-up's reads", s => run(s, chat)?.state === "running" && run(s, chat).reads.length === 3);
    await until("the follow-up's launch", () => prompt().includes("--resume"));
    const [fresh, awake, asleep] = run(running, chat).reads.map((r: any) => r.lend);
    expect(prompt()).toContain(`- ${fresh}: Reading list 8`);
    expect(prompt()).toContain(`- ${awake}: Second`);
    expect(prompt()).toContain(`- ${asleep}: Third`);
    expect(life(running, third)).toBe("discarded");
    expect(pinned(running).loaded).toBe(false);
    writeFileSync(join(dir, "go"), "");
    await until("the read of the unopened tab", () => seen()[fresh] != null);
    writeFileSync(join(dir, "go"), "");
    await until("the read of Second", () => seen()[awake] != null);
    writeFileSync(join(dir, "go"), "");
    await until("the read of Third", () => seen().refused != null);
    return hush.waitFor("Third awake and the unopened tab loaded", s => life(s, third) === "alive" && pinned(s).loaded);
  };
  s = await followUp();
  await hush.click(...center(s.answerCard.send.frame));
  s = await hush.waitFor("the stop, Third asleep again and the unopened tab with no page", s => run(s, chat)?.state === "stopped" &&
    s.lends.length === 0 && life(s, third) === "discarded" && !pinned(s).loaded && s.counts.pages === pages);

  // A tab the user shows during the turn is the user's to keep, and it draws though its load came out of sight.
  s = await followUp();
  await hush.click(...center(row(s, third).frame));
  s = await hush.waitFor("Third on screen", s => tabs(s).active === third && s.page?.title === "Third" && !s.page.loading);
  expect(life(s, third)).toBe("alive");
  await hush.capture("ask-read-shown");
  await hush.click(...center(row(s, unopened.id).frame));
  s = await hush.waitFor("the unopened tab on screen", s => tabs(s).active === unopened.id && s.page?.title === "Second" && !s.page.loading);
  await hush.capture("ask-read-first-page-shown");
  // WebKit adds the link of a same-document move itself only on a page that records visits, so the page the user now keeps has to.
  const kept = `${s.page.url}#kept`;
  await hush.open(kept);
  await hush.waitFor("the kept anchor", s => s.page?.url === kept && !s.page.loading);
  await hush.newTab(fixtures.url(`/links?to=${Buffer.from(JSON.stringify([kept, fixtures.url("/find?reads")])).toString("base64url")}`));
  s = await hush.waitFor("the links page", s => s.page?.title === "Links" && !s.page.loading);
  // Scripts can't read :visited, so the fixture paints each link blue and a visited one red, read from a capture.
  const shot = await hush.capture("ask-read-kept-links");
  const frame = s.panes[0].frame, k = readFileSync(shot).readUInt32BE(16) / s.window.frame.w;
  const x = String(Math.round((frame.x + frame.w / 2) * k));
  const kind = (y: number) => {
    const [r, g, b] = macprobe("row", shot, String(Math.round(y * k)), x, x).rgbs[0];
    return r > 180 && g < 90 && b < 90 ? "visited" : b > 180 && r < 90 && g < 90 ? "unvisited" : `${r},${g},${b}`;
  };
  const drawn = [kind(frame.y + frame.h / 4), kind(frame.y + frame.h * 3 / 4)];
  await hush.key("w", "cmd");
  s = await hush.waitFor("the unopened tab shown again", s => tabs(s).active === unopened.id && s.page?.url === kept);
  expect(drawn).toEqual(["visited", "visited"]);
  await hush.click(...center(row(s, find).frame));
  await hush.waitFor("Find on screen", s => tabs(s).active === find && s.answerCard.run === chat);
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("the third turn done", s => run(s, chat)?.state === "done" && s.lends.length === 0);
  await Bun.sleep(1500);
  s = await hush.state();
  expect(life(s, third)).toBe("alive");
  expect(pinned(s).loaded).toBe(true);
  expect(run(s, chat).turns).toBe(3);
  // The user showed the unopened tab after Claude loaded it, so Claude's load leaves no visit though the page stays.
  for (let i = 0; i < 100 && await visits() > 0; i++) await Bun.sleep(50);
  expect(await visits()).toBe(0);
  s = await remove(chat);
  await closePanel();
}, 60000);

// The settle that would put the user's title back comes 6 s after the load, so a show before it is what gives the row its title back.
test("a tab the user shows right after Claude's first load of it leaves the user's row with the title the user's own visit gave it", async () => {
  const tabs = (s: any) => s.tabs[s.space];
  let s = await hush.state();
  const history = async () => ((await hush.call("debug.history", { space: s.space, search: "stamp" })) as any).rows
    .find((r: any) => r.url === fixtures.url("/stamp?keepin"));
  const until = async (test: (r: any) => boolean) => {
    let got = await history();
    for (let i = 0; i < 100 && !test(got); i++) { await Bun.sleep(100); got = await history(); }
    return got;
  };
  await hush.newTab(fixtures.url("/stamp?keepin"));
  s = await hush.waitFor("the user's stamped tab", s => /^Stamp \d+$/.test(s.page?.title ?? "") && !s.page.loading);
  const mine = await until(r => r?.title === s.page.title);
  expect(mine).toMatchObject({ title: s.page.title, visits: 1 });
  await hush.key("w", "cmd");
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  await mcp.tool("sidebar_add", { space: s.space, url: fixtures.url("/stamp?keepin"), title: "Keep in", index: 0 });
  expect(await mcp.close()).toBe(0);
  s = await hush.waitFor("the pinned tab", s => tabs(s).pinned[0]?.title === "Keep in" && tabs(s).active !== tabs(s).pinned[0].id);
  const kept = tabs(s).pinned[0];
  expect(kept.loaded).toBe(false);
  // The earlier tests leave the list scrolled to the shown tab at its end, so the new pinned row sits above the fold.
  await hush.scrollSidebar(0);
  s = await hush.state();
  await hush.click(...center(row(s, kept.id).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the row picked", s => s.sidebar.rows.some((r: any) => r.id === kept.id && r.picked));
  await hush.menu(...center(row(s, kept.id).frame), "Ask Claude About 2 Tabs");
  await hush.waitFor("two chips", s => s.answerCard.open && s.answerCard.chips.length === 2 && s.answerCard.inField);
  await hush.type("read");
  await hush.key("return");
  s = await hush.waitFor("the read", s => s.answerCard.run != null && run(s, s.answerCard.run)?.reads.length === 1);
  const chat = s.answerCard.run;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  const lend = run(s, chat).reads[0].lend;
  const seen = () => existsSync(join(dir, "read.json")) ? JSON.parse(readFileSync(join(dir, "read.json"), "utf8")) : {};
  for (let i = 0; i < 600 && !existsSync(join(dir, "argv.json")); i++) await Bun.sleep(50);
  writeFileSync(join(dir, "go"), "");
  for (let i = 0; i < 600 && seen()[lend] == null; i++) await Bun.sleep(50);
  expect(seen()[lend]).toMatch(/Stamp \d+/);
  const theirs = /Stamp \d+/.exec(seen()[lend])![0];
  expect(theirs).not.toBe(mine.title);
  await hush.scrollSidebar(0);
  await hush.click(...center(row(await hush.state(), kept.id).frame));
  s = await hush.waitFor("the read's page on screen", s => tabs(s).active === kept.id && s.page?.title === theirs && !s.page.loading);
  writeFileSync(join(dir, "go"), "");
  s = await hush.waitFor("the turn done", s => run(s, chat)?.state === "done" && s.lends.length === 0);
  expect(await until(r => r?.title === mine.title && r.visits === 1)).toEqual(mine);
  // Each tab keeps its own panel, and the pinned tab's was never open, so the chat's row is reached through it.
  await openPanel();
  s = await remove(chat);
  await closePanel();
}, 60000);

test("a job typed on two lines shows on one line in the header, the dropdown and its banner", async () => {
  await openPanel();
  await hush.click(...center((await hush.state()).answerCard.field));
  let s = await hush.waitFor("the field", s => s.answerCard.inField);
  await hush.key("a", "cmd");
  await hush.key("delete");
  await hush.type("say First");
  await hush.key("return", "shift");
  await hush.type("second");
  s = await hush.waitFor("a two-line job", s => s.answerCard.text === "say First\nsecond");
  await hush.key("return");
  s = await hush.waitFor("the chat on one line", s => s.answerCard.run != null && s.answerCard.turns[0]?.state === "done"
    && s.answerCard.titleButton.text === "say First second");
  const name = s.answerCard.run;
  // The chat keeps the lines it was asked, and every place its name shows folds them.
  expect(run(s, name).job).toBe("say First\nsecond");
  s = await hush.chatList();
  expect(agent(s, name)).toMatchObject({ title: "say First second", mark: "check" });
  await hush.capture("ask-title-folded");
  await hush.key("escape");
  s = await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  expect(s.notifications.find((n: any) => n.run === name)?.subtitle).toBe("say First second");
  await remove(name);
  await closePanel();
});

test("a reply to a chat whose tab closed lends the shown tab, which takes the whole chat over and drops the note", async () => {
  const tabs = (s: any) => s.tabs[s.space];
  await hush.newTab(fixtures.url("/third?moved"));
  let s = await hush.waitFor("the Third tab", s => s.page?.title === "Third" && !s.page.loading && tabs(s).open.at(-1).url === fixtures.url("/third?moved"));
  const asked = tabs(s).open.at(-1).id;
  await openPanel();
  await hush.click(...center((await hush.state()).answerCard.field));
  await hush.type("say Asked in Third");
  await hush.key("return");
  s = await hush.waitFor("the first answer", s => s.answerCard.run != null && s.answerCard.turns[0]?.state === "done" && s.lends.length === 0);
  const chat = s.answerCard.run;
  expect(run(s, chat)).toMatchObject({ originOpen: true, origin: { tab: asked, title: "Third" } });
  await hush.newTab(fixtures.url("/second?moved"));
  s = await hush.waitFor("the Second tab", s => s.page?.title === "Second" && !s.page.loading && tabs(s).open.at(-1).url === fixtures.url("/second?moved"));
  const shown = tabs(s).open.at(-1).id;
  await switchTab();
  await hush.waitFor("Third again", s => s.page?.title === "Third");
  await hush.key("w", "cmd");
  await hush.waitFor("Third closed", s => s.page?.title === "Second" && run(s, chat)?.originOpen === false);

  await openPanel();
  await hush.click(...center((await hush.chatRow(chat)).frame));
  s = await hush.waitFor("the chat without its tab", s => s.answerCard.run === chat && s.answerCard.loose === chat);
  expect(s.page.title).toBe("Second");
  expect(s.answerCard).toMatchObject({ canSend: true, originNote: { kind: "closed", button: { title: "Reopen" },
    text: "This chat's tab is closed, so your reply goes to Second." } });

  // The reply holds mid-answer so the lend is there to read, and it takes the chat to Second.
  await hush.click(...center(s.answerCard.field));
  await hush.type("say Moved⏸on");
  await hush.key("return");
  s = await hush.waitFor("the reply lent Second", s => s.lends.length === 1 && s.lends[0].tab === shown && run(s, chat)?.origin.tab === shown);
  expect(run(s, chat)).toMatchObject({ originOpen: true, origin: { tab: shown, space: "general", title: "Second" } });
  expect(s.answerCard).toMatchObject({ run: chat, loose: null, originNote: null, chats: { [shown]: chat } });
  expect(s.answerCard.chats[asked]).toBeUndefined();
  await hush.capture("ask-card-moved");
  writeFileSync(join(hush.dir, "ask", chat.split(":")[1], "go"), "");
  s = await hush.waitFor("the reply's answer", s => s.answerCard.turns[1]?.state === "done" && s.lends.length === 0 && s.answerCard.canSend);
  expect(s.answerCard.turns[1]).toMatchObject({ question: "say Moved⏸on", answer: "Movedon" });

  // Second closes too, and a reply from Campus takes the chat to that Space, whose name goes in the prompt.
  await hush.key("w", "cmd");
  await hush.waitFor("Second closed", s => run(s, chat)?.originOpen === false && !s.answerCard.open);
  await hush.key("2", "ctrl");
  s = await hush.waitFor("Campus", s => s.space === "campus" && s.page !== null && !s.page.loading);
  const campus = s.tabs.campus.active;
  const campusTitle = s.page.title;
  await openPanel();
  await hush.click(...center((await hush.chatRow(chat)).frame));
  s = await hush.waitFor("the chat loose in Campus", s => s.answerCard.run === chat && s.answerCard.loose === chat);
  expect(s.answerCard).toMatchObject({ canSend: true, originNote: { kind: "closed", button: { title: "Reopen" },
    text: `This chat's tab is closed, so your reply goes to ${campusTitle}.` } });
  await hush.click(...center(s.answerCard.field));
  await hush.type("say In Campus");
  await hush.key("return");
  s = await hush.waitFor("the answer in Campus", s => s.answerCard.turns[2]?.state === "done" && s.lends.length === 0 && s.answerCard.canSend);
  expect(run(s, chat)).toMatchObject({ originOpen: true, origin: { tab: campus, space: "campus", title: campusTitle } });
  expect(s.answerCard).toMatchObject({ run: chat, loose: null, originNote: null });
  expect(s.answerCard.chats[campus]).toBe(chat);
  expect(s.answerCard.chats[shown]).toBeUndefined();
  const argv = launched(Number(chat.split(":")[1])).argv as string[];
  expect(argv[argv.indexOf("--append-system-prompt") + 1]).toContain("start tasks in the Campus Space");
  const saved = JSON.parse(readFileSync(join(hush.dir, "chats.json"), "utf8")).chats.find((c: any) => `ask:${c.number}` === chat);
  expect(saved.space).toBe("campus");
  await remove(chat);
  await closePanel();
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

test("a chat whose tab sits in another Space opens loose beside the shown page with a note, and Show Tab takes the window there", async () => {
  const tabs = (s: any) => s.tabs[s.space];
  await hush.newTab(fixtures.url("/third?elsewhere"));
  let s = await hush.waitFor("the Third tab", s => s.page?.title === "Third" && !s.page.loading && tabs(s).open.at(-1).url === fixtures.url("/third?elsewhere"));
  const asked = tabs(s).open.at(-1).id;
  await openPanel();
  await hush.click(...center((await hush.state()).answerCard.field));
  await hush.type("say Asked in General");
  await hush.key("return");
  s = await hush.waitFor("the answer", s => s.answerCard.run != null && s.answerCard.turns[0]?.state === "done" && s.lends.length === 0);
  const chat = s.answerCard.run;

  await hush.key("2", "ctrl");
  s = await hush.waitFor("Campus", s => s.space === "campus" && s.page !== null);
  const campusPage = s.page.url;
  await openPanel();
  await hush.click(...center((await hush.chatRow(chat)).frame));
  s = await hush.waitFor("the chat loose in Campus", s => s.answerCard.run === chat && s.answerCard.loose === chat);
  expect(s).toMatchObject({ space: "campus", page: { url: campusPage } });
  expect(s.answerCard).toMatchObject({ canSend: true, originNote: { kind: "elsewhere", text: "This chat's tab is in General.",
    button: { title: "Show Tab" } } });
  expect(run(s, chat)).toMatchObject({ originOpen: true, origin: { tab: asked, space: "general" } });
  await hush.capture("ask-card-elsewhere");

  await hush.click(...center(s.answerCard.originNote.button.frame));
  s = await hush.waitFor("General with its tab and chat", s => s.space === "general" && s.page?.title === "Third"
    && s.answerCard.run === chat && s.answerCard.loose === null && s.answerCard.originNote === null);
  expect(s.answerCard.chats[asked]).toBe(chat);
  await hush.capture("ask-card-shown-tab");
  await remove(chat);
  await closePanel();
  await hush.key("2", "ctrl");
  await hush.waitFor("Campus", s => s.space === "campus");
  await closePanel();
  await hush.key("1", "ctrl");
  await hush.waitFor("General", s => s.space === "general");
});

test("a chat that asks for the user while they have another task's page, taken over or Done, leaves that page up and asks in the chat", async () => {
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  const task = (s: any, name: string) => s.tasks.find((t: any) => t.name === name);
  for (const [name, state] of [["theirs-held", "paused"], ["theirs-done", "done"]] as const) {
    let s = await ask(`task asks-${state} handoff`);
    await hush.click(...center(bar(s).rows.at(-1).frame));
    s = await hush.waitFor("the chat's own task", s => task(s, `asks-${state}`) && run(s, s.answerCard.run)?.tasks[0] === `asks-${state}`);
    const chat = s.answerCard.run;
    expect((await mcp.tool("task_start", { name, space: "General", allow: ["127.0.0.1"] })).isError).toBe(false);
    await hush.call("debug.claudePage", { task: name });
    s = await hush.waitFor("the other task's page", s => task(s, name)?.card?.bar.buttonFrame && s.answerCard.run === chat);
    if (state === "done") expect((await mcp.tool("task_end", { task: name })).text).toBe(`ended ${name}`);
    else await hush.click(...center(task(s, name).card.bar.buttonFrame));
    await hush.waitFor("the page the user's", s => task(s, name)?.state === state);

    writeFileSync(join(hush.dir, "ask", chat.split(":")[1], "go"), "");
    s = await hush.waitFor("the ask in the chat", s => task(s, `asks-${state}`)?.handoff === "Sign in for me" && s.answerCard.needsYou);
    expect(task(s, name)).toMatchObject({ state, shownInCard: true });
    expect(task(s, `asks-${state}`).shownInCard).toBe(false);
    expect(s.answerCard.needsYou).toMatchObject({ kind: "handoff", text: "Sign in for me" });
    await hush.click(...center(s.answerCard.needsYou.showPage));
    await hush.waitFor("the page the chat asks about", s => task(s, `asks-${state}`)?.shownInCard === true);

    await hush.chatMenu(chat, "Stop");
    await hush.waitFor("the chat stopped", s => run(s, chat)?.state === "stopped" && !task(s, `asks-${state}`));
    await remove(chat);
    await closePanel();
  }
  expect((await mcp.tool("task_end", { task: "theirs-held" })).text).toBe("ended theirs-held");
  expect(await mcp.close()).toBe(0);
});
