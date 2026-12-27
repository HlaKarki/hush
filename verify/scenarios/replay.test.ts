import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, readlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, repo, runDir } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S50 replay: hush-agent sends each acting step of an Ask Claude chat to Hush with the refs it used, named by role, name
// and place from the snapshot they came from, and a turn that ends done saves the chat's steps as a script. Run as Script
// on its Chats row runs them again with no model in a chat of its own: each ref is found again in the page as it reads
// now, the user's OK is asked again on the control found again, and the last value is the answer. A page that changed stops the
// replay at the step that broke, and Try Again runs the script again. While the script's Ask Claude When It Breaks is on, the
// same chat goes on as a Claude turn that finishes the job on the replay's tasks, and its steps fix the script. Scripts
// outlive their chats in the Cmd+T bar, where Return replays one in the Space it was recorded in and Ctrl+X removes it. Repeat
// on a script's chat replays it on its own each hour, day or week while Hush is open, leaving the panel alone, as turns of
// one chat that post a banner only when the result changes, and a daily or weekly one runs at a local time the user picks. Every acting step of a chat keeps a frame of the page right
// after it, ⌥⌘E steps through them over the page card, and a step a replay broke at shows the page the script saw before
// it beside the page as it broke. A fake claude stands in for the first chat and for the pickup.
const fixtures = serveFixtures();
const fake = join(repo, "verify/.build/fake-claude");
mkdirSync(join(repo, "verify/.build"), { recursive: true });
writeFileSync(fake, `#!/bin/sh\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
chmodSync(fake, 0o755);
let hush: Hush;

beforeAll(async () => {
  // Chats don't outlive a launch, so a recording left from the last one goes when Hush starts.
  const dir = join(runDir, `replay-${Math.random().toString(36).slice(2, 6)}`);
  mkdirSync(join(dir, "recordings", "7"), { recursive: true });
  writeFileSync(join(dir, "recordings", "7", "0.jpg"), "stale");
  hush = await Hush.launch("replay", { dir, cdp: false, args: ["--hush-claude", fake, "--hush-url", fixtures.url("/hello"), "--hush-hour", "2"] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
  writeFileSync(join(hush.dir, "claude-settings.json"), JSON.stringify({ model: "claude-test-model" }));
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const job = `todo ${fixtures.url("/todo")}`;
const renamed = "Renamed todo";
const run = (s: any, name: string) => s.runs.find((r: any) => r.name === name);
const task = (s: any, name: string) => s.tasks.find((t: any) => t.name === name);
const saved = (id: string) => JSON.parse(readFileSync(join(hush.dir, "scripts", `${id}.json`), "utf8"));
const broke = 'Step 3 of 5: the button "Add" is gone';
// Hush keeps a step in a Swift dictionary, so the saved refs come in no set order.
const described = (refs: object) => Object.values(refs).sort((a: any, b: any) => a.name.localeCompare(b.name));

// A JPEG names its size in its first frame header.
function jpegSize(bytes: Buffer) {
  for (let at = 2; at + 9 < bytes.length; at += 2 + bytes.readUInt16BE(at + 2)) {
    if (bytes[at + 1]! >= 0xc0 && bytes[at + 1]! <= 0xc3) return { w: bytes.readUInt16BE(at + 7), h: bytes.readUInt16BE(at + 5) };
  }
  return null;
}

// The user's click on the outlined Send is the OK, and Send covers the lower half of the to-do page. The banner's click shows the
// task's chat in the panel, while Show Claude's page in a running chat's row menu only shows its page in the card.
async function approveAsUser(name: string, row?: string) {
  const s = await hush.waitFor(`${name} waiting on the user's OK`, s => task(s, name)?.reason === "approval");
  if (row) {
    // The row's own Show Claude's page opens the page and leaves the chat panel where the user has it.
    if ((await hush.state()).tasks.find((t: any) => t.name === name)?.shownInCard) await hush.chatMenu(row, "Back to your tab");
    await hush.chatMenu(row, "Show Claude's page");
  } else {
    await hush.call("debug.notification", { task: name });
  }
  const shown = await hush.waitFor("the card", s => task(s, name)?.shownInCard && task(s, name).pages[0].visibility === "visible");
  if (row) {
    // The row's page item leaves the panel on the user's chat, so the strip carries Your OK.
    expect(task(shown, name).card.bar).toMatchObject({ needsYou: true, message: "Send the list",
                                                       instruction: "Click the outlined control on Claude's page to do it." });
    expect(task(shown, name).card.bar.reject).not.toBeNull();
    expect(task(shown, name).card.bar.done).toBeNull();
  } else {
    // The banner opens the chat, so the thread carries the ask as Your OK with Reject alone.
    expect(shown.answerCard.needsYou).toMatchObject({ kind: "approval", title: "Your OK", done: null, cancel: null });
    expect(shown.answerCard.needsYou.reject).not.toBeNull();
    expect(shown.answerCard.needsYou.instruction).toBe("Click the outlined control on Claude's page to do it.");
    expect(task(shown, name).card.bar.message).toBeNull();
  }
  await hush.capture(`s4-approval-${name}`);
  const area = task(shown, name).card.frame;
  await hush.panel(name).click(area.x + area.w / 2, area.y + area.h * 0.75);
}

test("a done chat saves its acting steps as a script, and Run as Script replays them with no model, asking the user's OK again", async () => {
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  await hush.type(job);
  await hush.key("return");
  // A rename before the turn ends names the script it saves, and the Cmd+T row that lists it.
  await hush.chatMenu("ask:1", "Rename…");
  let s = await hush.waitFor("the rename ask", s => s.ask != null);
  await hush.type(renamed);
  await hush.key("return");
  s = await hush.waitFor("the chat renamed", s => s.answerCard.titleButton.text === renamed);
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await approveAsUser("todo");
  // The answer shows before claude exits, and the script is saved once it has, so the wait covers the save.
  s = await hush.waitFor("the answer and its script", s => run(s, "ask:1")?.state === "done" && run(s, "ask:1").script);
  expect(run(s, "ask:1")).toMatchObject({ answer: "Done, the page says Sent: milk", replays: false, steps: 5 });

  // The snapshot read and the shown tab's lend are left out, and a ref keeps what its snapshot called it.
  const id = run(s, "ask:1").script;
  const script = JSON.parse(readFileSync(join(hush.dir, "scripts", `${id}.json`), "utf8"));
  expect(script).toMatchObject({ id, title: renamed, space: "general" });
  expect(script.steps.map((step: any) => step.tool)).toEqual(["task_start", "execute", "execute", "approve", "execute"]);
  expect(script.steps[1]).toMatchObject({ from: "about:blank", to: fixtures.url("/todo"), refs: {} });
  expect(described(script.steps[2].refs)).toEqual([{ role: "button", name: "Add", nth: 0 }, { role: "textbox", name: "Item", nth: 0 }]);
  expect(script.steps[3]).toMatchObject({ args: { task: "todo", summary: "Send the list", wait_s: 60 } });
  expect(described(script.steps[3].refs)).toEqual([{ role: "button", name: "Send", nth: 0 }]);

  // Each acting step keeps the page as it was right after, and the script keeps a copy of each shot beside its file.
  const recorded = run(s, "ask:1");
  expect(recorded.frames.map((f: any) => [f.label, f.url, f.title, f.broke])).toEqual([
    ["Starting todo in General", "about:blank", "", null], ["Working in todo", fixtures.url("/todo"), "To do", null],
    ["Working in todo", fixtures.url("/todo"), "To do", null], ["Waiting for your approval", fixtures.url("/todo"), "Sent: milk", null],
    ["Working in todo", fixtures.url("/todo"), "Sent: milk", null],
  ]);
  expect(recorded.recordings).toBe(join(hush.dir, "recordings", "1"));
  expect(script.steps.map((step: any) => [step.shot, step.title])).toEqual(
    recorded.frames.map((f: any, i: number) => [`${i}.jpg`, f.title]));
  for (const [i, frame] of recorded.frames.entries()) {
    const shot = readFileSync(join(recorded.recordings, frame.shot));
    expect(shot.equals(readFileSync(join(hush.dir, "scripts", id, `${i}.jpg`)))).toBe(true);
    // A step taken while Claude's page fills the card has the card's shape, and the cap is 800 px wide.
    const size = jpegSize(shot)!;
    expect(Math.max(size.w, size.h)).toBe(800);
  }
  expect(existsSync(join(hush.dir, "recordings", "7"))).toBe(false);

  // ⌥⌘E opens the chat's recording at its first step, and Left and Right step through it and stop at the ends.
  await hush.key("e", "cmd", "opt");
  s = await hush.waitFor("the recording", s => s.recording?.focused);
  expect(s.recording).toMatchObject({
    run: "ask:1", index: 0, count: 5, step: "Step 1 of 5", label: "Starting todo in General", page: "about:blank", broke: null, dots: { count: 5, index: 0 },
    picture: { caption: null, size: { w: 800, h: 500 }, none: false }, recorded: null,
    previous: { enabled: false, tip: "Previous Step ←" }, next: { enabled: true, tip: "Next Step →" }, close: { tip: "Close ⌥⌘E" },
  });
  expect(s.motion.filter((m: any) => m.view === "recording")).toEqual([{ view: "recording", kind: "enter", duration: 0.2, scale: 0.97, reduced: false }]);
  await hush.key("right");
  s = await hush.state();
  expect(s.recording).toMatchObject({ index: 1, step: "Step 2 of 5", label: "Working in todo", page: "127.0.0.1/todo", dots: { count: 5, index: 1 },
                                      previous: { enabled: true } });
  await hush.key("left");
  await hush.key("left");
  expect((await hush.state()).recording).toMatchObject({ index: 0, previous: { enabled: false } });
  for (let i = 0; i < 6; i++) await hush.key("right");
  s = await hush.state();
  expect(s.recording).toMatchObject({ index: 4, step: "Step 5 of 5", label: "Working in todo", page: "127.0.0.1/todo", dots: { count: 5, index: 4 },
                                      next: { enabled: false } });
  // Previous and Next keep their place at the card's right edge on every step, so the user can click through without moving.
  const edge = (r: any) => r.panel.x + r.panel.w - (r.next.frame.x + r.next.frame.w);
  // A centered card can land on a half point, so its edge reads up to half a point off.
  expect(Math.abs(edge(s.recording) - 8)).toBeLessThan(1);
  // Stepping never animates, since the user steps through many frames in a row.
  expect(s.motion.filter((m: any) => m.view === "recording")).toHaveLength(1);
  await hush.capture("recording");
  await hush.key("escape");
  s = await hush.waitFor("the recording closed", s => s.recording === null);
  expect(s.answerCard).toMatchObject({ open: true, run: "ask:1" });

  const picked = await hush.chatMenu("ask:1", "Run as Script");
  expect(picked.items).toContain("Run as Script");
  s = await hush.waitFor("the replay asking the user's OK", s => task(s, "todo-replay2")?.reason === "approval");
  expect(run(s, "ask:2")).toMatchObject({ job: renamed, replays: true, script: id, state: "running", origin: null });
  // A replay has no model to pick and takes no follow-up, but its field and Stop stay in the composer.
  expect(s.answerCard).toMatchObject({ run: "ask:2", model: null, canSend: false, placeholder: "Claude is waiting for you" });
  expect(s.answerCard.send).toMatchObject({ stop: true });
  expect(s.answerCard.send.frame).not.toBeNull();
  expect(s.answerCard.field).not.toBeNull();
  await approveAsUser("todo-replay2");
  // The chat row and the panel redraw on the next change after the run ends, so the wait covers them too.
  s = await hush.waitFor("the replay's answer", s => run(s, "ask:2")?.state === "done"
    && s.answerCard.turns[0]?.state === "done");
  expect(run(s, "ask:2")).toMatchObject({ answer: "Sent: milk", error: null, steps: 0, session: null, tasks: ["todo-replay2"] });
  expect(task(s, "todo-replay2").pages[0].title).toBe("Sent: milk");
  expect(existsSync(join(hush.dir, "ask", "2", "argv.json"))).toBe(false);
  // A replay can't continue here, so its field stays and says why, with no retry to offer on a done turn.
  expect(s.answerCard).toMatchObject({ run: "ask:2", placeholder: "A script takes no follow-ups", turns: [{
    question: renamed, state: "done", answer: "Sent: milk", error: null,
    steps: ["Starting todo-replay2 in General", "Working in todo-replay2", "Waiting for your approval", "You approved", "Working in todo-replay2"],
  }] });
  expect(s.answerCard.field).not.toBeNull();
  expect(s.answerCard.turns[0].actions.label).toMatch(/^Replayed, \d{1,2}:\d{2}\s[AP]M$/);
  expect(run(s, "ask:2")).toMatchObject({ state: "done" });
  expect(s.answerCard.send.stop).toBe(false);
  await hush.capture("replay-done");
  // The turn read the to-do page, so its answer carries a pill for that host, and a click opens the page it read.
  const source = s.answerCard.turns[0].sources.find((one: any) => one.host === "127.0.0.1");
  expect(source).not.toBeUndefined();
  await hush.capture("s2-sources");
  // The empty space past the last pill's glyph is not part of it.
  await hush.click(source.frame.x + source.frame.w + 40, source.frame.y + source.frame.h / 2);
  s = await hush.state();
  expect(s.page?.url).toBe(fixtures.url("/hello"));
  await hush.click(...center(source.frame));
  const origin = new URL(fixtures.url("/")).origin + "/";
  s = await hush.waitFor("the pill's tab", s => s.page?.url === origin);
  await hush.key("w", "cmd");
  s = await hush.waitFor("back on the chat's own page", s => s.page?.title === "Hello" && s.answerCard.open);
});

test("a replay on a page that changed stops at the step that broke and says why, and Try Again finds moved refs by name", async () => {
  let s = await hush.state();
  const id = run(s, "ask:1").script;
  const off = await hush.chatMenu("ask:1", "Ask Claude When It Breaks");
  expect(off.checked).toContain("Ask Claude When It Breaks");
  expect(saved(id).handoff).toBe(false);
  fixtures.changeTodo({ add: "Add item" });
  await hush.chatMenu("ask:1", "Run as Script");
  // The failure's banner posts once the turn has ended, so by then the switch has kept Claude out.
  s = await hush.waitFor("the replay to break", s => run(s, "ask:3")?.state === "failed"
    && s.notifications.some((n: any) => n.run === "ask:3" && n.title === "Claude couldn't answer"));
  expect(run(s, "ask:3")).toMatchObject({ replays: true, error: broke });
  expect(run(s, "ask:3")).toMatchObject({ state: "failed" });
  expect(s.answerCard.turns.map((t: any) => [t.question, t.state])).toEqual([[renamed, "failed"]]);
  // A failed replay can be run again, so its field names that, and grows to hold the whole reason.
  expect(s.answerCard.placeholder).toBe("A script takes no follow-ups. Use Try again to run it again");
  expect(s.answerCard.field.h).toBeGreaterThan(20);
  expect(existsSync(join(hush.dir, "ask", "3", "argv.json"))).toBe(false);
  await hush.capture("replay-broke");

  // The banner moves every ref along by one, so only a ref found by its name lands on the right control.
  fixtures.changeTodo({ add: "Add", banner: true });
  const retried = await hush.chatMenu("ask:3", "Try Again");
  expect(retried.items).toContain("Run as Script");
  await approveAsUser("todo-replay3");
  s = await hush.waitFor("the second try's answer", s => run(s, "ask:3")?.state === "done");
  expect(run(s, "ask:3")).toMatchObject({ answer: "Sent: milk", error: null });
  expect(task(s, "todo-replay3").pages[0].title).toBe("Sent: milk");
});

test("with the switch on, a broken replay goes on as a Claude turn in the same chat, and Claude's steps fix the script", async () => {
  let s = await hush.state();
  const id = run(s, "ask:1").script;
  const on = await hush.chatMenu("ask:1", "Ask Claude When It Breaks");
  expect(on.checked).not.toContain("Ask Claude When It Breaks");
  expect(saved(id).handoff).toBe(true);
  fixtures.changeTodo({ add: "Add item", banner: false });
  await hush.chatMenu("ask:1", "Run as Script");
  s = await hush.waitFor("Claude's pickup asking the user's OK", s => task(s, "todo-replay4")?.reason === "approval");
  expect(run(s, "ask:4")).toMatchObject({ job: renamed, replays: false, script: id, state: "running", tasks: ["todo-replay4"] });
  // The chat goes on, so the broken replay posts no banner.
  expect(s.notifications.some((n: any) => n.run === "ask:4")).toBe(false);
  const { argv } = JSON.parse(readFileSync(join(hush.dir, "ask", "4", "argv.json"), "utf8"));
  const prompt: string = argv[argv.indexOf("--") + 1];
  expect(prompt.split("\n").slice(0, 4)).toEqual([
    `A saved script for this job stopped partway, so finish it from where it stopped: ${renamed}`, `It stopped with: ${broke}`,
    "These steps ran before it stopped:", '1. task_start {"allow":["127.0.0.1"],"name":"todo-replay4","space":"General"}',
  ]);
  expect(prompt).toContain(`- todo-replay4 in the general Space, on ${fixtures.url("/todo")}\n`);
  await approveAsUser("todo-replay4");
  s = await hush.waitFor("Claude's answer and the fixed script", s => run(s, "ask:4")?.state === "done" && run(s, "ask:4").steps === 6 && s.answerCard.turns[1]?.state === "done");
  expect(s.answerCard).toMatchObject({ run: "ask:4", turns: [
    { question: renamed, state: "failed", answer: null, error: broke },
    { question: "Pick up from step 3", state: "done", answer: "Done, the page says Sent: milk", error: null,
      steps: ["Starting todo-replay4 in general", "Reading todo-replay4", "Working in todo-replay4", "Reading todo-replay4",
              "Waiting for your approval", "You approved", "Working in todo-replay4", "Done, the page says Sent: milk"] },
  ] });
  expect(s.answerCard.turns[1].actions.label).toMatch(/^[^,]+, \d{1,2}:\d{2}\s[AP]M$/);
  // From here on it's a Claude chat, so it takes a follow-up and shows the model menu.
  expect(s.answerCard.field).not.toBeNull();
  expect(s.answerCard.model).not.toBeNull();
  expect(s.notifications.find((n: any) => n.run === "ask:4")).toMatchObject({ title: "Claude answered" });

  // The steps that ran stay, and Claude's steps follow under the script's own task name.
  const fixed = saved(id);
  expect(fixed).toMatchObject({ id, title: renamed, handoff: true });
  expect(fixed.steps.map((step: any) => [step.tool, step.args.name ?? step.args.task])).toEqual([
    ["task_start", "todo"], ["execute", "todo"], ["task_start", "todo"], ["execute", "todo"], ["approve", "todo"], ["execute", "todo"],
  ]);
  expect(described(fixed.steps[3].refs)).toEqual([{ role: "button", name: "Add item", nth: 0 }, { role: "textbox", name: "Item", nth: 0 }]);
  await hush.capture("replay-handed-off");

  // The chat's recording runs on from the replay's steps through the break into Claude's, and the fixed script takes
  // the shots of both.
  const handed = run(s, "ask:4");
  expect(handed.frames.map((f: any) => [f.label, f.broke])).toEqual([
    ["Starting todo-replay4 in General", null], ["Working in todo-replay4", null], ["Working in todo-replay4", broke],
    ["Starting todo-replay4 in general", null], ["Working in todo-replay4", null], ["Waiting for your approval", null],
    ["Working in todo-replay4", null],
  ]);
  expect(handed.frames[2]).toMatchObject({ url: fixtures.url("/todo"), title: "To do", shot: "2.jpg", recorded: "2-recorded.jpg" });
  expect(fixed.steps.map((step: any) => step.shot)).toEqual(["0.jpg", "1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.jpg"]);
  expect(readdirSync(join(hush.dir, "scripts", id)).sort()).toEqual(["0.jpg", "1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.jpg"]);
  for (const [step, frame] of [[0, 0], [1, 1], [2, 3], [3, 4], [4, 5], [5, 6]] as const) {
    const shot = readFileSync(join(hush.dir, "scripts", id, `${step}.jpg`));
    expect(shot.equals(readFileSync(join(handed.recordings, handed.frames[frame].shot)))).toBe(true);
  }

  // Show Recording on the chat's row opens at the step that broke, with the page the script saw beside the page now.
  const shown = await hush.chatMenu("ask:4", "Show Recording");
  expect(shown.items).toContain("Show Recording");
  s = await hush.waitFor("the recording at the break", s => s.recording?.focused);
  expect(s.recording).toMatchObject({
    run: "ask:4", index: 2, count: 7, step: "Step 3 of 7", label: "Working in todo-replay4", broke,
    recorded: { caption: "Recorded", size: { w: 800, h: 500 }, none: false },
    picture: { caption: "When it broke", size: { w: 800, h: 500 }, none: false },
  });
  expect(s.recording.recorded.frame.x).toBeLessThan(s.recording.picture.frame.x);
  expect(Math.abs(s.recording.panel.x + s.recording.panel.w - s.recording.next.frame.x - s.recording.next.frame.w - 8)).toBeLessThan(1);
  await hush.capture("recording-broke");
  // The X closes it like ⌥⌘E, and the keys go back to the page.
  await hush.click(...center(s.recording.close.frame));
  s = await hush.waitFor("the recording closed", s => s.recording === null);
});

// Rows can change while the engine answers, so this steps down until the script row is the selected one.
async function selectScript() {
  await hush.key("t", "cmd");
  await hush.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField && s.commandBar.text === "");
  await hush.type("todo");
  let s = await hush.waitFor("the script row", s => s.commandBar.answered === "todo" && s.commandBar.rows.some((r: any) => r.kind === "script"));
  for (let i = 0; i < 8 && s.commandBar.rows[s.commandBar.selected].kind !== "script"; i++) {
    await hush.key("down");
    s = await hush.state();
  }
  return s.commandBar.rows[s.commandBar.selected];
}

test("Repeat replays a script each hour in one chat without opening the panel, skips a turn while the user's OK waits, posts no banner for the same answer, runs a daily or weekly one at the time the user picks, and Never stops it", async () => {
  let s = await hush.state();
  const id = run(s, "ask:1").script;
  const panel = { open: s.answerCard.open, run: s.answerCard.run };
  const picked = await hush.chatMenu("ask:1", "Repeat > Every Hour");
  expect([picked.items, picked.checked]).toEqual([["Never", "", "Every Hour", "Every Day", "Every Week"], ["Never"]]);
  expect(saved(id).every).toBe("hour");
  // The file keeps whole seconds, so the pick's time reads up to a second early.
  const ran = Date.parse(saved(id).ran);
  expect(Date.now() - ran).toBeLessThan(3000);
  expect(await selectScript()).toMatchObject({ kind: "script", detail: "Script, every hour" });
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar?.shown);

  // The launch makes an hour 2 s long.
  s = await hush.waitFor("the repeat's replay asking the user's OK", s => task(s, "todo-replay5")?.reason === "approval", 10_000);
  expect(run(s, "ask:5")).toMatchObject({ job: renamed, replays: true, script: id, origin: null, state: "running" });
  // The repeat leaves the panel alone, on the chat the user was reading.
  expect({ open: s.answerCard.open, run: s.answerCard.run }).toEqual(panel);
  await Bun.sleep(4500);
  s = await hush.state();
  expect(s.runs.filter((r: any) => r.script === id && r.state === "running").map((r: any) => r.name)).toEqual(["ask:5"]);
  expect(Date.parse(saved(id).ran) - ran).toBeGreaterThanOrEqual(3000);

  await approveAsUser("todo-replay5", "ask:5");
  // The run reads done at the replay's result line, and its banner comes once the process exits.
  s = await hush.waitFor("the repeat's banner", s => run(s, "ask:5")?.state === "done" && s.notifications.some((n: any) => n.run === "ask:5"));
  expect(run(s, "ask:5")).toMatchObject({ answer: "Sent: milk", turns: 1 });
  const banner = { run: "ask:5", title: "Claude answered", subtitle: renamed, body: "Sent: milk" };
  expect(s.notifications.filter((n: any) => n.run === "ask:5")).toEqual([banner]);
  // The repeat leaves the panel alone, and the row's page item does too, so the answer stays unseen.
  expect({ open: s.answerCard.open, run: s.answerCard.run }).toEqual(panel);
  expect(run(s, "ask:5").unread).toBe(true);

  // The next repeat is a turn in the same chat, with no new chat for it.
  s = await hush.waitFor("the repeat's second turn asking the user's OK",
    s => run(s, "ask:5")?.turns === 2 && task(s, "todo-replay5")?.reason === "approval", 10_000);
  expect(s.runs.filter((r: any) => r.script === id && r.state === "running").map((r: any) => r.name)).toEqual(["ask:5"]);
  expect(run(s, "ask:6")).toBeUndefined();
  expect(run(s, "ask:5").unread).toBe(true);
  const never = await hush.chatMenu("ask:5", "Repeat > Never");
  expect(never.checked).toEqual(["Every Hour"]);
  expect(saved(id)).not.toHaveProperty("every");
  expect(saved(id)).not.toHaveProperty("ran");
  await approveAsUser("todo-replay5", "ask:5");
  s = await hush.waitFor("the second turn's answer", s => run(s, "ask:5")?.state === "done");
  expect(run(s, "ask:5")).toMatchObject({ answer: "Sent: milk", turns: 2 });
  expect(s.notifications.filter((n: any) => n.run === "ask:5")).toEqual([banner]);
  expect(run(s, "ask:5").unread).toBe(true);
  await Bun.sleep(6000);
  s = await hush.state();
  expect(s.runs.map((r: any) => r.name)).not.toContain("ask:6");
  expect(run(s, "ask:5").turns).toBe(2);
  // A new turn's banner replaces the last, so only the log tells a second post from none.
  expect(hush.log().split("run ask:5 repeated with the same result, so it posts no banner").length - 1).toBe(1);

  // Every Day runs at the minute the user picked it, local time. bun test runs in UTC, so times read in the Mac's own zone as Hush does.
  const zone = readlinkSync("/etc/localtime").split("zoneinfo/")[1];
  const local = (d: Date) => {
    const parts = Object.fromEntries(new Intl.DateTimeFormat("en-US", {
      timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23",
    }).formatToParts(d).map(p => [p.type, p.value]));
    return { day: `${parts.year}-${parts.month}-${parts.day}`, minute: +parts.hour * 60 + +parts.minute, second: +parts.second };
  };
  const minuteOf = (d: Date) => local(d).minute;
  const clock = (m: number) => new Date(Date.UTC(2026, 0, 1, Math.floor(m / 60), m % 60))
    .toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit", timeZone: "UTC" });
  // AppKit puts a narrow space before AM or PM, so both sides compare with plain spaces.
  const plain = (text: string) => text.replace(/\s/g, " ");
  const before = new Date();
  const daily = await hush.chatMenu("ask:5", "Repeat > Every Day");
  const after = new Date();
  expect([daily.items, daily.checked]).toEqual([["Never", "", "Every Hour", "Every Day", "Every Week"], ["Never"]]);
  expect(saved(id).every).toBe("day");
  const at = saved(id).at;
  expect([minuteOf(before), minuteOf(after)]).toContain(at);
  const started = new Date(saved(id).ran);
  expect([local(started).minute, local(started).second]).toEqual([at, 0]);
  expect(after.getTime() - started.getTime()).toBeLessThan(60_000);
  expect(plain((await selectScript()).detail)).toBe(`Script, every day at ${plain(clock(at))}`);
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar?.shown);

  // Repeat > Time lists each hour, with the picked minute on top when it isn't on the hour, and moves the next turn to 9 AM.
  s = await hush.state();
  const timed = await hush.chatMenu("ask:5", "Repeat > Time > 9:00\u202fAM");
  const hours = Array.from({ length: 24 }, (_, h) => clock(h * 60));
  const own = at % 60 === 0 ? [] : [clock(at), ""];
  expect([timed.items.map(plain), timed.checked.map(plain)]).toEqual([[...own, ...hours].map(plain), [plain(clock(at))]]);
  expect(saved(id)).toMatchObject({ every: "day", at: 540 });
  // The next turn is the first 9 AM still ahead, so the clock starts a day before it.
  const now = local(new Date());
  const [y, mo, d] = now.day.split("-").map(Number);
  const day = now.minute < 540 ? new Date(Date.UTC(y, mo - 1, d - 1)).toISOString().slice(0, 10) : now.day;
  expect(local(new Date(saved(id).ran))).toEqual({ day, minute: 540, second: 0 });
  expect(plain((await selectScript()).detail)).toBe("Script, every day at 9:00 AM");
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar?.shown);

  // Every Week names the day of its next turn, which is today a week on.
  s = await hush.state();
  const weekly = await hush.chatMenu("ask:5", "Repeat > Every Week");
  expect([weekly.items, weekly.checked]).toEqual([["Never", "", "Every Hour", "Every Day", "Every Week", "", "Time"], ["Every Day"]]);
  const weekAt = saved(id).at;
  const today = new Date().toLocaleDateString("en-US", { weekday: "long", timeZone: zone });
  expect(plain((await selectScript()).detail)).toBe(`Script, every ${today} at ${plain(clock(weekAt))}`);
  await hush.key("escape");
  await hush.waitFor("the bar closed", s => !s.commandBar?.shown);
  s = await hush.state();
  await hush.chatMenu("ask:5", "Repeat > Never");
  for (const key of ["every", "ran", "at"]) expect(saved(id)).not.toHaveProperty(key);
});

test("a saved script outlives its chats in the Cmd+T bar, where Return replays it and Ctrl+X removes it", async () => {
  let s = await hush.state();
  const id = run(s, "ask:1").script;
  await hush.chatList();
  s = await hush.waitFor("the chats' Clear button", s => s.answerCard.historyMenu?.clear != null);
  await hush.click(...center(s.answerCard.historyMenu.clear));
  await hush.waitFor("the chats cleared", s => s.runs.length === 0);
  // A chat's recording goes with it.
  expect(readdirSync(join(hush.dir, "recordings"))).toEqual([]);

  const row = await selectScript();
  expect(row).toMatchObject({ kind: "script", title: renamed, detail: "Script", host: "", target: { script: id }, symbol: "scroll",
                              deletable: true });
  await hush.capture("script-row");
  await hush.key("k", "cmd");
  s = await hush.waitFor("the script row's actions", s => s.commandBar.actions !== null);
  expect(s.commandBar.actions.rows.map((r: any) => [r.title, r.shortcut, r.blocked])).toEqual([
    ["Run Script", "↩", null], ["Switch to Tab in Its Space", "⌥↩", "Only a tab open in another Space switches there"],
    ["Open in Split View", "⌘↩", "Only pages and tabs open in Split View"],
    ["Copy Link", "⇧⌘C", "This row has no link to copy"], ["Remove Script", "⌃X", null],
  ]);
  await hush.key("escape");
  await hush.waitFor("the actions gone and the bar kept", s => s.commandBar.shown && s.commandBar.actions === null);
  await hush.key("return");
  s = await hush.waitFor("the bar's replay asking the user's OK", s => task(s, "todo-replay6")?.reason === "approval");
  expect(s.commandBar?.shown ?? false).toBe(false);
  expect(run(s, "ask:6")).toMatchObject({ job: renamed, replays: true, script: id, origin: null });
  await approveAsUser("todo-replay6");
  s = await hush.waitFor("the bar replay's answer", s => run(s, "ask:6")?.state === "done" && s.answerCard.turns[0]?.state === "done");
  expect(run(s, "ask:6").answer).toBe("Sent: milk");
  expect(s.answerCard.turns[0].steps[0]).toBe("Starting todo-replay6 in General");

  const shown = await selectScript();
  expect(shown.removeTip).toBe("Remove Script ⌃X");
  await hush.key("x", "ctrl");
  await hush.flags();
  s = await hush.waitFor("the script row removed", s => !s.commandBar.rows.some((r: any) => r.kind === "script"));
  expect(existsSync(join(hush.dir, "scripts", `${id}.json`))).toBe(false);
  expect(existsSync(join(hush.dir, "scripts", id))).toBe(false);
  expect(run(s, "ask:6").script).toBeNull();
  await hush.key("escape");
  s = await hush.waitFor("the bar closed", s => !s.commandBar?.shown);
  await expect(hush.chatMenu("ask:6", "Run as Script")).rejects.toMatchObject({ code: "no_item" });
});

test("a step that names a picture outside its script's folder is saved without one", async () => {
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("the second tab", s => s.page?.title === "Second" && !s.answerCard.open);
  await hush.key("e", "cmd");
  await hush.waitFor("the empty panel", s => s.answerCard.open && s.answerCard.inField);
  const turn = async (n: number, send: () => Promise<unknown>) => {
    await hush.type("say Kept⏸ going");
    await hush.key("return");
    await hush.waitFor(`turn ${n} running`, s => run(s, "ask:7")?.state === "running" && run(s, "ask:7").session != null);
    await send();
    writeFileSync(join(hush.dir, "ask/7/go"), "");
    return run(await hush.waitFor(`turn ${n} done`, s => run(s, "ask:7")?.turns === n && run(s, "ask:7").state === "done"), "ask:7").script;
  };
  const shot = readFileSync(await hush.capture("step-shot")).toString("base64");
  const step = { tool: "execute", args: { task: "lent-1" }, to: fixtures.url("/second") };
  const id = await turn(1, () => hush.call("run.step", { run: "ask:7", step, shot }));
  expect(readdirSync(join(hush.dir, "scripts", id))).toEqual(["0.jpg"]);

  writeFileSync(join(hush.dir, "beside.jpg"), "not a step's picture");
  // Past its 200 frames a recording takes no more, and only a step with no frame falls back to the name it carries.
  await turn(2, async () => {
    for (let i = 1; i < 200; i++) await hush.call("run.step", { run: "ask:7", step });
    for (const name of ["0.jpg", "../../beside.jpg"]) await hush.call("run.step", { run: "ask:7", step: { ...step, shot: name } });
  });
  expect({ late: saved(id).steps.slice(200).map((s: any) => s.shot ?? null), files: readdirSync(join(hush.dir, "scripts", id)).sort() })
    .toEqual({ late: ["200.jpg", null], files: ["0.jpg", "200.jpg"] });
});
