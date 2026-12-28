import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { ControlClient } from "../../agent/src/control";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center } from "../lib/sidebar";

// S7 handoff: an agent at a step only the user can do calls handoff, Hush notifies the user without showing a window and refuses
// the agent's actions, and the user's Done or Cancel in the task's bar answers the waiting call, or reaches the agent as an
// event once every call gave up. Hush keeps the notification center's delegate after the engine's startup sets its own,
// so a click on an ask still reaches Hush.
// S21 staged approval: an agent that filled in a send calls approve with the Send button's ref, and the user's own click on
// the outlined button is the OK and the send at once, while Reject says no. Both ride the same waiter as a handoff.
// A call made while the user holds the page waits in Hush, and Hand back wakes it. Until then the page acts like the user's
// own tab: its dialogs, asks, uploads, downloads and links are theirs.
const fixtures = serveFixtures();
let hush: Hush;
let mcp: Mcp;

beforeAll(async () => {
  hush = await Hush.launch("handoff", { args: ["--host-resolver-rules=MAP pay.test 127.0.0.1, MAP wrap.test 127.0.0.1, MAP shop.dyndns.org 127.0.0.1, MAP pay.dyndns.org 127.0.0.1", "--hush-working-for", "0"] });
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
});

afterAll(async () => {
  fixtures.stop();
  expect(await mcp.close()).toBe(0);
  expect(mcp.stderr).toBe("");
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const task = (s: any, name = "signin") => s.tasks.find((t: any) => t.name === name);
// The rows live in the Ask Claude panel, which the first test opens for the rest of the file.
const row = (s: any, name = "signin") => s.answerCard.historyMenu?.groups.flatMap((g: any) => g.rows).find((a: any) => a.name === name);
const panel = (name = "signin") => hush.panel(name);
const logged = (name = "signin") => readFileSync(join(hush.dir, "tasks", name, "log.jsonl"), "utf8").trim().split("\n")
  .map(l => JSON.parse(l).event).filter((e: string) => /^(handoff|approval|paused|resumed)/.test(e));

const signIn = "Sign in to the portal.";
const duo = "Approve the sign-in on your phone.";
const send = "Send the message to the team.";

const compose = (text: string) =>
  `await page.goto(${JSON.stringify(fixtures.url("/compose"))}); await page.locator('textarea').fill(${JSON.stringify(text)})`;
const sendRef = async () => (await mcp.tool("snapshot", { task: "mail" })).text.match(/button "Send" \[ref=(\w+)\]/)![1]!;
// Each document has its own mark, so a Pay whose mark isn't the one on the iframe's line is in the frame.
const framedRef = async (name: string, page?: string) => (await mcp.tool("snapshot", { task: name, page })).text
  .match(/- iframe [^\n]*\[ref=(\w{4})e\d+\][^\n]*:\n[\s\S]*?button "Pay" \[ref=((?!\1)\w{4}e\d+)\]/)?.[2];
const outline = "return await page.evaluate(() => { const b = document.querySelector('button'); return b.style.outline + '|' + b.style.outlineOffset })";

test("a handoff waits with a notification and no window, the user's click on it peeks, and Done answers the call", async () => {
  await hush.key("e", "cmd");
  await hush.waitFor("the Ask Claude panel", s => s.answerCard.open && s.answerCard.shown);
  expect((await mcp.tool("task_start", { name: "signin", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "signin", code: `await page.goto(${JSON.stringify(fixtures.url("/signin"))})` })).isError).toBe(false);

  const call = mcp.tool("handoff", { task: "signin", message: `  ${signIn}  ` });
  const waiting = await hush.waitFor("the handoff", s => task(s)?.reason === "handoff");
  expect(task(waiting)).toMatchObject({ state: "paused", handoff: signIn, shownInCard: false, card: null });
  // The sidebar names the task that needs the user, and its row opens the page.
  expect(waiting.sidebar.claude.rows).toMatchObject([{ task: "signin", title: "signin", needsYou: true, shown: false }]);
  expect(waiting.notifications).toEqual([{ task: "signin", title: "Claude needs you", subtitle: "signin in General", body: signIn }]);
  const listed = await hush.chatList();
  expect(row(listed)).toMatchObject({ needsYou: true, mark: "needsYou", title: "signin" });
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  expect(waiting.toolbar.ask).toMatchObject({ spins: false, dot: "orange", label: "Ask Claude ⌘E\nsignin needs you" });
  expect(waiting.app.active).toBe(false);

  // An older agent asks with no wait, so Hush refuses it at once.
  await expect(hush.call("task.act", { name: "signin" })).rejects.toMatchObject({ code: "paused",
    reason: expect.stringContaining(`Task signin waits on the user for the handoff "${signIn}", so nothing ran.`) });
  expect((await mcp.tool("task_list", {})).text).toStartWith(`signin (general) paused, held here, waiting on the user: ${signIn}`);

  await hush.call("debug.notification", { task: "signin" });
  const shown = await hush.waitFor("the card", s => task(s)?.shownInCard && task(s).card && task(s).pages[0].visibility === "visible");
  expect(task(shown)).toMatchObject({ key: false, shownInCard: true });
  expect(task(shown).card.bar).toMatchObject({ needsYou: true, message: signIn, button: null });
  expect(task(shown).card.bar.done).not.toBeNull();
  // The strip's orange line runs along its bottom 2 pt, so the ask's buttons stop 8 pt above it or the line cuts them.
  const strip = task(shown).card.bar;
  for (const button of [strip.done, strip.cancel]) expect(button.y + button.h).toBeLessThanOrEqual(strip.frame.y + strip.frame.h - 10);
  expect(task(shown).card.bar.doneFill).toBe("systemOrangeColor");
  expect(task(shown).card.bar.cancel).not.toBeNull();
  // A task with no chat carries its ask on the strip, and the sidebar row marks the page it shows.
  expect(shown.sidebar.claude.rows).toMatchObject([{ task: "signin", needsYou: true, shown: true }]);
  expect(shown.app.active).toBe(false);
  await panel().capture("handoff");

  // The user's clicks in the page are the handoff's whole point, so they don't turn it into a takeover.
  await panel().click(...center(task(shown).card.frame));
  const signed = await hush.waitFor("the user's sign-in", s => task(s).pages[0].title === "Signed in");
  expect(task(signed)).toMatchObject({ reason: "handoff", shownInCard: true, card: { bar: { needsYou: true, message: signIn } } });

  await panel().click(...center(task(signed).card.bar.done));
  const answered = await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("Done never answered the handoff call") })]);
  expect(answered.isError).toBe(false);
  expect(answered.text).toStartWith(`done: the user finished: ${signIn}\npage p1: Signed in`);
  // Done answers the call and takes the user back to their tab.
  const after = await hush.waitFor("the task running and back on the tab", s => task(s)?.state === "running" && !task(s)?.shownInCard);
  expect(task(after)).toMatchObject({ handoff: null, shownInCard: false, card: null });
  expect(after.sidebar.claude.rows.find((r: any) => r.task === "signin")).toMatchObject({ needsYou: false, shown: false });
  const tab = after.tabs.general.active;
  const back = after;
  // The shown tab comes back exactly as it was, its own page in the card and its own row raised.
  expect(back.page?.url).toBe(waiting.page?.url);
  expect(back.panes).toEqual(waiting.panes);
  expect(back.pages.find((p: any) => p.tab === tab)?.visibility).toBe("visible");
  expect(back.sidebar.rows.find((r: any) => r.id === tab)?.raised).toBe(true);
  await hush.capture("s4-back");
  expect(after.notifications).toEqual([]);
  const running = await hush.chatList();
  expect(row(running)).toMatchObject({ needsYou: false, mark: "task", spins: false });
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  expect(after.toolbar.ask).toMatchObject({ dot: null, label: "Ask Claude ⌘E" });

  // The answer already told the agent, so no resumed event follows it.
  const ran = await mcp.tool("execute", { task: "signin", code: "return await page.title()" });
  expect(ran.text).toStartWith("value: Signed in");
  expect(ran.text).not.toContain("events:");
  expect(logged()).toEqual(["handoff", "handoff_done"]);

  // The user finished a handoff on 127.0.0.1 in General, so a task in another Space hears the sign-in may be there.
  const other = await mcp.tool("task_start", { name: "elsewhere", space: "campus", allow: ["127.0.0.1"] });
  expect(other.text).toStartWith("task elsewhere in campus, started\nnote: the user used 127.0.0.1 in the General Space (today), so a sign-in " +
    "it needs may be in General. If a page lands signed out, start the job there rather than asking the user to sign in\npages:\n");
  expect((await mcp.tool("task_end", { task: "elsewhere" })).text).toBe("ended elsewhere");
});

test("a handoff that runs out comes back pending, asking again doesn't notify twice, and a later Cancel arrives as an event", async () => {
  const first = await mcp.tool("handoff", { task: "signin", message: duo, wait_s: 1 });
  expect(first.isError).toBe(true);
  expect(first.text).toStartWith("handoff_pending: the user hasn't answered in 1 s. The task keeps waiting in Hush");
  expect((await mcp.tool("handoff", { task: "signin", message: duo, wait_s: 1 })).text).toStartWith("handoff_pending:");
  const waiting = await hush.state();
  expect(task(waiting)).toMatchObject({ state: "paused", handoff: duo });
  expect(waiting.notifications.map((n: any) => n.body)).toEqual([duo]);
  expect(logged()).toEqual(["handoff", "handoff_done", "handoff"]);

  await hush.click(...center(waiting.sidebar.claude.rows.find((r: any) => r.task === "signin").frame));
  let shown = await hush.waitFor("the card from the sidebar row", s => task(s)?.shownInCard);
  // A click on the sidebar's own tab row goes back to it without changing the page.
  const tab = shown.tabs.general.active;
  await hush.click(...center(shown.sidebar.rows.find((r: any) => r.id === tab).frame));
  const left = await hush.waitFor("back on the tab row", s => !task(s)?.shownInCard);
  expect(left.page?.url).toBe(shown.pages.find((p: any) => p.tab === tab)?.url ?? left.page?.url);
  expect(left.panes.map((pane: any) => pane.tab)).toEqual(shown.panes.map((pane: any) => pane.tab));
  await hush.click(...center(waiting.sidebar.claude.rows.find((r: any) => r.task === "signin").frame));
  shown = await hush.waitFor("the card again", s => task(s)?.shownInCard);
  await panel().click(...center(task(shown).card.bar.cancel));
  const after = await hush.waitFor("the task running and back on the tab", s => task(s)?.state === "running" && !task(s)?.shownInCard);
  expect(after.notifications).toEqual([]);

  // No call heard the Cancel, so the next step hears it first and runs nothing.
  const told = await mcp.tool("execute", { task: "signin", code: "return 1" });
  expect(told.text).toStartWith(`handed_back: the user pressed Cancel on the handoff "${duo}", so nothing ran\n`);
  expect(told.text).toContain("events:\n  the user cancelled the handoff, so stop that step and tell the user what you needed");
  expect((await mcp.tool("execute", { task: "signin", code: "return 1" })).text).toStartWith("value: 1\n");
  expect(logged()).toEqual(["handoff", "handoff_done", "handoff", "handoff_cancelled"]);
});

test("an approval outlines the control, the user's click on it is the OK and the send, and the peek stays to show it", async () => {
  expect((await mcp.tool("task_start", { name: "mail", space: "general", allow: ["127.0.0.1", "shop.dyndns.org", "pay.test"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "mail", code: compose("See you at 3") })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "mail", code: "await page.setViewportSize({ width: 900, height: 700 })" })).isError).toBe(false);

  // The rows wait while the panel is closed, so the panel opens on the row's new state with no swap.
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open && !s.answerCard.shown);
  const call = mcp.tool("approve", { task: "mail", summary: `  ${send}  `, ref: await sendRef() });
  await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval");
  await hush.key("e", "cmd");
  await hush.waitFor("the panel open", s => s.answerCard.open && s.answerCard.shown);
  const waiting = await hush.chatList();
  expect(row(waiting, "mail")).toMatchObject({ needsYou: true, mark: "needsYou" });
  expect(task(waiting, "mail")).toMatchObject({ state: "paused", approval: send, handoff: null, shownInCard: false, card: null });
  expect(waiting.notifications).toEqual([{ task: "mail", title: "Claude wants your OK", subtitle: "mail in General", body: send }]);
  await expect(hush.call("task.act", { name: "mail" })).rejects.toMatchObject({ code: "paused",
    reason: expect.stringContaining(`Task mail waits on the user's OK for "${send}", so nothing ran.`) });
  expect((await mcp.tool("task_list", {})).text).toContain(`mail (general) paused, held here, waiting on the user's OK: ${send}`);

  await hush.call("debug.notification", { task: "mail" });
  const shown = await hush.waitFor("the card", s => task(s, "mail")?.shownInCard && task(s, "mail").pages[0].visibility === "visible");
  expect(task(shown, "mail").card.bar).toMatchObject({ needsYou: true, message: send, button: null });
  expect(task(shown, "mail").card.bar.reject).not.toBeNull();
  expect(task(shown, "mail").card.bar.done).toBeNull();
  await panel("mail").capture("approval");
  const area = task(shown, "mail").card.frame;
  await panel("mail").click(area.x + area.w / 2, area.y + area.h * 0.75);

  const answered = await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("The user's click never answered the approve call") })]);
  expect(answered.text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Sent: See you at 3`);
  const after = await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
  expect(task(after, "mail")).toMatchObject({ approval: null, shownInCard: true, card: { bar: { needsYou: false, button: "Take over" } } });
  expect(after.notifications).toEqual([]);
  // A second click often follows the user's OK, and by then the page is Claude's again.
  await panel("mail").click(area.x + area.w / 2, area.y + area.h * 0.75);
  const again = await hush.waitFor("the hint", s => task(s, "mail")?.card?.bar.hint === "click");
  expect(task(again, "mail").state).toBe("running");
  expect(row(await hush.chatList(), "mail")).toMatchObject({ needsYou: false, mark: "task", spins: false });

  // The answer already told the agent, and the outline went with the stage.
  const ran = await mcp.tool("execute", { task: "mail", code: outline });
  expect(ran.text).toStartWith("value: |\n");
  expect(ran.text).not.toContain("events:");
  expect(logged("mail")).toEqual(["approval", "approval_done"]);

  // The card sizes the page it shows.
  const held = await mcp.tool("execute", { task: "mail", code: "return await page.evaluate(() => [innerWidth, innerHeight].join('x'))" });
  expect(held.text).toStartWith(`value: ${task(after, "mail").card.frame.w}x${task(after, "mail").card.frame.h}\n`);
  expect((await mcp.tool("execute", { task: "mail", code: "await page.setViewportSize({ width: 800, height: 600 })" })).text)
    .toStartWith("size_refused: the page shows in Hush's card, which sets its size");
});

test("an approval that runs out comes back pending, and Reject arrives as an event with nothing sent", async () => {
  expect((await mcp.tool("execute", { task: "mail", code: compose("Never mind") })).isError).toBe(false);
  const ref = await sendRef();
  const first = await mcp.tool("approve", { task: "mail", summary: send, ref, wait_s: 1 });
  expect(first.isError).toBe(true);
  expect(first.text).toStartWith("approval_pending: the user hasn't answered in 1 s. The task keeps waiting in Hush, so call approve again with the same summary and ref");
  expect((await mcp.tool("approve", { task: "mail", summary: send, ref, wait_s: 1 })).text).toStartWith("approval_pending:");
  const waiting = await hush.state();
  expect(task(waiting, "mail")).toMatchObject({ state: "paused", approval: send, shownInCard: true });
  expect(waiting.notifications.map((n: any) => n.body)).toEqual([send]);

  await panel("mail").click(...center(task(waiting, "mail").card.bar.reject));
  // Reject takes the user back to their tab.
  const after = await hush.waitFor("the task running and back", s => task(s, "mail")?.state === "running" && !task(s, "mail")?.shownInCard);
  expect(after.notifications).toEqual([]);

  const told = await mcp.tool("execute", { task: "mail", code: "return await page.title()" });
  expect(told.text).toStartWith(`handed_back: the user pressed Reject on "${send}", so nothing ran\n`);
  expect(told.text).toContain("events:\n  the user rejected the step you staged, so don't do it and tell the user");
  expect((await mcp.tool("execute", { task: "mail", code: "return await page.title()" })).text).toStartWith("value: Compose");
  expect((await mcp.tool("execute", { task: "mail", code: outline })).text).toStartWith("value: |\n");
  // Off the card, the page takes back the size the agent gave it.
  const size = await mcp.tool("execute", { task: "mail", code: `await page.waitForFunction(() => innerWidth === 900 && innerHeight === 700, null, { timeout: 5000 });
    await page.setViewportSize({ width: 1280, height: 800 }); return await page.evaluate(() => [innerWidth, innerHeight].join("x"))` });
  expect(size.text).toStartWith("value: 1280x800\n");
  expect(logged("mail")).toEqual(["approval", "approval_done", "approval", "approval_rejected"]);
});

// A frame from another site can be a payment form, so the bar names the site of the frame that holds the control, where
// a private suffix like dyndns.org splits sites and an opaque frame is always another's. The outline goes inside a
// control that a frame or a clipping card leaves no room around, unless the control is too small to show it there.
const shop = (path: string) => fixtures.url(path).replace("127.0.0.1", "shop.dyndns.org");
const button = (depth: number) => "page" + '.frameLocator("#f")'.repeat(depth) + '.getByRole("button", { name: "Pay" })';
for (const [where, url, depth, line, offset, spot] of [
  ["its page's own site", fixtures.url("/checkout"), 1, "", "-5px", "fill"],
  ["another site", fixtures.url("/checkout?pay.test"), 1, "\nIn a frame from pay.test", "-5px", "fill"],
  ["a third site, inside a frame from another", fixtures.url("/checkout?wrap.test,pay.test"), 2, "\nIn a frame from pay.test", "-5px", "fill"],
  ["another site under a private suffix", shop("/checkout?pay.dyndns.org"), 1, "\nIn a frame from pay.dyndns.org", "-5px", "fill"],
  ["a data: URL", fixtures.url("/checkout?data"), 1, "\nIn a frame from another site", "-5px", "fill"],
  ["its page's own site, in a clipping card", fixtures.url("/checkout?clip"), 1, "", "-5px", "clip"],
  ["its page's own site, 8 px wide", fixtures.url("/checkout?tiny"), 1, "", "2px", "tiny"],
] as const) {
  test(`an approval on a control in a frame from ${where} takes the user's real click, names the frame's site, and the frame's own script clicks approve nothing`, async () => {
    const pay = `Pay the fee in a frame from ${where}.`;
    const read = `const b = ${button(depth)}; return [await b.getAttribute("style"), await b.getAttribute("data-hush-stage")]`;
    const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(url)}); await ${button(depth)}.waitFor()` });
    expect(opened.isError).toBe(false);
    const before = (await mcp.tool("execute", { task: "mail", code: read })).text.split("\n")[0];
    expect(before).toEndWith(",null]");
    const ref = await framedRef("mail");
    expect(ref).toBeDefined();

    const call = mcp.tool("approve", { task: "mail", summary: pay, ref: ref! });
    let answer: any = null;
    call.then(result => { answer = result });
    const waiting = await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval");
    // The frame saw its button marked and clicked it from its own script twenty times with the stage armed, and its title
    // says where the outline went.
    await hush.waitFor("the frame's script clicks", s => task(s, "mail")?.pages[0]?.title === `Checkout, script clicked, outline at ${offset}`);
    await Bun.sleep(300);
    expect(answer).toBeNull();
    expect(task(await hush.state(), "mail")).toMatchObject({ state: "paused", reason: "approval", approval: pay });

    await hush.call("debug.notification", { task: "mail" });
    const shown = await hush.waitFor("the card", s => task(s, "mail")?.shownInCard);
    expect(task(shown, "mail").card.bar.message).toBe(pay);
    expect(task(shown, "mail").card.bar.instruction).toBe("Click the outlined control on Claude's page to do it.");
    expect(task(shown, "mail").card.bar.askFrame).toBe(line ? line.trim() : null);
    await panel("mail").capture(`approval-frame-${url.split("?")[1]?.replace(",", "-") ?? "own"}`);
    const area = task(shown, "mail").card.frame;
    const frame = { x: area.x + area.w * 0.1, y: area.y + area.h * 0.55 };
    const [x, y] = spot === "fill" ? [area.x + area.w / 2, area.y + area.h * 0.75] : spot === "clip" ? [frame.x + 80, frame.y + 40] : [frame.x + 4, frame.y + 4];
    await panel("mail").click(x, y);
    const answered = await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("The user's click never answered the approve call") })]);
    expect(answered.text).toStartWith(`approved: the user clicked it: ${pay}\npage p1: Paid, Checkout, script clicked, outline at ${offset}`);
    await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
    expect((await mcp.tool("execute", { task: "mail", code: read })).text.split("\n")[0]).toBe(before);
  });
}

// A web component keeps its button in an open shadow root, which a selector on the document never reaches.
// WebKit writes a style attribute out again once a script edits it, so the check reads the style the button has.
const inShadow = `return await page.evaluate(() => { const b = document.querySelector("#open").shadowRoot.querySelector("button"); return [b.style.cssText, b.getAttribute("data-hush-stage")].join("|") })`;
test("an approval on a control in an open shadow root outlines it, and the user's real click on it is the OK and the send", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/shadow"))}); await page.getByRole("button", { name: "Send" }).waitFor()` });
  expect(opened.isError).toBe(false);
  const before = (await mcp.tool("execute", { task: "mail", code: inShadow })).text.split("\n")[0];
  const call = mcp.tool("approve", { task: "mail", summary: send, ref: await sendRef(), wait_s: 30 });
  let answer: any = null;
  call.then(result => { answer = result });
  await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval" || answer !== null);
  expect(answer).toBeNull();
  await hush.call("debug.notification", { task: "mail" });
  const shown = await hush.waitFor("the card", s => task(s, "mail")?.shownInCard);
  await panel("mail").capture("approval-shadow");
  const area = task(shown, "mail").card.frame;
  await panel("mail").click(area.x + area.w / 2, area.y + area.h * 0.75);
  const answered = await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("The user's click never answered the approve call") })]);
  expect(answered.text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Sent from the shadow`);
  await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
  expect((await mcp.tool("execute", { task: "mail", code: inShadow })).text.split("\n")[0]).toBe(before);
});

test("an approval outlines its control on a page whose form names its fields after its own members, and the user's real click on it is the OK and the send", async () => {
  expect((await mcp.tool("execute", { task: "mail", code: compose("See you at 5") })).isError).toBe(false);
  const ref = await sendRef();
  expect((await mcp.tool("execute", { task: "mail", code: `await page.evaluate(() => document.body.insertAdjacentHTML("beforeend",
    '<form name="querySelectorAll"><input type="hidden" name="shadowRoot"><input type="hidden" name="shadowRoot"></form>'))` })).isError).toBe(false);
  const call = mcp.tool("approve", { task: "mail", summary: send, ref, wait_s: 30 });
  let answer: any = null;
  call.then(result => { answer = result });
  await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval" || answer !== null);
  expect(answer).toBeNull();
  await hush.call("debug.notification", { task: "mail" });
  const area = task(await hush.waitFor("the card", s => task(s, "mail")?.shownInCard), "mail").card.frame;
  await panel("mail").click(area.x + area.w / 2, area.y + area.h * 0.75);
  const answered = await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("The user's click never answered the approve call") })]);
  expect(answered.text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Sent: See you at 5`);
  await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
});

// The page moves its marked button into a closed shadow root, which no script of Hush's can reach but the agent's ref still holds.
test("an approval on a control the page hides where the arm can't reach answers bad_ref and leaves no mark", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/shadow?hide"))}); await page.getByRole("button", { name: "Send" }).waitFor()` });
  expect(opened.isError).toBe(false);
  const ref = await sendRef();
  const missed = await mcp.tool("approve", { task: "mail", summary: send, ref, wait_s: 30 });
  expect(missed.isError).toBe(true);
  expect(missed.text).toStartWith(`bad_ref: ${ref} sits where approve can't outline it, so take a new snapshot`);
  const after = await hush.waitFor("the page's word on its mark", s => task(s, "mail")?.pages[0]?.title.startsWith("Hidden"));
  expect(task(after, "mail")).toMatchObject({ state: "running", approval: null, reason: null });
  expect(task(after, "mail").pages[0].title).toBe("Hidden, clear");
});

// The agent stages the control on the page it picked, which needn't be the one the task's window shows.
test("an approval on a page the task doesn't show names a frame from another site against that page's own site", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout?pay.test"))});
    await ${button(1)}.waitFor();
    const other = await context.newPage(); await other.goto(${JSON.stringify(fixtures.url("/hello").replace("127.0.0.1", "pay.test"))}); use("p1")` });
  expect(opened.isError).toBe(false);
  const ref = await framedRef("mail", "p1");
  expect(ref).toBeDefined();
  const pay = "Pay the fee on the first page.";
  const call = mcp.tool("approve", { task: "mail", summary: pay, ref: ref! });
  const waiting = await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval");
  expect(task(waiting, "mail").pages.map((p: any) => p.url.replace(/:\d+/, ""))).toEqual(["http://127.0.0.1/checkout?pay.test", "http://pay.test/hello"]);
  await hush.call("debug.notification", { task: "mail" });
  const shown = await hush.waitFor("the card", s => task(s, "mail")?.shownInCard);
  expect(task(shown, "mail").card.bar).toMatchObject({ message: pay, instruction: "Click the outlined control on Claude's page to do it.",
                                                      askFrame: "In a frame from pay.test" });
  await panel("mail").click(...center(task(shown, "mail").card.bar.reject));
  expect((await call).text).toStartWith(`rejected: the user said no to: ${pay}`);
  await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
  expect((await mcp.tool("execute", { task: "mail", code: `await use("p2").close(); use("p1"); return pages().length` })).text).toStartWith("value: 1\n");
});

// The user's click can't land on a control whose frame left, so approve answers at once and the bar drops the ask.
test("an approval whose frame leaves its page once outlined comes back lost at once, and the bar drops the ask", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout?pay.test,flee"))}); await ${button(2)}.waitFor()` });
  expect(opened.isError).toBe(false);
  const ref = await framedRef("mail");
  expect(ref).toBeDefined();
  const call = mcp.tool("approve", { task: "mail", summary: "Pay the fee in a frame that leaves.", ref: ref!, wait_s: 30 });
  await hush.waitFor("the approval", s => task(s, "mail")?.reason === "approval");
  const asked = Date.now();
  const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its frame left") })]);
  // The frame leaves 0.6 s after its outline shows, which came before the ask.
  expect(Date.now() - asked).toBeLessThan(2_000);
  expect(lost.isError).toBe(true);
  expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
  const after = await hush.waitFor("the task running", s => task(s, "mail")?.state === "running");
  expect(task(after, "mail")).toMatchObject({ approval: null, reason: null });
  expect(after.notifications).toEqual([]);
  expect(logged("mail").slice(-2)).toEqual(["approval", "approval_lost"]);
  expect((await mcp.tool("execute", { task: "mail", code: "return 1" })).text).not.toContain("events:");
});

// The frame goes while approve builds the stage, before its watchers listen, so only the failed step says it went.
test("an approval whose frame goes the moment it is outlined comes back lost at once, and nothing waits on the user", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout?vanish"))}); await ${button(1)}.waitFor()` });
  expect(opened.isError).toBe(false);
  const ref = await framedRef("mail");
  expect(ref).toBeDefined();
  const asked = Date.now();
  const call = mcp.tool("approve", { task: "mail", summary: "Pay the fee in a frame that goes.", ref: ref!, wait_s: 30 });
  const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its frame went") })]);
  expect(Date.now() - asked).toBeLessThan(2_000);
  expect(lost.isError).toBe(true);
  expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
  expect(task(await hush.state(), "mail")).toMatchObject({ state: "running", approval: null, reason: null });
  expect((await mcp.tool("execute", { task: "mail", code: `return await page.evaluate(() => document.querySelectorAll("iframe").length)` })).text).toStartWith("value: 0\n");
});

// The frame goes as soon as the mark lands on its control, before the arm can put a listener in it, so nothing in the frame says it went.
test("an approval whose frame goes the moment its control is marked comes back lost at once", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout?drop"))}); await ${button(1)}.waitFor()` });
  expect(opened.isError).toBe(false);
  const ref = await framedRef("mail");
  expect(ref).toBeDefined();
  const asked = Date.now();
  const call = mcp.tool("approve", { task: "mail", summary: "Pay the fee in a frame that goes.", ref: ref!, wait_s: 30 });
  const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its frame went") })]);
  expect(Date.now() - asked).toBeLessThan(2_000);
  expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
  expect(lost.isError).toBe(true);
  expect(task(await hush.state(), "mail")).toMatchObject({ state: "running", approval: null, reason: null });
  expect((await mcp.tool("execute", { task: "mail", code: `return await page.evaluate(() => document.querySelectorAll("iframe").length)` })).text).toStartWith("value: 0\n");
});

// The mark sends the page to a new document, and a test hold keeps WebKit's arm back until that document commits.
test("an approval whose page loads a new document the moment its control is marked comes back lost at once", async () => {
  const opened = await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout?top"))}); await ${button(1)}.waitFor()` });
  expect(opened.isError).toBe(false);
  const ref = await framedRef("mail");
  expect(ref).toBeDefined();
  await hush.call("debug.holdArm", { ms: 600 });
  try {
    const asked = Date.now();
    const call = mcp.tool("approve", { task: "mail", summary: "Pay the fee on a page that moves on.", ref: ref!, wait_s: 30 });
    const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its page moved on") })]);
    expect(Date.now() - asked).toBeLessThan(2_500);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect(task(await hush.state(), "mail")).toMatchObject({ state: "running", approval: null, reason: null });
  expect((await mcp.tool("execute", { task: "mail", code: "return page.url()" })).text.split("\n")[0]).toContain(fixtures.url("/hello"));

  // The page can also leave while a call runs in its frame, which WebKit can leave unanswered, so the commit ends the call.
  await mcp.tool("execute", { task: "mail", code: `await page.goto(${JSON.stringify(fixtures.url("/checkout"))}); await ${button(1)}.waitFor()` });
  const began = Date.now();
  const ended = await mcp.tool("execute", { task: "mail", timeout_ms: 8000, code: `return await ${button(1)}.evaluate(() => { top.location.href = "/hello"; return new Promise(() => {}) })` });
  expect(ended.text).toContain("the frame went with its page");
  expect(Date.now() - began).toBeLessThan(2_000);
});

const topRef = async (name: string) => (await mcp.tool("snapshot", { task: name })).text.match(/button "Pay" \[ref=(\w+)\]/)?.[1];
// Each of these tasks stages Pay on a page of its own, and the page leaves 0.6 s after its outline shows, which came before the ask.
const stagedThenLost = async (name: string, open: string, leave?: () => Promise<unknown>) => {
  expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: name, code: open })).isError).toBe(false);
  const ref = await topRef(name);
  expect(ref).toBeDefined();
  const call = mcp.tool("approve", { task: name, summary: "Pay the fee on a page that goes.", ref: ref!, wait_s: 30 });
  await hush.waitFor("the approval", s => task(s, name)?.reason === "approval");
  await leave?.();
  const asked = Date.now();
  const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its page went") })]);
  expect(Date.now() - asked).toBeLessThan(2_000);
  expect(lost.isError).toBe(true);
  expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
  const after = await hush.waitFor("the task running", s => task(s, name)?.state === "running");
  expect(task(after, name)).toMatchObject({ approval: null, reason: null });
  expect(after.notifications).toEqual([]);
  return lost;
};

const goto = (path: string) => `await page.goto(${JSON.stringify(fixtures.url(path))})`;

// Only a page a script opened may close itself, so the task's first page opens the one that stages.
test("an approval whose page closes itself once outlined comes back lost at once", async () => {
  await stagedThenLost("shut", `${goto("/popup")}; await Promise.all([context.waitForEvent("page"), page.click("#pay")])`);
  expect(task(await hush.state(), "shut").pages.map((p: any) => p.url)).toEqual([fixtures.url("/popup")]);
  expect((await mcp.tool("task_end", { task: "shut" })).isError).toBe(false);
});

// A test has no chrome://kill on WebKit, so debug.kill ends the task page's web process the way a crash would.
test("an approval whose page's web process ends comes back lost at once", async () => {
  const lost = await stagedThenLost("gone", goto("/pay"), () => hush.call("debug.kill", { task: "gone" }));
  expect(lost.text).toContain("crashed");
  expect(task(await hush.state(), "gone").pages).toEqual([]);
  expect((await mcp.tool("task_end", { task: "gone" })).isError).toBe(false);
});

// A crash closes the page while a test hold keeps the arm back, so the arm finds the stage's page gone.
test("an approval whose page closes while its stage is built comes back lost at once", async () => {
  expect((await mcp.tool("task_start", { name: "built", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "built", code: goto("/pay") })).isError).toBe(false);
  const ref = await topRef("built");
  expect(ref).toBeDefined();
  const log = join(hush.dir, "hush.log");
  const holds = () => readFileSync(log, "utf8").split("\n").filter(l => l.includes("stage: a test holds the arm")).length;
  const was = holds();
  await hush.call("debug.holdArm", { ms: 1500 });
  try {
    const call = mcp.tool("approve", { task: "built", summary: "Pay the fee on a page that closes.", ref: ref!, wait_s: 30 });
    for (const start = Date.now(); holds() === was && Date.now() - start < 5_000;) await Bun.sleep(50);
    expect(holds()).toBe(was + 1);
    await hush.call("debug.kill", { task: "built" });
    const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its page closed") })]);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect(task(await hush.state(), "built")).toMatchObject({ state: "running", approval: null, reason: null, pages: [] });
  expect((await mcp.tool("task_end", { task: "built" })).isError).toBe(false);
});

// The mark sends the page itself to a new document, and a test hold keeps WebKit's arm back until that document commits.
test("an approval whose control's own page loads a new document the moment it is marked comes back lost at once", async () => {
  expect((await mcp.tool("task_start", { name: "moved", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "moved", code: goto("/pay?top") })).isError).toBe(false);
  const ref = await topRef("moved");
  expect(ref).toBeDefined();
  await hush.call("debug.holdArm", { ms: 600 });
  try {
    const asked = Date.now();
    const lost = await mcp.tool("approve", { task: "moved", summary: "Pay the fee on a page that moves on.", ref: ref!, wait_s: 30 });
    expect(Date.now() - asked).toBeLessThan(2_500);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect(task(await hush.state(), "moved")).toMatchObject({ state: "running", approval: null, reason: null });
  expect((await mcp.tool("execute", { task: "moved", code: "return page.url()" })).text.split("\n")[0]).toContain(fixtures.url("/hello"));
  expect((await mcp.tool("task_end", { task: "moved" })).isError).toBe(false);
});

// A test hold keeps WebKit's arm call open, and the page leaves 0.6 s after its outline shows, so WebKit never answers the call and only its 3 s timeout ends it.
test("an approval whose page leaves while the arm's call is in flight comes back lost when the call times out", async () => {
  expect((await mcp.tool("task_start", { name: "inflight", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "inflight", code: goto("/pay?flee") })).isError).toBe(false);
  const ref = await topRef("inflight");
  expect(ref).toBeDefined();
  const holds = () => hush.log().split("stage: a test holds the arm inside its call").length - 1;
  const was = holds();
  await hush.call("debug.holdArm", { ms: 1500, inside: true });
  try {
    const asked = Date.now();
    const call = mcp.tool("approve", { task: "inflight", summary: "Pay the fee on a page that leaves mid-arm.", ref: ref!, wait_s: 30 });
    const lost = await Promise.race([call, Bun.sleep(8_000).then(() => { throw new Error("approve kept waiting after its page left") })]);
    expect(holds()).toBe(was + 1);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
    const took = Date.now() - asked;
    expect(took).toBeGreaterThan(2_900);
    expect(took).toBeLessThan(5_000);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect(task(await hush.state(), "inflight")).toMatchObject({ state: "running", approval: null, reason: null });
  expect((await mcp.tool("execute", { task: "inflight", code: "return page.url()" })).text.split("\n")[0]).toContain(fixtures.url("/hello"));
  expect((await mcp.tool("task_end", { task: "inflight" })).isError).toBe(false);
});

const lookups = () => readFileSync(join(hush.dir, "hush.log"), "utf8").split("\n").filter(l => l.includes("stage: a test holds the page lookup")).length;
// A test hold keeps the stage's page lookup back while the page's web process ends, so the stage finds no page to drive.
const closedAtLookup = async (name: string, open: string, refOf: () => Promise<string | undefined>) => {
  expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: name, code: open })).isError).toBe(false);
  const ref = await refOf();
  expect(ref).toBeDefined();
  const was = lookups();
  await hush.call("debug.holdArm", { ms: 1500, lookup: true });
  try {
    const call = mcp.tool("approve", { task: name, summary: "Pay the fee on a page that closes.", ref: ref!, wait_s: 30 });
    for (const start = Date.now(); lookups() === was && Date.now() - start < 5_000;) await Bun.sleep(50);
    expect(lookups()).toBe(was + 1);
    await hush.call("debug.kill", { task: name });
    const lost = await Promise.race([call, Bun.sleep(5_000).then(() => { throw new Error("approve kept waiting after its page closed") })]);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect(task(await hush.state(), name)).toMatchObject({ state: "running", approval: null, reason: null, pages: [] });
  expect((await mcp.tool("task_end", { task: name })).isError).toBe(false);
};

test("an approval whose page closes between the mark and the arm comes back lost at once", async () => {
  await closedAtLookup("shut2", goto("/pay"), () => topRef("shut2"));
});

// The button sits left of its frame's view, so the stage asks Hush whether the frame still exists, and the page is gone by then.
test("an approval whose framed control can't show and whose page closes before the frame check comes back lost at once", async () => {
  await closedAtLookup("shut3", `${goto("/checkout?away")}; await ${button(1)}.waitFor()`, () => framedRef("shut3"));
});

// The button sits left of its frame's view and its page loads a new document 150 ms after the mark, inside the hold before the frame check.
test("an approval whose framed control can't show and whose page moves on before the frame check comes back lost at once", async () => {
  expect((await mcp.tool("task_start", { name: "awaytop", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "awaytop", code: `${goto("/checkout?awaytop")}; await ${button(1)}.waitFor()` })).isError).toBe(false);
  const ref = await framedRef("awaytop");
  expect(ref).toBeDefined();
  const was = lookups();
  await hush.call("debug.holdArm", { ms: 600, lookup: true });
  try {
    const lost = await mcp.tool("approve", { task: "awaytop", summary: "Pay the fee in a frame on a page that moves on.", ref: ref!, wait_s: 30 });
    expect(lookups()).toBe(was + 1);
    expect(lost.text).toStartWith("approval_lost: the control you staged is no longer on its page, so take a new snapshot");
    expect(lost.isError).toBe(true);
  } finally {
    await hush.call("debug.holdArm", { ms: 0 });
  }
  expect((await mcp.tool("execute", { task: "awaytop", code: "return page.url()" })).text.split("\n")[0]).toContain(fixtures.url("/hello"));
  expect((await mcp.tool("task_end", { task: "awaytop" })).isError).toBe(false);
});

// WebKit can keep a page that leaves in its back-forward cache, and the stage has to be off it before it goes there.
test("a staged page that leaves and comes back shows no outline and holds no stage", async () => {
  await stagedThenLost("back", goto("/pay?flee"));
  const back = await mcp.tool("execute", { task: "back", code: `await page.goBack(); await page.getByRole("button", { name: "Pay" }).waitFor(); return await page.evaluate(() => { const b = document.querySelector("button");
    return [document.body.dataset.shown, b.style.outline || "none", b.hasAttribute("data-hush-stage")].join(" ") })` });
  expect(back.text).toStartWith("value: fr none false\n");
  expect((await mcp.tool("task_end", { task: "back" })).isError).toBe(false);
});

// The user's own click in a handoff starts on an allowed page, and the card shows whatever it opens.
const inCard = async (name: string, path: string) => {
  expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: name, code: `await page.goto(${JSON.stringify(fixtures.url(path))})` })).isError).toBe(false);
  const call = mcp.tool("handoff", { task: name, message: signIn });
  await hush.waitFor("the handoff", s => task(s, name)?.reason === "handoff");
  await hush.call("debug.notification", { task: name });
  const shown = await hush.waitFor("the card", s => task(s, name)?.shownInCard && task(s, name).pages[0].visibility === "visible");
  const { x, y, w, h } = task(shown, name).card.frame;
  return {
    call, top: () => panel(name).click(x + w / 2, y + h / 4), bottom: () => panel(name).click(x + w / 2, y + h * 3 / 4),
    done: async () => {
      await panel(name).click(...center(task(await hush.state(), name).card.bar.done));
      return await Promise.race([call, Bun.sleep(10_000).then(() => { throw new Error("Done never answered the handoff call") })]);
    },
  };
};
const refusals = (name: string) => readFileSync(join(hush.dir, "tasks", name, "log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l)).filter(l => l.event === "blocked").length;

test("the user's sign-in in a handoff goes through a host the allow list leaves out, and the list holds again after Done", async () => {
  const card = await inCard("away", "/oidc");
  await card.top();
  await hush.waitFor("the consent page", s => task(s, "away").pages[0].title === "Consent");
  await card.top();
  await hush.waitFor("the sign-in back", s => task(s, "away").pages[0].title === "In by tab");
  expect(refusals("away")).toBe(0);
  expect((await card.done()).text).toStartWith(`done: the user finished: ${signIn}\npage p1: In by tab`);
  const consent = `http://pay.test:${new URL(fixtures.url("/")).port}/consent`;
  const refused = await mcp.tool("execute", { task: "away", code: `await page.goto("${consent}")` });
  expect(refused.text).toStartWith("blocked_origin: ");
  // The user's own steps left the page in the history, and going back to it is refused as goto is.
  const back = await mcp.tool("execute", { task: "away", code: `return await page.goBack({ timeout: 5000 }).then(() => "went", error => error.message) + ", at " + page.url()` });
  expect(back.text).toStartWith(`value: page.goBack: net::ERR_BLOCKED_BY_CLIENT at ${consent}`);
  expect(back.text.split("\n")[0]).toEndWith(`, at ${fixtures.url("/oidc-in")}`);
  expect((await mcp.tool("execute", { task: "away", code: "await page.goBack()" })).text).toStartWith("blocked_origin: ");
  expect((await mcp.tool("task_end", { task: "away" })).isError).toBe(false);
});

test("a sign-in window the user opens in a handoff shows in the card and its close brings the opener back", async () => {
  const card = await inCard("window", "/oidc");
  await card.bottom();
  const opened = await hush.waitFor("the window", s => task(s, "window").pages.some((p: any) => p.title === "Consent" && p.visibility === "visible"));
  expect(task(opened, "window").card.bar.pickerTitle).toBe("Page 2 of 2");
  // The user was typing in the opener, so the window and then the opener again take their keys.
  expect(opened.responder.inPage).toBe(true);
  await card.bottom();
  const back = await hush.waitFor("the opener", s => task(s, "window").pages.length === 1 && task(s, "window").pages[0].title === "In by window");
  expect(task(back, "window")).toMatchObject({ shownInCard: true, pages: [{ visibility: "visible" }] });
  expect(back.responder.inPage).toBe(true);
  expect(refusals("window")).toBe(0);
  expect((await card.done()).isError).toBe(false);
  expect((await mcp.tool("task_end", { task: "window" })).isError).toBe(false);
});

test("a file the user saves in a handoff lands in the user's Downloads and the agent hears its path", async () => {
  const card = await inCard("codes", "/codes");
  await card.top();
  await hush.waitFor("the blob's file", s => s.downloads.rows.some((r: any) => r.name === "codes.txt"));
  await card.bottom();
  await hush.waitFor("the attachment", s => s.downloads.rows.some((r: any) => r.name === "handed.txt"));
  const saved = join(hush.dir, "Downloads", "codes.txt");
  expect(readFileSync(saved, "utf8")).toBe("one two\n");
  const answer = await card.done();
  expect(answer.text).toContain(`downloaded ${saved} from `);
  expect(existsSync(join(hush.dir, "tasks", "codes", "downloads"))).toBe(false);
  expect((await mcp.tool("task_end", { task: "codes" })).isError).toBe(false);
});

test("an approved click that loads a new page answers with that page, not the one the click left", async () => {
  expect((await mcp.tool("task_start", { name: "file", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "file", code: `await page.goto(${JSON.stringify(fixtures.url("/file-form"))})` })).isError).toBe(false);
  const ref = (await mcp.tool("snapshot", { task: "file" })).text.match(/button "File" \[ref=(\w+)\]/)![1]!;
  const call = mcp.tool("approve", { task: "file", summary: send, ref });
  await hush.waitFor("the approval", s => task(s, "file")?.reason === "approval");
  await hush.call("debug.notification", { task: "file" });
  const shown = await hush.waitFor("the card", s => task(s, "file")?.shownInCard && task(s, "file").pages[0].visibility === "visible");
  const { x, y, w, h } = task(shown, "file").card.frame;
  await panel("file").click(x + w / 2, y + h * 0.75);
  const answered = await call;
  expect(answered.text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Filed\nurl: ${fixtures.url("/filed")}\n`);
  expect(answered.text).toContain('heading "Filed"');
  expect((await mcp.tool("task_end", { task: "file" })).isError).toBe(false);
});

test("a click the user approves in the card stays on the allow list", async () => {
  expect((await mcp.tool("task_start", { name: "kept", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "kept", code: `await page.goto(${JSON.stringify(fixtures.url("/oidc"))})` })).isError).toBe(false);
  const ref = (await mcp.tool("snapshot", { task: "kept" })).text.match(/button "same tab" \[ref=(\w+)\]/)![1]!;
  const call = mcp.tool("approve", { task: "kept", summary: send, ref });
  await hush.waitFor("the approval", s => task(s, "kept")?.reason === "approval");
  await hush.call("debug.notification", { task: "kept" });
  const shown = await hush.waitFor("the card", s => task(s, "kept")?.shownInCard && task(s, "kept").pages[0].visibility === "visible");
  const { x, y, w, h } = task(shown, "kept").card.frame;
  await panel("kept").click(x + w / 2, y + h / 4);
  expect((await call).text).toStartWith("approved: ");
  const deadline = performance.now() + 5000;
  while (refusals("kept") === 0 && performance.now() < deadline) await Bun.sleep(50);
  expect(refusals("kept")).toBe(1);
  expect(task(await hush.state(), "kept").pages[0].title).toBe("Oidc");
  expect((await mcp.tool("task_end", { task: "kept" })).isError).toBe(false);
});

const allow = ["127.0.0.1"];
const mark = "await page.evaluate(() => { document.title = 'ran' })";
const title = "return await page.title()";
const handedBack = "handed_back: the user had this page and handed it back, so nothing ran\n";
const notWaiting = "Claude isn't waiting on this page";
const start = (name: string, path: string, agent = mcp) => agent.tool("task_start", { name, space: "general", allow })
  .then(() => agent.tool("execute", { task: name, code: `await page.goto(${JSON.stringify(fixtures.url(path))})` }));
const run = (name: string, code: string, agent = mcp) => agent.tool("execute", { task: name, code });
const bar = async (name: string) => task(await hush.state(), name).card.bar;
// The strip's one button reads Take over while Claude has the page and Hand back while the user does.
const press =async (name: string) => {
  await panel(name).open();
  await panel(name).click(...center((await bar(name)).buttonFrame));
};
const take = async (name: string) => {
  await press(name);
  return hush.waitFor("the takeover", s => task(s, name).reason === "user");
};
const waits = (name: string) => hush.waitFor("the waiting call", s => task(s, name)?.waiting === true);
const settled = <T>(call: Promise<T>, what: string) => Promise.race([call,
  Bun.sleep(10_000).then((): never => { throw new Error(`${what} never answered`) })]);
const notes = (s: any, name: string) => s.notifications.filter((n: any) => n.task === name);
const claudeRow = (s: any, name: string) => s.sidebar.claude.rows.find((r: any) => r.task === name);
// Back to your tab, from the task's page in the card.
const leave = async (name: string) => {
  await panel(name).open();
  await panel(name).click(...center((await bar(name)).backFrame));
  await hush.waitFor("the card gone", s => task(s, name).shownInCard === false);
};
const posted = (name: string) => hush.log().split(`banner posted: ask-${name}\n`).length - 1;

test("calls made while the user has the page wait, the strip and the row say Claude is waiting, and Hand back wakes them", async () => {
  expect((await start("form", "/compose")).isError).toBe(false);
  expect((await run("form", "await page.locator('textarea').fill('Draft')")).isError).toBe(false);
  const held = await take("form");
  expect(task(held, "form")).toMatchObject({ waiting: false, card: { bar: { needsYou: false, button: "Hand back", buttonFill: null } } });
  await expect(hush.call("task.act", { name: "form" })).rejects.toMatchObject({ code: "paused" });

  const first = run("form", mark);
  await waits("form");
  const second = run("form", mark);
  await Bun.sleep(500);
  const waiting = await hush.state();
  expect(task(waiting, "form")).toMatchObject({ waiting: true, state: "paused",
    card: { bar: { needsYou: true, address: "Claude is waiting for it", button: "Hand back", buttonFill: "systemOrangeColor",
      said: "Claude is waiting for this page." } } });
  expect(claudeRow(waiting, "form")).toMatchObject({ needsYou: true, tip: "Claude is waiting for you", label: "form, Claude is waiting for you" });
  expect(waiting.toolbar.ask).toMatchObject({ dot: "orange", label: "Ask Claude ⌘E\nform needs you" });
  await panel("form").capture("waiting");
  // The user is on the page, so the notice waits until they leave it, and going back and away again says nothing new.
  expect(notes(waiting, "form")).toEqual([]);
  await leave("form");
  const left = await hush.waitFor("the notice", s => notes(s, "form").length === 1);
  expect(notes(left, "form")).toEqual([{ task: "form", title: "Claude is waiting for you", subtitle: "form in General",
    body: "Hand the page back when you're done with it." }]);
  await leave("form");
  expect(posted("form")).toBe(1);
  await panel("form").open();

  const { x, y, w, h } = task(waiting, "form").card.frame;
  await panel("form").click(x + w * 0.9, y + h * 0.45);
  await panel("form").type(" and more");
  // Hush answers when the keys are sent, so the page gets a moment to take them.
  await Bun.sleep(500);
  await press("form");
  const replies = [await settled(first, "the first call"), await settled(second, "the second call")];
  for (const reply of replies) {
    expect(reply.isError).toBe(true);
    expect(reply.text).toStartWith(`${handedBack}page p1: Compose\nurl: ${fixtures.url("/compose")}\n`);
  }
  expect(replies.map(r => r.text).join()).toContain("and more");
  const after = await hush.state();
  expect(task(after, "form")).toMatchObject({ waiting: false, state: "running", card: { bar: { needsYou: false, button: "Take over" } } });
  expect(claudeRow(after, "form")).toMatchObject({ needsYou: false, tip: null, label: "form" });
  expect(after.toolbar.ask.dot).toBeNull();
  expect(notes(after, "form")).toEqual([]);
  expect(after.toast?.text).not.toBe(notWaiting);
  expect((await run("form", title)).text).toStartWith("value: Compose");
  expect(logged("form")).toEqual(["paused", "resumed"]);

  // Taking the page again right after Hand back starts a new hold, with its own wait and notification.
  await take("form");
  const third = run("form", mark);
  await waits("form");
  await press("form");
  await take("form");
  expect((await settled(third, "the call before the second takeover")).text).toStartWith(handedBack);
  const fourth = run("form", mark);
  await waits("form");
  await leave("form");
  await hush.waitFor("the new notice", s => notes(s, "form").length === 1);
  expect(posted("form")).toBe(2);
  await press("form");
  expect((await settled(fourth, "the call after the second takeover")).text).toStartWith(handedBack);
});

test("Hand back with no call waiting says so, and the next step hears once that the page changed hands", async () => {
  await take("form");
  await press("form");
  const back = await hush.waitFor("the toast", s => s.toast?.shown && s.toast.text === notWaiting);
  expect(task(back, "form")).toMatchObject({ state: "running", waiting: false });
  expect((await run("form", mark)).text).toStartWith(handedBack);
  expect((await run("form", title)).text).toStartWith("value: Compose");

  // A task_start reads the page fresh, so joining the task clears it.
  await take("form");
  await press("form");
  expect((await mcp.tool("task_start", { name: "form", space: "general", allow })).isError).toBe(false);
  expect((await run("form", title)).text).toStartWith("value: Compose");

  // An agent that never asks to wait has its steps refused until its next act, which gives them back.
  await hush.call("task.start", { name: "older", space: "general", allow });
  await take("older");
  await press("older");
  const open = { name: "older", url: "about:blank" };
  await expect(hush.call("task.open", open)).rejects.toMatchObject({ code: "paused" });
  expect(await hush.call("task.act", { name: "older" })).toEqual({});
  expect(await hush.call("task.open", open)).toEqual({ targetID: expect.any(String) });
  // A task the card shows stays with the user when it ends, so the card goes first.
  await leave("older");
  await hush.call("task.end", { name: "older" });

  // A handoff's answer brings a fresh read, so it tells of the hand back too.
  await take("form");
  await press("form");
  const handoff = mcp.tool("handoff", { task: "form", message: signIn });
  await hush.waitFor("the handoff", s => task(s, "form").reason === "handoff");
  await panel("form").open();
  await panel("form").click(...center((await bar("form")).done));
  expect((await settled(handoff, "the handoff")).text).toStartWith("done: ");
  expect((await run("form", title)).text).toStartWith("value: Compose");
});

test("a call made during a handoff waits for Done too, with no second notification and no toast", async () => {
  await hush.waitFor("the last toast gone", s => !s.toast?.shown);
  // A newer ask takes the older one's place, and the older call never takes the newer one's answer as its own.
  const older = mcp.tool("handoff", { task: "form", message: duo });
  await hush.waitFor("the older handoff", s => task(s, "form").handoff === duo);
  const handoff = mcp.tool("handoff", { task: "form", message: signIn });
  expect((await settled(older, "the replaced handoff")).text)
    .toStartWith(`ask_replaced: a newer handoff "${signIn}" took this one's place on task form, and nobody answered "${duo}"`);
  await hush.waitFor("the handoff", s => task(s, "form").handoff === signIn);
  const step = run("form", mark);
  await Bun.sleep(500);
  const waiting = await hush.state();
  expect(task(waiting, "form")).toMatchObject({ waiting: false, reason: "handoff" });
  expect(notes(waiting, "form").map((n: any) => n.title)).toEqual(["Claude needs you"]);
  await panel("form").open();
  await panel("form").click(...center((await bar("form")).done));
  expect((await settled(handoff, "the handoff")).text).toStartWith("done: ");
  expect((await settled(step, "the call behind the handoff")).text).toStartWith(`handed_back: the user pressed Done on the handoff "${signIn}", so nothing ran\n`);
  expect((await hush.state()).toast?.shown).toBeFalsy();
  expect((await mcp.tool("task_end", { task: "form" })).isError).toBe(false);
});

test("a script still asleep when the user finishes a handoff or an approval runs nothing more", async () => {
  expect((await start("late", "/compose")).isError).toBe(false);
  const outlive = async (name: string) => {
    const script = run("late", `await page.evaluate(name => { document.title = name }, ${JSON.stringify(name)}); await new Promise(r => setTimeout(r, 6000)); ${mark}`);
    await titled("late", name);
    // Wrapped, since a bare promise would be awaited here and the script would wake before the ask.
    return { script };
  };
  const stopped = async ({ script }: Awaited<ReturnType<typeof outlive>>) => {
    const { text } = await settled(script, "the script behind the ask");
    expect(text).toStartWith("handed_back: ");
    expect(text).toContain("nothing after that ran");
  };
  const afterHandoff = await outlive("asleep");
  const handoff = mcp.tool("handoff", { task: "late", message: signIn });
  await hush.waitFor("the handoff", s => task(s, "late").reason === "handoff");
  await panel("late").open();
  await panel("late").click(...center((await bar("late")).done));
  expect((await settled(handoff, "the handoff")).text).toStartWith("done: ");
  await stopped(afterHandoff);
  expect((await run("late", title)).text).toStartWith("value: asleep\n");

  const ref = (await mcp.tool("snapshot", { task: "late" })).text.match(/button "Send".*?\[ref=(\w+)\]/)![1]!;
  const afterApproval = await outlive("asleep again");
  const approval = mcp.tool("approve", { task: "late", summary: send, ref });
  await hush.waitFor("the approval", s => task(s, "late").reason === "approval");
  await panel("late").open();
  const { x, y, w, h } = task(await hush.state(), "late").card.frame;
  await panel("late").click(x + w / 2, y + h * 0.75);
  expect((await settled(approval, "the approval")).text).toStartWith("approved: ");
  await stopped(afterApproval);
  expect((await run("late", title)).text).toStartWith("value: Sent");
  expect((await mcp.tool("task_end", { task: "late" })).isError).toBe(false);
});

test("End Task asks first while a script still runs, however long ago its call began", async () => {
  expect((await start("long", "/compose")).isError).toBe(false);
  const script = mcp.tool("execute", { task: "long", code: `await page.evaluate(() => { document.title = 'half way' }); await new Promise(r => setTimeout(r, 4000)); return "ran to the end"` });
  await hush.waitFor("the script running", s => task(s, "long").pages[0].title === "half way");
  await hush.menu(...center(claudeRow(await hush.state(), "long").frame), "End Task");
  await hush.waitFor("the question", s => s.ask?.title === "End long?", 3000);
  await hush.key("escape");
  await hush.waitFor("the question gone", s => s.ask === null);
  expect((await settled(script, "the script")).text).toStartWith("value: ran to the end");
  // With its call over, the task ends with no question.
  await hush.menu(...center(claudeRow(await hush.state(), "long").frame), "End Task");
  await hush.waitFor("the task gone", s => !task(s, "long"));
});

test("a page the user closed while holding it is named as gone", async () => {
  expect((await start("closer", "/popup")).isError).toBe(false);
  expect((await run("closer", `const [next] = await Promise.all([context.waitForEvent("page"), page.click("#open")]);
    await next.waitForLoadState(); await next.evaluate(() => { document.body.innerHTML = '<button style="position:fixed;inset:0" onclick="window.close()">Shut</button>' })`)).isError).toBe(false);
  await take("closer");
  const step = run("closer", mark);
  const waiting = await waits("closer");
  const { x, y, w, h } = task(waiting, "closer").card.frame;
  await panel("closer").click(x + w / 2, y + h / 2);
  await hush.waitFor("the page closed", s => task(s, "closer").pages.length === 1);
  await press("closer");
  const reply = await settled(step, "the call on the closed page");
  expect(reply.text).toStartWith(`${handedBack}page p2 is gone, the user closed it\npage p1: Popup\n`);
  expect((await mcp.tool("task_end", { task: "closer" })).isError).toBe(false);
});

// Two buttons that fill the page, so a press anywhere in a half runs its script.
const halves = (name: string, top: string, bottom: string) => run(name, `await page.evaluate(([top, bottom]) => {
  document.body.innerHTML = '<button id="top" style="position:fixed;left:0;top:0;width:100%;height:50%">top</button><button id="bottom" style="position:fixed;left:0;top:50%;width:100%;height:50%">bottom</button>';
  document.querySelector("#top").setAttribute("onclick", top);
  document.querySelector("#bottom").setAttribute("onclick", bottom);
}, ${JSON.stringify([top, bottom])})`);
const tap = async (name: string, half: "top" | "bottom") => {
  const { x, y, w, h } = task(await hush.state(), name).card.frame;
  await panel(name).click(x + w / 2, y + h * (half === "top" ? 0.25 : 0.75));
};
// The first call after a hand back only hears of it, so Claude acts from the one after.
const give = async (name: string) => {
  await press(name);
  expect((await run(name, mark)).text).toStartWith(handedBack);
};
const titled = (name: string, title: string) => hush.waitFor(`the title "${title}"`, s => task(s, name).pages[0].title === title);
const asked = (message: string) => hush.waitFor(`the page's "${message}"`, s => s.sheet?.message === message);
const draft = "document.title = 'answer ' + confirm('Delete the draft?')";
const under = (s: any, name: string) => {
  const { y, h } = task(s, name).card.bar.frame;
  return y + h;
};

test("a dialog on a page the user has is theirs, waits while they are on another tab, and goes to Claude when it is still open at Hand back", async () => {
  expect((await start("sheet", "/hello")).isError).toBe(false);
  expect((await halves("sheet", draft, "setTimeout(() => document.title = 'late ' + confirm('Still there?'), 600)")).isError).toBe(false);
  await take("sheet");
  await tap("sheet", "top");
  const shown = await asked("Delete the draft?");
  // The strip stays clear, so Hand back is there to press.
  expect(shown.sheet.frame.y).toBeGreaterThan(under(shown, "sheet"));
  expect(shown.responder.inDialog).toBe(true);
  await hush.click(...center(shown.sheet.buttonFrames[0]));
  const answered = await titled("sheet", "answer true");
  expect(answered.sheet).toBe(null);
  expect(answered.responder.inPage).toBe(true);
  await tap("sheet", "top");
  await asked("Delete the draft?");
  await hush.key("escape");
  await titled("sheet", "answer false");

  const confirms = () => hush.log().split("confirm on ").length;
  const before = confirms();
  await tap("sheet", "bottom");
  await leave("sheet");
  const deadline = performance.now() + 5000;
  while (confirms() === before && performance.now() < deadline) await Bun.sleep(50);
  await Bun.sleep(300);
  const away = await hush.state();
  expect(away.sheet).toBe(null);
  expect(task(away, "sheet").pages[0].title).toBe("answer false");
  await panel("sheet").open();
  await asked("Still there?");
  await hush.key("return");
  await titled("sheet", "late true");

  await tap("sheet", "top");
  await asked("Delete the draft?");
  const step = run("sheet", mark);
  await waits("sheet");
  await press("sheet");
  const told = await settled(step, "the call behind the confirm");
  expect(told.text).toStartWith(handedBack);
  expect(told.text).toContain('confirm "Delete the draft?"');
  expect((await hush.state()).sheet).toBe(null);
  expect((await mcp.tool("dialog", { task: "sheet", accept: true })).isError).toBe(false);
  await titled("sheet", "answer true");

  // The other way round, a dialog Claude's own click opened goes to the user who takes the page.
  expect((await run("sheet", `await page.click("#top")`)).text).toContain("Delete the draft?");
  await take("sheet");
  await asked("Delete the draft?");
  await hush.key("escape");
  await titled("sheet", "answer false");
  await press("sheet");

  // Its dialog stops every page of one web process, so one asking behind the pop-up comes into the card.
  const behind = (message: string, ms: number) => `window.open('/second'); setTimeout(() => document.title = confirm('${message}') ? '${message} yes' : '${message} no', ${ms})`;
  await run("sheet", mark);
  const front = async () => task(await hush.state(), "sheet").pages.map((p: any) => p.shown);
  expect((await halves("sheet", behind("Behind?", 600), behind("Unwatched?", 1500))).isError).toBe(false);
  await take("sheet");
  await tap("sheet", "top");
  await asked("Behind?");
  expect(await front()).toEqual([true, false]);
  // The user can leave it for the pop-up, and a hand back keeps the card on the page they were on.
  await panel("sheet").menu(...center((await bar("sheet")).pickerFrame), "Second");
  await hush.waitFor("the pop-up picked", s => s.sheet === null && task(s, "sheet").pages[1].shown);
  await panel("sheet").click(...center((await bar("sheet")).buttonFrame));
  await hush.waitFor("the page handed back", s => task(s, "sheet").state === "running");
  await Bun.sleep(300);
  expect(await front()).toEqual([false, true]);
  await panel("sheet").click(...center((await bar("sheet")).buttonFrame));
  await asked("Behind?");
  expect(await front()).toEqual([true, false]);
  await hush.key("return");
  await titled("sheet", "Behind? yes");

  const asks = confirms();
  await tap("sheet", "bottom");
  await leave("sheet");
  await hush.waitFor("the confirm nobody watches", () => confirms() > asks);
  await panel("sheet").open();
  await asked("Unwatched?");
  await hush.key("return");
  await titled("sheet", "Unwatched? yes");
  expect((await mcp.tool("task_end", { task: "sheet" })).isError).toBe(false);
});

test("a site on a page the user has asks them for a permission and a sign-in, and is refused again once Claude has it", async () => {
  const where = "document.title = 'geo asking'; navigator.geolocation.getCurrentPosition(() => document.title = 'geo ok', e => document.title = 'geo ' + e.code)";
  expect((await start("asks", "/hello")).isError).toBe(false);
  expect((await halves("asks", where, "Notification.requestPermission().then(r => document.title = 'note ' + r)")).isError).toBe(false);
  const refused = `await page.click("#top"); await page.waitForFunction(() => document.title === "geo 1")`;
  expect((await run("asks", refused)).text).toContain("refused location for ");

  await take("asks");
  await tap("asks", "top");
  const located = (s: any) => s.permission?.lines?.[0] === "Know your location";
  const shown = await hush.waitFor("the location prompt", located);
  expect(shown.permission.frame.y).toBeGreaterThan(under(shown, "asks"));
  await leave("asks");
  expect((await hush.state()).permission).toBe(null);
  await panel("asks").open();
  const back = await hush.waitFor("the prompt that waited", located);
  await hush.click(...center(back.permission.close));
  await titled("asks", "geo 1");

  await tap("asks", "bottom");
  await hush.waitFor("the notification prompt", s => s.permission !== null);
  await give("asks");
  const given = await hush.waitFor("the ask dropped", s => task(s, "asks").pages[0].title.startsWith("note "));
  expect(given.permission).toBe(null);
  expect((await run("asks", refused)).text).toContain("refused location for ");

  const signIns = () => halves("asks", "location.href = '/auth-mine'", "location.href = '/auth-left'");
  expect((await signIns()).isError).toBe(false);
  await take("asks");
  await tap("asks", "bottom");
  await hush.waitFor("the sign-in the user leaves open", s => s.sheet?.kind === "signIn");
  await give("asks");
  expect((await titled("asks", "Unauthorized")).sheet).toBe(null);
  expect((await run("asks", `await page.goto(${JSON.stringify(fixtures.url("/auth-theirs"))})`)).text)
    .toContain(`page p1: Unauthorized\nurl: ${fixtures.url("/auth-theirs")}\n`);
  expect((await hush.state()).sheet).toBe(null);
  expect((await signIns()).isError).toBe(false);
  await take("asks");
  await tap("asks", "top");
  await hush.waitFor("the site's sign-in", s => s.sheet?.kind === "signIn" && s.sheet.typing === 0);
  await hush.type("s5-user");
  await hush.key("tab");
  await hush.type("s5-pass");
  await hush.key("return");
  await titled("asks", "Signed in");

  // A blocked pop-up window they allow joins the task, so it never floats as a window of its own.
  await press("asks");
  await run("asks", mark);
  // 6 s outlasts the click's activation, so WebKit blocks the window.
  expect((await halves("asks", "setTimeout(() => window.open('/second', 'x', 'width=300,height=200'), 6000)", "")).isError).toBe(false);
  await take("asks");
  await tap("asks", "top");
  const blockedPopup = await hush.waitFor("the pop-up prompt", s => s.permission?.lines?.[0] === "Open a pop-up window", 10_000);
  await hush.click(...center(blockedPopup.permission.allow));
  const joined = await hush.waitFor("the pop-up in the task", s => task(s, "asks").pages.length === 2);
  expect(joined.popups).toEqual([]);
  await press("asks");
  expect((await mcp.tool("task_end", { task: "asks" })).isError).toBe(false);
});

test("an upload, a download and a link on a page the user has work as in their own tab, and Claude's limits hold again after Hand back", async () => {
  const pick = "const i = document.createElement('input'); i.type = 'file'; i.hidden = true; document.body.append(i); i.onchange = () => document.title = 'picked ' + i.files[0].name; i.click()";
  const save = "const a = document.createElement('a'); a.href = window.URL.createObjectURL(new Blob(['mine\\n'], { type: 'text/plain' })); a.download = 'taken.txt'; a.click()";
  const file = join(hush.dir, "upload.txt");
  writeFileSync(file, "mine\n");
  expect((await start("mine", "/hello")).isError).toBe(false);
  expect((await halves("mine", pick, save)).isError).toBe(false);
  await take("mine");
  await hush.call("debug.openPanel", { paths: [file] });
  await tap("mine", "top");
  await titled("mine", "picked upload.txt");
  const opens = (s: any) => s.savePanels.filter((p: any) => p.kind === "open").length;
  const opened = opens(await hush.state());
  await tap("mine", "bottom");
  await hush.waitFor("the user's file", s => s.downloads.rows.some((r: any) => r.name === "taken.txt"));
  expect(readFileSync(join(hush.dir, "Downloads", "taken.txt"), "utf8")).toBe("mine\n");
  const theirs = join(hush.dir, "tasks", "mine", "downloads", "taken.txt");
  expect(existsSync(theirs)).toBe(false);

  await give("mine");
  const again = await run("mine", `await page.click("#top"); await page.click("#bottom"); await page.waitForTimeout(500)`);
  expect(again.text).toContain("a file chooser closed without a panel");
  expect(opens(await hush.state())).toBe(opened);
  expect(readFileSync(theirs, "utf8")).toBe("mine\n");

  // A file belongs to whoever started its load, though the server answers after the page changed hands.
  const late = (name: string) => `location.href = '/late-redirect?to=/files/${name}'`;
  const landed = (path: string) => hush.waitFor(`the file at ${path}`, () => existsSync(path));
  expect((await halves("mine", late("theirs.txt"), "")).isError).toBe(false);
  await take("mine");
  await tap("mine", "top");
  await press("mine");
  await landed(join(hush.dir, "Downloads", "theirs.txt"));
  await run("mine", mark);
  await run("mine", `await page.evaluate(() => ${late("claudes.txt")})`);
  await take("mine");
  await landed(join(hush.dir, "tasks", "mine", "downloads", "claudes.txt"));
  await press("mine");
  await run("mine", mark);

  expect((await run("mine", `await page.goto(${JSON.stringify(fixtures.url("/oidc"))})`)).isError).toBe(false);
  const blocked = refusals("mine");
  await take("mine");
  await tap("mine", "top");
  await titled("mine", "Consent");
  expect(refusals("mine")).toBe(blocked);
  await give("mine");
  const out =`await page.goto(${JSON.stringify(fixtures.url("/oidc"))}); await page.click("button >> nth=0"); await page.waitForTimeout(300)`;
  await run("mine", out);
  expect(refusals("mine")).toBe(blocked + 1);
  expect(task(await hush.state(), "mine").pages[0].title).toBe("Oidc");

  // Cmd+click opens its link behind, as in their own tab, and Shift brings it up.
  const fill = `await page.goto(${JSON.stringify(fixtures.url("/popup"))}); await page.evaluate(() => document.querySelector("#open").style.cssText = "position:fixed;inset:0")`;
  expect((await run("mine", fill)).isError).toBe(false);
  await take("mine");
  const link = center(task(await hush.state(), "mine").card.frame);
  const shownPages = (s: any) => task(s, "mine").pages.map((p: any) => p.shown);
  await hush.click(...link, "left", 1, ["cmd"]);
  expect(shownPages(await hush.waitFor("the link behind", s => task(s, "mine").pages.length === 2))).toEqual([true, false]);
  await hush.click(...link, "left", 1, ["cmd", "shift"]);
  expect(shownPages(await hush.waitFor("the link in front", s => task(s, "mine").pages.length === 3))).toEqual([false, false, true]);
  await press("mine");
  expect((await mcp.tool("task_end", { task: "mine" })).isError).toBe(false);
});

test("a dialog on a page a sign-in waits on, and on one Claude is done with, is the user's too, as is Leave this page? when they close it", async () => {
  expect((await start("signs", "/hello")).isError).toBe(false);
  expect((await halves("signs", draft, "window.addEventListener('beforeunload', e => e.preventDefault()); document.title = 'guarded'")).isError).toBe(false);
  const call = mcp.tool("handoff", { task: "signs", message: signIn });
  await hush.waitFor("the handoff", s => task(s, "signs").reason === "handoff");
  await panel("signs").open();
  await tap("signs", "top");
  await asked("Delete the draft?");
  await hush.key("return");
  await titled("signs", "answer true");
  await panel("signs").click(...center((await bar("signs")).done));
  expect((await settled(call, "the handoff")).text).toStartWith("done: ");

  await panel("signs").open();
  expect((await mcp.tool("task_end", { task: "signs" })).isError).toBe(false);
  await hush.waitFor("the page Claude is done with", s => task(s, "signs")?.state === "done");
  await tap("signs", "top");
  await asked("Delete the draft?");
  await hush.key("escape");
  await titled("signs", "answer false");

  await tap("signs", "bottom");
  await titled("signs", "guarded");
  const leaving = (s: any) => s.sheet?.kind === "beforeUnload";
  await hush.key("w", "cmd");
  await hush.waitFor("Leave this page? on Cmd+W", leaving);
  await hush.key("escape");
  await hush.waitFor("the page that stayed", s => s.sheet === null && task(s, "signs")?.shownInCard === true);
  await panel("signs").click(...center((await bar("signs")).buttonFrame));
  await hush.waitFor("Leave this page? on Close", leaving);
  await hush.key("return");
  await hush.waitFor("the page closed", s => task(s, "signs") === undefined);

  // A page taken over before Claude finished asks too, and its task ends on Leave.
  expect((await start("guards", "/hello")).isError).toBe(false);
  expect((await halves("guards", "window.addEventListener('beforeunload', e => e.preventDefault()); document.title = 'guarded'", "")).isError).toBe(false);
  await take("guards");
  await tap("guards", "top");
  await titled("guards", "guarded");
  await hush.menu(...center(claudeRow(await hush.state(), "guards").frame), "End Task");
  await hush.waitFor("Leave this page? on End Task", leaving);
  await hush.key("return");
  await hush.waitFor("the task gone", s => !task(s, "guards"));
});

test("a waiting call goes with its agent, and fails when another session takes the task", async () => {
  const leaver = await Mcp.start(join(hush.dir, "control.sock"));
  const taker = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    expect((await start("left", "/compose", leaver)).isError).toBe(false);
    await take("left");
    run("left", mark, leaver).catch(() => {});
    await waits("left");
    leaver.kill();
    const gone = await hush.waitFor("the orange gone", s => task(s, "left").waiting === false);
    expect(task(gone, "left")).toMatchObject({ state: "paused", card: { bar: { needsYou: false } } });
    expect(claudeRow(gone, "left")).toMatchObject({ needsYou: false });
    expect(notes(gone, "left")).toEqual([]);
    await press("left");
    await hush.waitFor("the toast", s => s.toast?.shown && s.toast.text === notWaiting);

    expect((await mcp.tool("task_start", { name: "left", space: "general", allow })).isError).toBe(false);
    await take("left");
    const old = run("left", mark);
    await waits("left");
    await leave("left");
    await hush.waitFor("the notice", s => notes(s, "left").length === 1);
    expect((await taker.tool("task_start", { name: "left", space: "general", allow, take: true })).isError).toBe(false);
    expect((await settled(old, "the call of the session that lost the task")).text).toStartWith("task_held: another agent session holds task left");
    expect(notes(await hush.state(), "left")).toEqual([]);
    expect((await run("left", title)).text).toStartWith("task_held: ");
    expect((await mcp.tool("snapshot", { task: "left" })).text).toStartWith("task_held: ");
    const mine = run("left", mark, taker);
    await waits("left");
    await hush.waitFor("the new call's notice", s => notes(s, "left").length === 1);
    await press("left");
    expect((await settled(mine, "the new session's call")).text).toStartWith(handedBack);
    expect((await taker.tool("task_end", { task: "left" })).isError).toBe(false);

    // A handoff's call goes the same way, and the handoff itself stays up for the session that took the task.
    expect((await start("moved", "/compose", taker)).isError).toBe(false);
    const asked = taker.tool("handoff", { task: "moved", message: signIn });
    await hush.waitFor("the handoff", s => task(s, "moved").reason === "handoff");
    expect((await mcp.tool("task_start", { name: "moved", space: "general", allow, take: true })).isError).toBe(false);
    expect((await settled(asked, "the handoff of the session that lost the task")).text).toStartWith("task_held: another agent session holds task moved");
    const heir = mcp.tool("handoff", { task: "moved", message: signIn });
    await Bun.sleep(500);
    expect(task(await hush.state(), "moved").handoff).toBe(signIn);
    await panel("moved").open();
    await panel("moved").click(...center((await bar("moved")).done));
    expect((await settled(heir, "the new session's handoff")).text).toStartWith("done: ");
    expect((await mcp.tool("task_end", { task: "moved" })).isError).toBe(false);
  } finally {
    leaver.kill();
    taker.kill();
  }
});

test("a ref the session before took clicks nothing in the page another session loaded in the task", async () => {
  const before = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    expect((await start("heir", "/compose", before)).isError).toBe(false);
    const ref = (await before.tool("snapshot", { task: "heir" })).text.match(/button "Send" \[ref=(\w+)\]/)![1]!;
    expect(await before.close()).toBe(0);
    // The page is the same one again, so its Send sits where the old ref's did.
    const taken = await mcp.tool("task_start", { name: "heir", space: "general", allow, take: true, url: fixtures.url("/compose") });
    expect(taken.text).toContain('button "Send"');
    const clicked = await run("heir", `await page.evaluate(() => addEventListener("click", () => { document.title = "clicked"; }, true)); await ref("${ref}").click({ timeout: 2000 })`);
    expect(clicked.text).toStartWith(`code_failed: locator.click: the ref ${ref} isn't from a current snapshot of this page, so take a new snapshot\n`);
    expect((await run("heir", title)).text).toStartWith("value: Compose\n");
  } finally {
    before.kill();
    await mcp.tool("task_end", { task: "heir" });
  }
});

const connect = (count: number) => Promise.all(Array.from({ length: count }, () => ControlClient.connect(join(hush.dir, "control.sock"))));
const claim = async (agent: ControlClient, name: string, take = false): Promise<string> =>
  (await agent.call("task.start", { name, space: "general", allow, take })).targetIDs[0];
const said = (call: Promise<unknown>) => call.then(value => `answered ${JSON.stringify(value)}`, e => `${e.code}: ${e.reason}`);

test("a task's pages and events stay shut to an agent that lost it or never claimed it, and wait for the next one that does", async () => {
  const [first, second, third] = await connect(3);
  const name = "claim";
  try {
    const page = await claim(first!, name);
    await first!.call("wk.load", { name, page, url: fixtures.url("/endless.dat") });
    const log = () => readFileSync(join(hush.dir, `tasks/${name}/log.jsonl`), "utf8");
    for (const end = performance.now() + 15_000; !log().includes('"download"') && performance.now() < end;) await Bun.sleep(20);
    // The download never ends and the settle outlasts the test, so only the takeover can end this wait.
    const waiting = said(first!.call("task.events", { name, settle_ms: 600_000 }));
    // Hush runs a connection's requests in order, so once this one is back the call before it waits on the download.
    await first!.call("task.pages", { name });
    await claim(second!, name, true);
    const waited = await waiting;

    second!.close();
    // Hush hears of the closed connection a moment later, and until then the second agent still holds the task.
    let events = await said(hush.call("task.events", { name }));
    for (const end = performance.now() + 15_000; events.includes("another agent") && performance.now() < end;) events = await said(hush.call("task.events", { name }));
    const open = await said(hush.call("task.open", { name, url: fixtures.url("/second") }));
    const js = await said(hush.call("wk.js", { name, page, body: "return 1" }));
    await claim(third!, name);
    const kept = (await third!.call("task.events", { name })).events.find((e: any) => e.type === "download")?.state;
    const pages = (await third!.call("task.pages", { name })).targetIDs;
    const unclaimed = "task_held: no agent session holds task claim, so call task.start first";
    expect({ waited, events, open, js, kept, pages }).toEqual({ waited: "task_held: another agent session holds task claim",
      events: unclaimed, open: unclaimed, js: unclaimed, kept: "started", pages: [page] });
    await third!.call("task.end", { name });
  } finally {
    for (const agent of [first, second, third]) agent!.close();
  }
});

test("a page script still waiting when its agent loses the task answers at once that it did, and never with what the page gets next", async () => {
  const [first, second] = await connect(2);
  // WebKit answers a call whose promise nothing can settle any more, so the page keeps hold of this one.
  const never = "await new Promise(r => { globalThis.kept = r })";
  const typed = `return await new Promise(r => addEventListener("input", e => r(e.target.value), true))`;
  const open = async (name: string) => {
    const page = await claim(first!, name);
    await first!.call("wk.load", { name, page, url: fixtures.url("/compose") });
    await hush.waitFor("the page", s => task(s, name)?.pages[0]?.title === "Compose");
    return page;
  };
  try {
    const page = await open("script");
    const script = (body: string) => said(first!.call("wk.js", { name: "script", page, body }));
    const calls = [script(typed), script(never)];
    await first!.call("task.pages", { name: "script" });
    await claim(second!, "script", true);
    await second!.call("wk.js", { name: "script", page, world: "page", body: `const field = document.querySelector("textarea"); field.focus();
      field.addEventListener("input", () => { document.title = field.value })` });
    await second!.call("wk.input", { name: "script", page, kind: "insert", text: "for the new holder" });
    await hush.waitFor("the typed words", s => task(s, "script").pages[0].title === "for the new holder");
    const held = "task_held: another agent session holds task script";
    expect(await Promise.all(calls)).toEqual([held, held]);
    await second!.call("task.end", { name: "script" });

    // A page the card shows stays with the user when its task ends, so what they do in it next is theirs alone.
    const shown = await open("shown");
    await panel("shown").open();
    const left = said(first!.call("wk.js", { name: "shown", page: shown, body: typed }));
    await first!.call("task.end", { name: "shown" });
    const { frame } = task(await hush.state(), "shown").card;
    await panel("shown").click(frame.x + frame.w / 2, frame.y + frame.h / 4);
    await panel("shown").type("x");
    expect(await left).toBe("unknown_task: no running task shown");
    await press("shown");
    await hush.waitFor("the page closed", s => !task(s, "shown"));
  } finally {
    for (const agent of [first, second]) agent!.close();
  }
});

test("a handoff asks again until the user answers, and an answer that lands between two asks isn't asked for twice", async () => {
  const patient = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_SLICE_MS: "1000" });
  try {
    expect((await start("patient", "/signin", patient)).isError).toBe(false);
    const call = patient.tool("handoff", { task: "patient", message: duo });
    await hush.waitFor("the handoff", s => task(s, "patient").reason === "handoff");
    await Bun.sleep(2500);
    const waiting = await hush.state();
    expect(notes(waiting, "patient")).toHaveLength(1);
    expect(logged("patient")).toEqual(["handoff"]);
    await panel("patient").open();
    await panel("patient").click(...center((await bar("patient")).done));
    expect((await settled(call, "the handoff")).text).toStartWith(`done: the user finished: ${duo}`);

    expect((await patient.tool("execute", { task: "patient", code: `await page.goto(${JSON.stringify(fixtures.url("/file-form"))})` })).isError).toBe(false);
    const ref = (await patient.tool("snapshot", { task: "patient" })).text.match(/button "File" \[ref=(\w+)\]/)![1]!;
    const approval = patient.tool("approve", { task: "patient", summary: send, ref });
    await hush.waitFor("the approval", s => task(s, "patient").reason === "approval");
    await Bun.sleep(2500);
    expect(notes(await hush.state(), "patient")).toHaveLength(1);
    await panel("patient").open();
    const { x, y, w, h } = task(await hush.state(), "patient").card.frame;
    await panel("patient").click(x + w / 2, y + h * 0.75);
    expect((await settled(approval, "the approval")).text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Filed\n`);
    expect((await patient.tool("task_end", { task: "patient" })).isError).toBe(false);
    expect(await patient.close()).toBe(0);
    expect(patient.stderr).toBe("");
  } finally {
    patient.kill();
  }

  await hush.call("task.start", { name: "gap", space: "general", allow });
  const ask = { name: "gap", message: duo, wait_s: 1 };
  const done = async () => {
    await panel("gap").open();
    await panel("gap").click(...center((await bar("gap")).done));
    await hush.waitFor("the answer", s => task(s, "gap").state === "running");
  };
  await expect(hush.call("task.handoff", ask)).rejects.toMatchObject({ code: "handoff_pending" });
  await done();
  // No call took the answer, so asking the same again reads it and the user isn't asked twice.
  expect(await hush.call("task.handoff", ask)).toMatchObject({ answer: "done" });
  expect(task(await hush.state(), "gap")).toMatchObject({ state: "running", handoff: null });
  expect(posted("gap")).toBe(1);
  expect(await hush.call("task.events", { name: "gap" })).toEqual({ events: [] });
  // Once a result told Claude, the same words are a new ask.
  await expect(hush.call("task.handoff", ask)).rejects.toMatchObject({ code: "handoff_pending" });
  await done();
  expect((await hush.call("task.events", { name: "gap" })).events).toContainEqual({ type: "handoff_done" });
  await expect(hush.call("task.handoff", ask)).rejects.toMatchObject({ code: "handoff_pending" });
  await done();
  await hush.call("task.end", { name: "gap" });
});

test("an approve repeated after its wait ran out reads the click the user already made", async () => {
  expect((await start("twice", "/file-form")).isError).toBe(false);
  const ref = (await mcp.tool("snapshot", { task: "twice" })).text.match(/button "File" \[ref=(\w+)\]/)![1]!;
  const ask = { task: "twice", summary: send, ref, wait_s: 1 };
  expect((await mcp.tool("approve", ask)).text).toStartWith("approval_pending: ");
  // A stale ref leaves the outline and the ask as they were, so the user's click still counts.
  expect((await mcp.tool("approve", { ...ask, ref: "e999" })).text).toStartWith("bad_ref: e999 isn't a visible control");
  await panel("twice").open();
  const { x, y, w, h } = task(await hush.state(), "twice").card.frame;
  await panel("twice").click(x + w / 2, y + h * 0.75);
  await hush.waitFor("the page filed", s => task(s, "twice").pages[0].title === "Filed");
  await hush.waitFor("the click heard", s => task(s, "twice").approval === null, 5000);
  // The call that ran out is over, so a Hand back with nothing waiting says so.
  await hush.waitFor("the last toast gone", s => !s.toast?.shown);
  await take("twice");
  await press("twice");
  await hush.waitFor("the toast", s => s.toast?.shown && s.toast.text === notWaiting);
  expect((await mcp.tool("approve", ask)).text).toStartWith(`approved: the user clicked it: ${send}\npage p1: Filed\n`);
  expect(posted("twice")).toBe(1);
  expect((await run("twice", title)).text).toStartWith("value: Filed");
  expect((await mcp.tool("task_end", { task: "twice" })).isError).toBe(false);
});

test("Hand back from the task's row names the page the user had, though Claude was on another", async () => {
  expect((await start("two", "/popup")).isError).toBe(false);
  expect((await run("two", `const [next] = await Promise.all([context.waitForEvent("page"), page.click("#open")]);
    await next.waitForLoadState(); use("p1")`)).isError).toBe(false);
  const pick = async (item: string) => hush.menu(...center(claudeRow(await hush.state(), "two").frame), item);
  // Taking over shows the newest page, which stays the one the user had after they leave it.
  await take("two");
  const seen = run("two", mark);
  await waits("two");
  await leave("two");
  await pick("Hand Back");
  expect((await settled(seen, "the call on the seen page")).text).toStartWith(`${handedBack}page p2: `);
  expect((await mcp.tool("task_end", { task: "two" })).isError).toBe(false);
});

test("an approval leaves the keyboard outside the page until the user clicks in it or presses Tab, so a stray key sends nothing", async () => {
  expect((await start("typed", "/compose")).isError).toBe(false);
  expect((await run("typed", `await page.locator("textarea").fill("hello"); await page.evaluate(() => document.querySelector("button").focus())`)).isError).toBe(false);
  await panel("typed").open();
  const ref = (await mcp.tool("snapshot", { task: "typed" })).text.match(/button "Send".*?\[ref=(\w+)\]/)![1]!;
  const call = mcp.tool("approve", { task: "typed", summary: send, ref });
  const asked = await hush.waitFor("the approval", s => task(s, "typed").reason === "approval");
  expect(asked.responder).toMatchObject({ class: "ClaudeShield", inPage: false });
  for (const key of ["space", "return", "s", "tab"]) await hush.key(key);
  const inside = await hush.waitFor("the keyboard in the page", s => s.responder.inPage);
  expect(task(inside, "typed")).toMatchObject({ reason: "approval", pages: [{ title: "Compose" }] });
  await hush.key("space");
  expect((await settled(call, "the approval")).text).toStartWith(`approved: the user clicked it: ${send}\n`);
  expect((await mcp.tool("task_end", { task: "typed" })).isError).toBe(false);
});

test("an ask waits out a Hush that answers late, as a sleeping Mac makes it", async () => {
  expect((await start("asleep", "/signin")).isError).toBe(false);
  const call = mcp.tool("handoff", { task: "asleep", message: duo, wait_s: 3 });
  await hush.waitFor("the handoff", s => task(s, "asleep").reason === "handoff");
  // A stopped Hush's timers stand still while the agent's clock runs on, as they do through a sleep.
  process.kill(hush.pid, "SIGSTOP");
  try {
    await Bun.sleep(9000);
  } finally {
    process.kill(hush.pid, "SIGCONT");
  }
  expect((await settled(call, "the handoff")).text).toStartWith("handoff_pending: ");
});
