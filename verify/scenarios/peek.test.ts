import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center } from "../lib/sidebar";

// S18 Claude's page and who has it: a running task shows in the Ask Claude panel's history dropdown, a click shows its page in
// the card without taking focus, the user's click, key or swipe there only shows a hint until Take over, Hand back gives the page to
// Claude again, and a task the user holds never sleeps. A page the user sees or holds when Claude ends its task stays as Done, and
// the user can end a task from its row.
const fixtures = serveFixtures();
let hush: Hush;
let mcp: Mcp;

// Two idle intervals, so a task that should sleep would have. A busy Mac can take 2 s from one step to the next, so a
// shorter clock puts the task to sleep between them.
const idleMs = 4000;
const twoIntervals = 2 * idleMs + 500;

beforeAll(async () => {
  hush = await Hush.launch("peek", { args: ["--hush-working-for", "0.8"] });
  mcp = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_IDLE_MS: String(idleMs) });
});

afterAll(async () => {
  fixtures.stop();
  expect(await mcp.close()).toBe(0);
  expect(mcp.stderr).toBe("");
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const task = (s: any) => s.tasks.find((t: any) => t.name === "peek");
const rows = (s: any) => s.answerCard.historyMenu?.groups.flatMap((g: any) => g.rows) ?? [];
const panel = () => hush.panel("peek");
const logged = () => readFileSync(join(hush.dir, "tasks", "peek", "log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l));

async function peek() {
  await panel().open();
  return hush.waitFor("the card", s => task(s)?.shownInCard && task(s).card && task(s).pages.some((p: any) => p.shown && p.visibility === "visible"));
}

// The agent's idle clock runs on while the user holds a task, so a task could sleep the moment the user lets go. A call just
// before Hand back restarts the clock, so the task stays awake for the next step. A snapshot only reads, so it answers while held.
async function handBack() {
  const s = await hush.state();
  expect(task(s).card.bar.button).toBe("Hand back");
  await mcp.tool("snapshot", { task: "peek" });
  await panel().click(...center(task(s).card.bar.buttonFrame));
  await hush.waitFor("the task running", s => task(s)?.state === "running");
  const bar = task(await hush.state()).card.bar;
  expect(bar.said).toBe("Claude has this page.");
  await hush.click(...center(bar.backFrame));
  return hush.waitFor("the task running and back in its tab", s => !task(s)?.shownInCard);
}

test("a started task is listed, a click shows its page without focus, and a shown task still runs and stays awake", async () => {
  expect((await mcp.tool("task_start", { name: "peek", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "peek", doing: "Opening the form.",
                                      code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` })).isError).toBe(false);
  // Claude's row spins beside the Ask Claude icon and shows what the agent does while it calls, then both rest and the row stays.
  const busy = await hush.waitFor("the line on the row", s => s.sidebar.claude?.rows[0]?.doing === "Opening the form");
  expect(busy.sidebar.claude.rows).toMatchObject([{ task: "peek", title: "peek", working: true, spins: true, needsYou: false, shown: false }]);
  expect(busy.toolbar.ask.spins).toBe(true);
  expect(busy.toolbar.ask.label).toContain("peek is working");
  await Bun.sleep(350);
  await hush.capture("peek-working");
  const rested = await hush.waitFor("the row at rest", s => s.sidebar.claude?.rows[0]?.working === false && !s.toolbar.ask.spins);
  expect(rested.sidebar.claude.rows).toMatchObject([{ task: "peek", spins: false, doing: null }]);
  // The rows live in the title's dropdown, and the panel stays open for the rest of the file.
  await hush.key("e", "cmd");
  await hush.waitFor("the panel open", s => s.answerCard.open);
  const listed = await hush.chatList();
  expect(rows(listed)).toHaveLength(1);
  // A resting task keeps a still dot instead of a spinner.
  expect(rows(listed)[0]).toMatchObject({ name: "peek", mark: "task", needsYou: false, spins: false });

  const shown = await peek();
  expect(task(shown)).toMatchObject({ key: false, claims: false, state: "running", shownInCard: true, card: { bar: { button: "Take over", hint: null } } });
  expect(task(shown).card.frame.w).toBeGreaterThan(400);
  // The page starts under the strip, and the toolbar and sidebar read Claude's page rather than the user's tab.
  expect(task(shown).card.frame.y).toBe(task(shown).card.bar.frame.y + task(shown).card.bar.frame.h);
  expect(shown.address).toContain("127.0.0.1");
  expect(shown.addressEditable).toBe(false);
  expect(shown.devBar.shown).toBe(false);
  expect(shown.toolbar.back.enabled).toBe(true);
  const tab = shown.tabs.general.active;
  expect(shown.sidebar.rows.find((r: any) => r.id === tab)?.raised).toBe(false);
  expect(shown.sidebar.claude.rows).toMatchObject([{ task: "peek", shown: true }]);
  await panel().capture("peek");
  expect(task(shown).card.bar.title).toBe("Claude's page");
  const ran = await mcp.tool("execute", { task: "peek", doing: "Reading the form's title", code: "return await page.title()" });
  expect(ran.text).toStartWith("value: Form");
  // The strip over the task's page says what Claude does there while it works.
  await hush.waitFor("the line on the strip", s => task(s)?.card.bar.title === "Reading the form's title");
  await panel().capture("peek-doing");

  await Bun.sleep(twoIntervals);
  expect(task(await hush.state())).toMatchObject({ shownInCard: true, state: "running", card: { bar: { title: "Claude's page" } } });
  expect(await fits("Claude's page")).toMatchObject({ title: "Claude's page" });
  expect(logged().map(e => e.event)).not.toContain("suspended");
});

// The strip's title gets shorter and never cut, so who has the page stays readable beside the buttons in the narrowest window with the panel open.
async function fits(what: string) {
  const wide = (await hush.state()).window.frame;
  await hush.call("debug.windowSize", { width: 640, height: wide.h });
  // The panel holds the window wider than 640, so the window stops at its own least width.
  const narrow = await hush.waitFor("the narrowest window", s => s.window.frame.w < wide.w && !s.toast.shown);
  await hush.capture(`peek-narrow-${what.replaceAll(" ", "-")}`);
  const bar = task(narrow).card.bar;
  const { x, w } = bar.titleFrame;
  expect({ what, cut: bar.titleCut, over: x + w > Math.min(bar.buttonFrame.x, bar.pickerFrame?.x ?? Infinity) }).toEqual({ what, cut: false, over: false });
  await hush.call("debug.windowSize", { width: wide.w, height: wide.h });
  await hush.waitFor("the window back", s => s.window.frame.w === wide.w);
  return bar;
}

// The page keeps every event a hand can send it, so a test sees what reached it.
const listen = `await page.evaluate(() => {
  document.body.style.minHeight = "6000px";
  window.heard = [];
  for (const type of ["mousedown", "mouseup", "click", "auxclick", "contextmenu", "keydown", "paste", "beforeinput"])
    addEventListener(type, () => heard.push(type), true);
})`;
const read = async (what: string) => (await mcp.tool("execute", { task: "peek", code: `return await page.evaluate(() => ${what})` })).text.split("\n")[0];
const until = async (what: string) =>
  expect((await mcp.tool("execute", { task: "peek", code: `await page.waitForFunction(() => ${what})` })).isError).toBe(false);

test("while Claude has the page, the user's click, key, paste, undo, reload, Back and swipe only show a hint, and the page still scrolls", async () => {
  expect((await mcp.tool("execute", { task: "peek", code: `await page.goto(${JSON.stringify(fixtures.url("/second"))}); await page.goto(${JSON.stringify(fixtures.url("/form"))}); ${listen}` })).isError).toBe(false);
  const s = await hush.waitFor("the page at rest", s => task(s)?.card?.bar.title === "Claude's page" && task(s).pages[0].title === "Form");
  const spot = center(task(s).card.frame);
  const tries: [string, () => Promise<unknown>][] = [
    ["click", () => hush.click(...spot)],
    ["key", () => hush.key("a")],
    ["paste", () => hush.key("v", "cmd")],
    ["undo", () => hush.key("z", "cmd")],
    ["reload", () => hush.key("r", "cmd")],
    ["back", () => hush.key("[", "cmd")],
    ["swipe", () => hush.swipe(...spot, 300)],
    ["click", () => hush.click(...spot, "middle")],
    ["key", () => hush.key("tab")],
    ["click", () => hush.click(...spot, "back")],
  ];
  for (const [what, act] of tries) {
    await act();
    const told = await hush.waitFor(`the hint after the ${what}`, s => task(s)?.card?.bar.hint === what);
    // The page hears no pointer either, so nothing in it lights up under the user's mouse as if it would answer.
    expect(task(told)).toMatchObject({ state: "running", card: { pointer: false,
      bar: { title: "Claude has this page", address: "Take over to click or type", button: "Take over", lit: true,
        said: "Claude has this page. Take over to click or type." } } });
  }
  await hush.capture("peek-hint");
  expect(await read("heard.join() + location.pathname")).toBe("value: /form");

  // A look around the page is no accident, so the wheel and the scroll keys work, and the page hears no key.
  await hush.wheel(...spot, 0, { dy: -10, count: 3 });
  await until("scrollY > 0");
  const wheeled = Number((await read("scrollY")).slice(7));
  await hush.key("space");
  // WebKit drops a jump to the top while another scroll still moves, in the user's own tabs too, so this one waits for the page to rest.
  await until(`scrollY > ${wheeled + 100} && window.at === (window.at = scrollY)`);
  await hush.key("home");
  await until("scrollY === 0");
  expect(await read("heard.length")).toBe("value: 0");

  // A right click offers what the task's row offers, never the page's own menu.
  expect((await hush.menu(...spot, "Copy Link")).items).toEqual(["Back to your tab", "Copy Link", "Open in New Tab", "Take Over", "End Task"]);
  const after = await hush.waitFor("the hint gone", s => task(s)?.card?.bar.hint === null && task(s).card.bar.title === "Claude's page");
  expect(task(after)).toMatchObject({ state: "running", key: false, card: { bar: { lit: false } } });
  expect(task(after).card.bar.address).toEndWith("/form");

  // Back's own menu lists the history of the page in the card, and a pick from it waits for Take over as the button does.
  expect((await hush.menu(...center(after.toolbar.back.frame), "Second")).items[0]).toBe("Second");
  await hush.waitFor("the hint after the pick", s => task(s)?.card?.bar.hint === "back");
  expect(await read("location.pathname")).toBe("value: /form");
  expect(after.app.active).toBe(false);
  expect(logged().map(e => e.event)).not.toContain("paused");
});

test("Take over gives the user the page, the agent is refused until Hand back, and a held task stays awake", async () => {
  const s = await hush.state();
  const spot = center(task(s).card.frame);
  expect(s.tips).toContainEqual(["Take over", "Take over ⇧⌘L"]);
  expect(s.tips).toContainEqual(["Back to your tab", "Back to your tab ⌘W"]);
  await hush.click(...center(task(s).card.bar.buttonFrame));
  const paused = await hush.waitFor("the page the user's", s => task(s)?.state === "paused");
  // The card is in the main window, so no panel or window can take the keyboard from the user.
  expect(task(paused)).toMatchObject({ reason: "user", key: false, card: { pointer: true, bar: { title: "You have this page", button: "Hand back", lit: true, hint: null } } });
  expect(task(paused).card.bar.address).toEndWith("/form");
  expect(paused.sidebar.claude.rows).toMatchObject([{ task: "peek", title: "peek", mark: "Yours", working: false }]);
  expect(paused.tips).toContainEqual(["Hand back", "Hand back ⇧⌘L"]);
  expect(paused.app.active).toBe(false);
  expect(paused.responder.inPage).toBe(true);
  expect(task(paused).card.bar.said).toBe("You have this page.");
  await hush.capture("peek-yours");
  await hush.click(...spot);
  await hush.key("a");

  // An older agent asks with no wait and is refused at once. A current one waits, which S21 checks.
  await expect(hush.call("task.act", { name: "peek" })).rejects.toMatchObject({ code: "paused",
    reason: expect.stringContaining("the user took over task peek in Hush, so nothing ran.") });
  expect((await mcp.tool("events", { task: "peek" })).text)
    .toContain("the user took over the task in Hush, so execute and dialog wait until the user hands it back");
  expect((await mcp.tool("task_list", {})).text).toStartWith("peek (general) paused, held here");

  await Bun.sleep(twoIntervals);
  expect(task(await hush.state()).pages[0].title).toBe("Form");

  // Nothing above was a step the agent got to take, so the row doesn't spin.
  expect((await handBack()).sidebar.claude.rows).toMatchObject([{ task: "peek", working: false, spins: false }]);
  // The page goes back into the task's own window, where the agent's next read keeps it drawing.
  await hush.waitFor("the page back in its window", s => task(s).pages.every((p: any) => p.host === "task"));
  const heard = await mcp.tool("execute", { task: "peek", code: "return 7" });
  expect(heard.text).toStartWith("handed_back: ");
  expect(heard.text).toContain("the user handed the task back");
  expect((await mcp.tool("execute", { task: "peek", code: "return 7" })).text).toStartWith("value: 7");
  expect(logged().map(e => e.event).filter(e => e === "paused" || e === "resumed")).toEqual(["paused", "resumed"]);
  // The page heard the click and the key the user made while they had it, and nothing from before.
  // WebKit queues a mouse up behind its mouse down but sends a key at once, so the key can come before the click.
  expect(await read("heard.sort().join()")).toBe("value: click,keydown,mousedown,mouseup");
});

test("on Claude's page, Cmd+Shift+L takes over and hands back, Cmd+F is off, the user's Cmd+R reloads it once they have it, and Cmd+L goes back to their tab", async () => {
  expect((await mcp.tool("execute", { task: "peek", code: "await page.evaluate(() => { document.title = 'marked' })" })).isError).toBe(false);
  await peek();
  await hush.waitFor("the agent's title", s => task(s).pages[0].title === "marked");
  const lent = (await hush.state()).lends;

  const lendItem = async () => (await hush.mainMenu("Tabs")).items.find((i: any) => /Claude/.test(i.title ?? i));
  expect(JSON.stringify(await lendItem())).toContain("Take Over Claude's Page");
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the page the user's", s => task(s).state === "paused");
  expect(JSON.stringify(await lendItem())).toContain("Hand Back to Claude");
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the page Claude's", s => task(s).state === "running");
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the page the user's again", s => task(s).state === "paused");
  // The shortcut lends the user's own tab anywhere else, so it must leave the tab under the page alone.
  expect((await hush.state()).lends).toEqual(lent);

  await panel().key("f", "cmd");
  await panel().key("r", "cmd");
  const reloaded = await hush.waitFor("the page reloaded", s => task(s).pages[0].title === "Form");
  expect(task(reloaded)).toMatchObject({ state: "paused", reason: "user" });
  // Chromium hands a key the page didn't use back to the menu later, so the find bar is checked after the reload.
  expect(reloaded.find.shown).toBe(false);
  await hush.menu(...center(reloaded.toolbar.back.frame), "Second");
  const gone = await hush.waitFor("the page back by the menu", s => task(s).pages[0].title === "Second");
  await hush.menu(...center(gone.toolbar.forward.frame), "Form");
  await hush.waitFor("the page forward by the menu", s => task(s).pages[0].title === "Form");

  await panel().key("l", "cmd");
  await hush.waitFor("the card gone and the address field focused", s => !task(s).shownInCard && s.responder.inAddress);
  await hush.key("escape");
  await peek();
  await handBack();
  expect((await mcp.tool("execute", { task: "peek", code: "return 1" })).text).toStartWith("handed_back: ");
});

test("a task with two pages gets a page picker in the strip, and picking a page shows it without taking the task over", async () => {
  const opened = await mcp.tool("execute", { task: "peek", code: `const p = await context.newPage(); await p.goto(${JSON.stringify(fixtures.url("/second"))})` });
  expect(opened.isError).toBe(false);
  const shown = await peek();
  expect(task(shown).pages.map((p: any) => [p.title, p.shown])).toEqual([["Form", false], ["Second", true]]);
  expect(task(shown).card.bar).toMatchObject({ pickerTitle: "Page 2 of 2" });
  await panel().capture("peek-picker");

  await panel().menu(...center(task(shown).card.bar.pickerFrame), "Form");
  const picked = await hush.waitFor("the first page in the card", s => task(s).pages[0].shown && task(s).pages[0].visibility === "visible");
  expect(task(picked)).toMatchObject({ state: "running", card: { bar: { pickerTitle: "Page 1 of 2" } } });
  // The keyboard was on the page that left, so it goes to the one that came.
  await hush.click(...center(task(picked).card.frame));
  await hush.waitFor("the keyboard over the page", s => s.responder.class === "ClaudeShield");
  await panel().menu(...center(task(picked).card.bar.pickerFrame), "Second");
  expect((await hush.waitFor("the second page in the card", s => task(s).pages[1].shown)).responder.class).toBe("ClaudeShield");
  expect(await fits("two pages")).toMatchObject({ title: "Claude's" });
  await panel().menu(...center(task(picked).card.bar.pickerFrame), "Form");
  await hush.waitFor("the first page again", s => task(s).pages[0].shown);
  // Going back to the tab lets go of the task too, so this call keeps it awake for the next test.
  await mcp.tool("execute", { task: "peek", code: "return 1" });
  await panel().key("w", "cmd");
  const back = await hush.waitFor("the card gone", s => !task(s).shownInCard);
  // Both pages are back in the task window, hidden, so a keep of the picker leaves nothing behind in the card.
  expect(task(back).pages.map((p: any) => p.host)).toEqual(["task", "task"]);
});

test("a task's navigation follows in the strip and toolbar, and a second task replaces the first without losing the card", async () => {
  expect((await mcp.tool("task_start", { name: "switch-a", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "switch-a", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` })).isError).toBe(false);
  expect((await mcp.tool("task_start", { name: "switch-b", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "switch-b", code: `await page.goto(${JSON.stringify(fixtures.url("/second"))})` })).isError).toBe(false);
  const before = await hush.state();
  const tabs = before.tabs.general.open.length;
  const tabURL = before.page?.url;

  await hush.call("debug.claudePage", { task: "switch-a" });
  await hush.waitFor("task A in the card", s => s.tasks.find((t: any) => t.name === "switch-a")?.shownInCard === true);
  await hush.call("debug.claudePage", { task: "switch-b" });
  const b = await hush.waitFor("task B in the card", s => s.tasks.find((t: any) => t.name === "switch-b")?.shownInCard === true);
  expect(b.tasks.find((t: any) => t.name === "switch-a")).toMatchObject({ shownInCard: false, card: null });
  // A link followed under the user moves the strip's address and the toolbar with it.
  expect((await mcp.tool("execute", { task: "switch-b", code: `await page.goto(${JSON.stringify(fixtures.url("/hello"))})` })).isError).toBe(false);
  const nav = await hush.waitFor("the strip's new address", s => s.tasks.find((t: any) => t.name === "switch-b")?.card?.bar.address.endsWith("/hello"));
  expect(nav.address).toContain("127.0.0.1");
  // Cmd+W leaves B's page rather than closing the user's tab.
  await hush.key("w", "cmd");
  const out = await hush.waitFor("B's page gone", s => s.tasks.find((t: any) => t.name === "switch-b")?.shownInCard === false);
  expect(out.tabs.general.open).toHaveLength(tabs);
  expect(out.page?.url).toBe(tabURL);

  // The row's Take Over shows the page it gives, and a right click on a page the user has shows the page's own menu.
  const row = (await hush.state()).sidebar.claude.rows.find((r: any) => r.task === "switch-b");
  await hush.menu(...center(row.frame), "Take Over");
  const shown = await hush.waitFor("B the user's, in the card", s => s.tasks.find((t: any) => t.name === "switch-b")?.shownInCard === true
    && s.tasks.find((t: any) => t.name === "switch-b").state === "paused");
  await hush.click(...center(shown.tasks.find((t: any) => t.name === "switch-b").card.frame), "right");
  const menu = await hush.waitFor("the page menu", s => s.pageMenu != null && s.pageMenu.items.length > 0);
  expect(menu.pageMenu.items).toContain("Reload");
  expect(menu.pageMenu.items).not.toContain("Inspect");
  await hush.menu(...center(menu.sidebar.claude.rows.find((r: any) => r.task === "switch-b").frame), "Hand Back");
  await hush.waitFor("B running again", s => s.tasks.find((t: any) => t.name === "switch-b")?.state === "running");
  expect((await mcp.tool("task_end", { task: "switch-a" })).text).toBe("ended switch-a");
  expect((await mcp.tool("task_end", { task: "switch-b" })).text).toBe("ended switch-b");
});

test("a task's last page closing leaves the card and restores the user's tab", async () => {
  expect((await mcp.tool("task_start", { name: "closing", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "closing", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` })).isError).toBe(false);
  await hush.call("debug.claudePage", { task: "closing" });
  await hush.waitFor("the last page in the card", s => s.tasks.find((t: any) => t.name === "closing")?.shownInCard === true);
  await hush.call("debug.kill", { task: "closing" });
  const gone = await hush.waitFor("the card gone with its last page", s => s.tasks.find((t: any) => t.name === "closing")?.shownInCard === false
    && s.tasks.find((t: any) => t.name === "closing")?.pages.length === 0);
  expect(gone.page?.url).not.toBe(fixtures.url("/form"));
  expect((await mcp.tool("task_end", { task: "closing" })).text).toBe("ended closing");
});

test("a task the user has shows its mark in the chats list, and after Hand back the task sleeps", async () => {
  // A busy Mac can spend the task's whole idle time on the tests above, so it starts again here if it fell asleep.
  expect((await mcp.tool("task_start", { name: "peek", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  await peek();
  const bar = task(await hush.state()).card.bar;
  await panel().click(...center(bar.buttonFrame));
  expect(task(await hush.waitFor("the page the user's", s => task(s)?.state === "paused"))).toMatchObject({ reason: "user", shownInCard: true });
  const paused = await hush.chatList();
  expect(rows(paused)[0]).toMatchObject({ name: "peek", mark: "paused", spins: false });
  await hush.capture("peek-paused-row");
  await hush.key("escape");
  await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null);
  await handBack();

  const gone = await hush.waitFor("the task asleep", s => !task(s), twoIntervals + 3000);
  expect(logged().at(-1)).toMatchObject({ event: "suspended", reason: "idle" });
});

test("Claude's page is a place like a tab: Copy URL, the address and its row's menu copy its link, and Ctrl+Tab counts it", async () => {
  const shownTask = (s: any) => s.tasks.find((t: any) => t.name === "switch-tab");
  expect((await mcp.tool("task_start", { name: "switch-tab", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "switch-tab", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` })).isError).toBe(false);
  const tabURL = (await hush.state()).page?.url;
  const form = fixtures.url("/form");
  await hush.call("debug.claudePage", { task: "switch-tab" });
  await hush.waitFor("the task's page in the card", s => shownTask(s)?.shownInCard === true);

  // Cmd+Shift+C copies the page the user sees, never the tab hidden under it.
  await hush.call("debug.clipboard", { text: "before" });
  await hush.key("c", "cmd", "shift");
  await hush.waitFor("Claude's page's address copied", s => s.clipboard === form && s.toast.text === "Copied URL");
  // A click on the read-only address selects the whole URL, so Cmd+C copies it as on a tab.
  await hush.call("debug.clipboard", { text: "before" });
  let s = await hush.state();
  await hush.click(...center(s.toolbar.title.frame), "left", 1, [], 120);
  s = await hush.waitFor("the whole address selected", s => s.responder.inAddress && s.address === form
    && s.addressSelection?.[0] === 0 && s.addressSelection?.[1] === form.length);
  expect(s.addressEditable).toBe(false);
  await hush.key("c", "cmd");
  await hush.flags();
  await hush.waitFor("the address copied", s => s.clipboard === form);
  // Return in the read-only field leaves the tab under the page where it was.
  await hush.key("return");
  await Bun.sleep(300);
  expect((await hush.state()).page?.url).toBe(tabURL);
  await hush.key("escape");
  await hush.waitFor("the address at rest", s => !s.responder.inAddress && s.address === "127.0.0.1:" + new URL(form).port);

  // The row's menu holds the page items a tab row has, before the task's own.
  await hush.call("debug.clipboard", { text: "before" });
  s = await hush.state();
  const row = s.sidebar.claude.rows.find((r: any) => r.task === "switch-tab");
  const menu = await hush.menu(...center(row.frame), "Copy Link");
  expect(menu.items).toEqual(["Back to your tab", "Copy Link", "Open in New Tab", "Take Over", "End Task"]);
  await hush.waitFor("the row's link copied", s => s.clipboard === form);

  // Holding Ctrl lists Claude's page first, as the place the user is, with its own pill and picture.
  await hush.key("tab", "ctrl");
  s = await hush.waitFor("the strip", s => s.switcher?.shown && s.switcher.pictures[0] && s.thumbnailAsks === 0);
  expect(s.switcher.selected).toBe(1);
  expect([s.switcher.ids[0], s.switcher.titles[0], s.switcher.claude[0]]).toEqual(["claude:switch-tab", "Form", true]);
  // The tab under the page comes next, and only a task's page carries the Claude pill.
  expect([s.switcher.ids[1], s.switcher.claude[1]]).toEqual([s.tabs.general.active, false]);
  expect(s.switcher.ids.filter((_: string, i: number) => s.switcher.claude[i]).every((id: string) => id.startsWith("claude:"))).toBe(true);
  await hush.capture("peek-switcher");
  // The idle clock can run out while the page is off the card, so a read just before each way back restarts it.
  const stayAwake = () => mcp.tool("snapshot", { task: "switch-tab" });
  // Ctrl's release shows the tab that sat under the page, and a quick Ctrl+Tab goes back to the page.
  await stayAwake();
  await hush.flags();
  await hush.waitFor("the user's tab back", s => shownTask(s)?.shownInCard === false && s.page?.url === tabURL && s.switcher === null);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("Claude's page again", s => shownTask(s)?.shownInCard === true && s.switcher === null);
  // Back to your tab counts the tab as seen, so the next quick Ctrl+Tab still lands on the page.
  await stayAwake();
  await hush.key("w", "cmd");
  await hush.flags();
  await hush.waitFor("the tab after Cmd+W", s => shownTask(s)?.shownInCard === false);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("Claude's page after Cmd+W", s => shownTask(s)?.shownInCard === true);
  expect(shownTask(await hush.state()).state).toBe("running");
  await stayAwake();
  await hush.key("w", "cmd");
  await hush.flags();
  await hush.waitFor("the tab once more", s => shownTask(s)?.shownInCard === false);
  expect((await mcp.tool("task_end", { task: "switch-tab" })).text).toBe("ended switch-tab");
});

test("Claude types in its page while the user types in the panel beside it, and each keeps their own words", async () => {
  const name = "switch-typing";
  const typing = (s: any) => s.tasks.find((t: any) => t.name === name);
  const run = async (code: string) => (await mcp.tool("execute", { task: name, code })).text.split("\n")[0];
  expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  // Claude is halfway through a rich text box when its page moves into the card, so its next keys must still land at the caret.
  expect(await run(`await page.goto(${JSON.stringify(fixtures.url("/paste"))}); await page.click("#box");
    await page.keyboard.insertText("hidden."); await page.keyboard.press("ArrowLeft"); return await page.innerText("#box")`)).toBe("value: hidden.");
  await hush.panel(name).open();
  const shown = await hush.waitFor("the panel beside Claude's page", s => s.answerCard.open && s.answerCard.field);
  await hush.click(...center(shown.answerCard.field));
  await hush.type("my own ");
  await hush.waitFor("the user's first words", s => s.answerCard.text === "my own " && s.answerCard.inField);

  expect(await run(`await page.keyboard.insertText(", shown"); await page.keyboard.press("!"); return await page.innerText("#box")`)).toBe("value: hidden, shown!.");
  expect(await run(`await page.goto(${JSON.stringify(fixtures.url("/compose"))}); await page.fill("textarea", "typed by claude");
    return await page.inputValue("textarea")`)).toBe("value: typed by claude");
  await hush.type("words");
  const after = await hush.waitFor("the user's last words", s => s.answerCard.text === "my own words");
  expect([after.answerCard.inField, after.responder.inPage, typing(after).state]).toEqual([true, false, "running"]);
  expect(await run(`return await page.inputValue("textarea")`)).toBe("value: typed by claude");

  await hush.key("a", "cmd");
  await hush.key("delete");
  await hush.flags();
  expect((await mcp.tool("task_end", { task: name })).text).toBe(`ended ${name}`);
});

// WebKit has no browser session, but each page Hush makes takes the next number, so a marker page before and after shows any made between.
async function numbered() {
  const loose = (s: any): number[] => s.pages.filter((p: any) => p.tab === null).map((p: any) => p.id);
  const mark = async () => {
    const had = loose(await hush.state());
    await hush.call("task.start", { name: "mark", space: "general", allow: ["127.0.0.1"] });
    const made = (s: any) => loose(s).filter(id => !had.includes(id));
    const [id] = made(await hush.waitFor("the marker's page", s => made(s).length === 1));
    await hush.call("task.end", { name: "mark" });
    await hush.waitFor("the marker's page gone", s => !loose(s).includes(id!));
    return id!;
  };
  const before = await mark();
  return async () => Array.from({ length: await mark() - before - 1 }, (_, i) => `page ${before + 1 + i}`);
}

test("task_end ends the sleeping task without loading its pages, and a later task_start starts it fresh", async () => {
  const taskFile = () => JSON.parse(readFileSync(join(hush.dir, "tasks", "peek", "task.json"), "utf8"));
  expect(taskFile()).toMatchObject({ state: "suspended", pages: [fixtures.url("/form"), fixtures.url("/second")] });
  const pages = (await hush.state()).counts.pages;
  // A woken task's pages can open and close inside the call, so this counts every page made meanwhile.
  const made = await numbered();
  const ended = await mcp.tool("task_end", { task: "peek" });
  expect(ended).toMatchObject({ isError: false, text: "ended peek" });
  expect(await made()).toEqual([]);
  expect((await hush.state()).counts.pages).toBe(pages);
  expect(taskFile()).toMatchObject({ state: "ended", pages: [] });
  expect(logged().slice(-2).map(e => e.event)).toEqual(["suspended", "ended"]);
  const listed = (await mcp.tool("task_list", {})).text.split("\n");
  // The card checks' own tasks and WebKit's marker task leave records, so their lines drop out here.
  expect(listed.filter(l => !/^(mark|switch-|closing)/.test(l))).toEqual(["peek (general) ended"]);

  const fresh = await mcp.tool("task_start", { name: "peek", space: "general", allow: ["127.0.0.1"] });
  expect(fresh.text).toStartWith("task peek in general, started");
  expect(fresh.text).toContain("about:blank");
  expect(fresh.text).not.toContain("/form");
  expect((await mcp.tool("task_end", { task: "peek" })).text).toBe("ended peek");
});

const named = (s: any, name: string) => s.tasks.find((t: any) => t.name === name);
const rowOf = (s: any, name: string) => s.sidebar.claude?.rows.find((r: any) => r.task === name);
const strip = (s: any, name: string) => named(s, name)?.card?.bar;
const pageOf = (s: any) => s.pages.find((p: any) => p.tab === null && p.url?.endsWith("/form"))?.id;

async function started(name: string) {
  expect((await mcp.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: name, code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` })).isError).toBe(false);
}

async function shown(name: string) {
  await hush.click(...center(rowOf(await hush.state(), name).frame));
  return hush.waitFor(`${name} in the card`, s => named(s, name)?.card && named(s, name).pages[0]?.host === "card");
}

async function takenOver(name: string) {
  await hush.click(...center(strip(await shown(name), name).buttonFrame));
  return hush.waitFor("the page the user's", s => named(s, name)?.reason === "user");
}

// Ends the way a user leaves a page, with a click on a tab of their own.
async function backToTab() {
  const s = await hush.state();
  await hush.click(...center(s.sidebar.rows.find((r: any) => r.selected || r.shown || r.frame).frame));
  return hush.waitFor("the user's own tab", s => !s.tasks.some((t: any) => t.shownInCard));
}

test("task_end leaves a page the user looks at open as Done: they can use it, no agent or update waits on it, and leaving it closes it", async () => {
  await started("looked");
  const before = await shown("looked");
  expect(before.update.busy).toContain("an agent task is open");
  expect((await mcp.tool("task_end", { task: "looked" })).text).toBe("ended looked");
  const s = await hush.waitFor("the page Done", s => named(s, "looked")?.state === "done");
  expect(named(s, "looked")).toMatchObject({ shownInCard: true, card: { pointer: true, bar: { title: "Claude is done", said: "Claude is done.", button: "Close", lit: true, needsYou: false, backFrame: null } } });
  expect(strip(s, "looked").address).toEndWith("/form");
  expect(rowOf(s, "looked")).toMatchObject({ title: "looked", mark: "Done", label: "looked, done", working: false, shown: true });
  expect(s.tips).toContainEqual(["Close", "Close ⌘W"]);
  expect(s.counts.pages).toBe(before.counts.pages);
  expect(s.update.busy).not.toContain("an agent task is open");
  expect((await mcp.tool("task_list", {})).text).toContain("looked (general) ended");
  expect((await mcp.tool("execute", { task: "looked", code: "return 7" })).text).toStartWith("no_session:");
  await hush.capture("peek-done");

  await hush.call("debug.eval", { page: pageOf(s), js: `addEventListener("click", () => { document.title = "clicked"; })` });
  await hush.click(...center(named(s, "looked").card.frame));
  await hush.waitFor("the user's click in the page", s => named(s, "looked").pages[0].title === "clicked");
  // Nothing is left to take over or hand back.
  await hush.key("l", "cmd", "shift");
  expect(named(await hush.state(), "looked").state).toBe("done");

  await backToTab();
  const left = await hush.waitFor("the page closed", s => !named(s, "looked") && s.counts.pages === before.counts.pages - 1);
  expect(rowOf(left, "looked")).toBeUndefined();
});

test("a page the user took over, or a sign-in they opened, stays as Done once they leave it, and Close, ⌘W or its row's X closes it", async () => {
  const asks = async (name: string) =>
    expect((await mcp.tool("handoff", { task: name, message: "Sign in.", wait_s: 1 })).text).toStartWith("handoff_pending");
  for (const [name, have, close] of [
    ["kept-close", () => takenOver("kept-close"), async () => hush.click(...center(strip(await shown("kept-close"), "kept-close").buttonFrame))],
    ["kept-key", () => takenOver("kept-key"), async () => { await shown("kept-key"); await hush.key("w", "cmd"); }],
    ["kept-asked", async () => { await takenOver("kept-asked"); await backToTab(); await asks("kept-asked"); await shown("kept-asked"); },
      async () => { await shown("kept-asked"); await hush.key("w", "cmd"); }],
    ["kept-x", async () => { await asks("kept-x"); await shown("kept-x"); }, async () => {
      await hush.hover(...center(rowOf(await hush.state(), "kept-x").frame));
      const s = await hush.waitFor("the row's X", s => rowOf(s, "kept-x")?.close);
      expect(s.tips).toContainEqual(["Close", "Close"]);
      await hush.click(...center(rowOf(s, "kept-x").close));
    }],
  ] as [string, () => Promise<unknown>, () => Promise<unknown>][]) {
    await started(name);
    await have();
    await backToTab();
    const pages = (await hush.state()).counts.pages;
    expect((await mcp.tool("task_end", { task: name })).text).toBe(`ended ${name}`);
    const done = await hush.waitFor("the row Done", s => rowOf(s, name)?.mark === "Done");
    expect(named(done, name)).toMatchObject({ state: "done", shownInCard: false });
    expect(done.counts.pages).toBe(pages);
    expect(strip(await shown(name), name)).toMatchObject({ title: "Claude is done", button: "Close" });
    await backToTab();
    expect(named(await hush.state(), name)).toMatchObject({ state: "done" });
    const tab = (await hush.state()).page?.url;
    await close();
    const gone = await hush.waitFor(`${name} closed`, s => !named(s, name) && !rowOf(s, name) && s.counts.pages === pages - 1);
    expect(gone.page?.url).toBe(tab);
  }
});

test("the X on a task's row ends it at once while Claude rests and asks first while Claude works, and Claude's next call hears of it", async () => {
  // The test before left the pointer where this row lands.
  await hush.hover(700, 400);
  await started("crossed");
  const rests = await hush.waitFor("Claude at rest", s => rowOf(s, "crossed")?.working === false);
  expect(rowOf(rests, "crossed").close).toBeNull();
  await hush.hover(...center(rowOf(rests, "crossed").frame));
  const over = await hush.waitFor("the row's X", s => rowOf(s, "crossed")?.close);
  expect(over.tips).toContainEqual(["End Task", "End Task"]);
  await hush.capture("peek-row-x");
  await hush.click(...center(rowOf(over, "crossed").close));
  const ended = await hush.waitFor("the task gone", s => !named(s, "crossed") && !rowOf(s, "crossed"));
  expect(ended.ask).toBeNull();
  for (const next of [await mcp.tool("execute", { task: "crossed", code: "return 7" }), await mcp.tool("task_end", { task: "crossed" })]) {
    expect(next.isError).toBe(true);
    expect(next.text).toStartWith("task_closed: the user closed task crossed in Hush");
  }
  expect((await mcp.tool("task_start", { name: "crossed", space: "general", allow: ["127.0.0.1"] })).text).toStartWith("task crossed in general, started");
  expect((await mcp.tool("task_end", { task: "crossed" })).text).toBe("ended crossed");

  await started("busy");
  const script = mcp.tool("execute", { task: "busy", doing: "Reading the form.", code: `
    for (let i = 0; i < 400; i++) await page.evaluate(() => new Promise(r => setTimeout(r, 50)));
    return "ran to the end";` });
  await hush.waitFor("Claude at work", s => rowOf(s, "busy")?.working === true);
  const cross = async () => {
    await hush.hover(...center(rowOf(await hush.state(), "busy").frame));
    await hush.click(...center(rowOf(await hush.waitFor("the row's X", s => rowOf(s, "busy")?.close), "busy").close));
    return hush.waitFor("the question", s => s.ask?.title === "End busy?");
  };
  expect((await cross()).ask).toMatchObject({ destructive: true, buttons: [{ title: "End Task" }, { title: "Cancel" }] });
  await hush.capture("peek-end-ask");
  await hush.key("escape");
  const kept = await hush.waitFor("the question gone", s => s.ask === null);
  expect(rowOf(kept, "busy")).toMatchObject({ working: true });

  // No shortcut reaches Claude's page while the question is up.
  await shown("busy");
  await cross();
  await hush.key("l", "cmd", "shift");
  await hush.key("w", "cmd");
  const still = await hush.state();
  expect(still.ask?.title).toBe("End busy?");
  expect(named(still, "busy")).toMatchObject({ state: "running", shownInCard: true });
  await hush.key("escape");
  await backToTab();

  // The question comes up over one that the user's own tab asks, and leaves that one as it was.
  await hush.call("debug.eval", { js: `setTimeout(() => { window.answered = confirm("Leave the page?"); }, 0); return 1` });
  const asks = (s: any) => s.sheet?.message === "Leave the page?" && s.responder.class === "DialogPanel";
  await hush.waitFor("the tab's own question", asks);
  await cross();
  await hush.key("escape");
  await hush.waitFor("only the tab's question left", s => s.ask === null && asks(s));
  await hush.click(...center((await cross()).ask.buttons[0].frame));
  await hush.waitFor("the task gone", s => !named(s, "busy") && !rowOf(s, "busy"));
  const said = await script;
  expect(said.isError).toBe(true);
  expect(said.text).toContain("task_closed: the user closed task busy in Hush");
  await hush.waitFor("the keyboard back in the tab's question", asks);
  await hush.key("escape");
  await hush.waitFor("the tab's question answered", s => !s.sheet);
  expect((await hush.call("debug.eval", { js: "return window.answered" }) as any).value).toBe(false);
});

test("the question about ending a task goes away when Claude ends that task first", async () => {
  await started("brief");
  const script = mcp.tool("execute", { task: "brief", doing: "Reading the form.", code: `
    for (let i = 0; i < 40; i++) await page.evaluate(() => new Promise(r => setTimeout(r, 50)));` });
  await hush.waitFor("Claude at work", s => rowOf(s, "brief")?.working === true);
  await hush.hover(...center(rowOf(await hush.state(), "brief").frame));
  await hush.click(...center(rowOf(await hush.waitFor("the row's X", s => rowOf(s, "brief")?.close), "brief").close));
  await hush.waitFor("the question", s => s.ask?.title === "End brief?");
  expect((await script).isError).toBe(false);
  expect((await mcp.tool("task_end", { task: "brief" })).text).toBe("ended brief");
  await hush.waitFor("the question gone with its task", s => s.ask === null && !named(s, "brief"));
});

test("a page that crashes while the user has it says so, gives the task back, and a sign-in on it ends with its own error", async () => {
  await started("fell");
  await takenOver("fell");
  await hush.call("debug.kill", { task: "fell" });
  const s = await hush.waitFor("the page gone and the task Claude's", s => named(s, "fell")?.pages.length === 0 && named(s, "fell").reason === null);
  expect(s.toast).toMatchObject({ shown: true, text: "Claude's page crashed, so Hush closed it" });
  expect(s.tasks.some((t: any) => t.shownInCard)).toBe(false);
  expect(rowOf(s, "fell")).toMatchObject({ mark: null, needsYou: false });
  const next = (await mcp.tool("execute", { task: "fell", code: "return 7" })).text;
  expect(next).toStartWith("handed_back: the page the user had is gone, so nothing ran\n");
  expect(next).toContain(" crashed, so Hush closed it");
  expect(next).not.toContain("the user closed it");
  expect((await mcp.tool("task_end", { task: "fell" })).text).toBe("ended fell");

  await started("fell-asked");
  const ask = mcp.tool("handoff", { task: "fell-asked", message: "Sign in." });
  await hush.waitFor("the ask", s => named(s, "fell-asked")?.handoff === "Sign in.");
  await shown("fell-asked");
  await hush.call("debug.kill", { task: "fell-asked" });
  const lost = await ask;
  expect(lost.isError).toBe(true);
  expect(lost.text).toStartWith("handoff_lost: the page closed before the user finished");
  expect(lost.text).toContain(" crashed, so Hush closed it");
  const after = await hush.waitFor("nothing asked", s => named(s, "fell-asked")?.handoff === null);
  expect(rowOf(after, "fell-asked")).toMatchObject({ needsYou: false });
  expect((await mcp.tool("task_end", { task: "fell-asked" })).text).toBe("ended fell-asked");

  // With no call left to hear it, the next step does, and runs nothing.
  await started("fell-late");
  expect((await mcp.tool("handoff", { task: "fell-late", message: "Sign in.", wait_s: 1 })).text).toStartWith("handoff_pending: ");
  await hush.call("debug.kill", { task: "fell-late" });
  await hush.waitFor("the late ask gone", s => named(s, "fell-late")?.handoff === null);
  const told = (await mcp.tool("execute", { task: "fell-late", code: "return 7" })).text;
  expect(told).toStartWith("handed_back: the page for the handoff \"Sign in.\" closed before the user finished, so nothing ran\n");
  expect(told).toContain("  the handoff's page closed before the user finished, so open it again");
  expect((await mcp.tool("task_end", { task: "fell-late" })).text).toBe("ended fell-late");
});

test("the strip speaks an ask that comes to the shown page, then who has the page once it's answered, and an ended task takes its outline with it", async () => {
  await started("spoken");
  await ran("spoken", `await page.goto(${JSON.stringify(fixtures.url("/compose"))})`);
  await shown("spoken");
  const outlined = async () => (await mcp.tool("snapshot", { task: "spoken" })).text.match(/button "Send" \[ref=(e\d+)\]/)![1]!;
  const ask = mcp.tool("approve", { task: "spoken", summary: "Send the note.", ref: await outlined() });
  const s = await hush.waitFor("the ask in the strip", s => named(s, "spoken")?.approval === "Send the note." && strip(s, "spoken")?.needsYou);
  expect(strip(s, "spoken").said).toBe("Claude needs you. Send the note. Click the outlined control on Claude's page to do it.");
  const area = named(s, "spoken").card.frame;
  await hush.click(area.x + area.w / 2, area.y + area.h * 0.75);
  expect((await ask).text).toStartWith("approved");
  const back = await hush.waitFor("Claude's page again", s => strip(s, "spoken")?.needsYou === false);
  expect(strip(back, "spoken").said).toBe("Claude has this page.");

  await ran("spoken", `await page.reload()`);
  expect((await mcp.tool("approve", { task: "spoken", summary: "Send it again.", ref: await outlined(), wait_s: 1 })).text).toStartWith("approval_pending");
  const marks = () => inPage("spoken", "return document.querySelectorAll('[data-hush-stage]').length");
  expect(await marks()).toBe(1);
  expect((await mcp.tool("task_end", { task: "spoken" })).text).toBe("ended spoken");
  await hush.waitFor("the page Done", s => named(s, "spoken")?.state === "done");
  expect(await marks()).toBe(0);
  await backToTab();
});

const ran = async (name: string, code: string) => expect((await mcp.tool("execute", { task: name, code })).isError).toBe(false);
const inPage = async (name: string, js: string) => {
  const url = named(await hush.state(), name).pages[0].url;
  const { pages } = await hush.call("debug.pages") as any;
  return (await hush.call("debug.eval", { page: pages.find((p: any) => p.tab === null && p.url === url).id, js }) as any).value;
};
const becomes = async (what: string, name: string, js: string, right: (value: any) => boolean) => {
  const deadline = performance.now() + 5000;
  let value = await inPage(name, js);
  while (!right(value) && performance.now() < deadline) {
    await Bun.sleep(50);
    value = await inPage(name, js);
  }
  if (!right(value)) throw new Error(`${what} never came, the page answers ${JSON.stringify(value)}`);
};

test("the scroll keys and the trackpad move whatever scrolls in Claude's page, an inner box or a frame too, and still do once the user had it", async () => {
  await started("moves");
  const spot = center(named(await shown("moves"), "moves").card.frame);
  const tall = "<div style='height:6000px'></div>";
  for (const [what, html, box] of [
    ["an inner box", `<div id="box" style="position:fixed;inset:0;overflow:auto">${tall}</div>`, "document.getElementById('box')"],
    ["a frame", `<iframe id="box" style="position:fixed;inset:0;width:100%;height:100%;border:0" srcdoc="${tall}"></iframe>`,
      "document.getElementById('box').contentDocument.scrollingElement"],
    ["a form whose fields are named after its own members",
      `<form name="elementFromPoint"></form><form id="box" style="position:fixed;inset:0;overflow:auto"><input type="hidden" name="scrollTo">${tall}</form>`, "document.getElementById('box')"],
  ] as const) {
    await ran("moves", `await page.evaluate(() => { document.body.innerHTML = ${JSON.stringify(html)} }); await page.waitForFunction(() => ${box}?.scrollHeight > 5000)`);
    await hush.key("space");
    await becomes(`Space in ${what}`, "moves", `const at = ${box}.scrollTop, rests = window.last === at; window.last = at; return at > 100 && rests`, moved => moved);
    await hush.key("home");
    await becomes(`Home in ${what}`, "moves", `return ${box}.scrollTop`, top => top === 0);
    // The arrows come before Space's scroll ends, and it still counts.
    await hush.key("space");
    for (let i = 0; i < 3; i++) await hush.key("down");
    await becomes(`Space and three quick arrows in ${what}`, "moves", `const at = ${box}.scrollTop, rests = window.last === at; window.last = at; return rests ? at : 0`, top => top > 500);
  }

  await ran("moves", `await page.evaluate(() => { document.body.innerHTML = "<div style='width:9000px;height:9px'></div>" })`);
  const swiped = async (who: string) => {
    const from = await inPage("moves", "return scrollX");
    await hush.swipe(...spot, -300);
    await becomes(`a swipe while ${who} has the page`, "moves", "return scrollX", x => x >= from + 100);
  };
  await swiped("Claude");
  await hush.click(...center(strip(await hush.state(), "moves").buttonFrame));
  await hush.waitFor("the page the user's", s => named(s, "moves")?.reason === "user");
  await swiped("the user");
  await hush.click(...center(strip(await hush.state(), "moves").buttonFrame));
  await hush.waitFor("the page Claude's", s => named(s, "moves")?.state === "running");
  await swiped("Claude again");
  expect((await mcp.tool("task_end", { task: "moves" })).text).toBe("ended moves");
  await backToTab();
});

test("the keyboard goes into Claude's page only when the user puts it there, and never to a question left on their own tab under it", async () => {
  await started("typed");
  await ran("typed", `await page.goto(${JSON.stringify(fixtures.url("/compose"))}); await page.locator("textarea").click(); await page.keyboard.type("Der");
    await page.keyboard.press("ArrowLeft"); await page.keyboard.type("a"); await page.evaluate(() => document.querySelector("button").focus())`);
  const { x, y, w, h } = named(await shown("typed"), "typed").card.frame;
  expect((await mcp.tool("task_end", { task: "typed" })).text).toBe("ended typed");
  const done = await hush.waitFor("the page Done", s => named(s, "typed")?.state === "done");
  // Send has the page's own focus, so a Space that reached the page would press it.
  expect(done.responder).toMatchObject({ class: "ClaudeShield", inPage: false });
  await hush.key("space");
  await hush.key("return");
  await hush.click(x + w / 2, y + h / 4);
  await hush.waitFor("the keyboard in the page", s => s.responder.inPage);
  await hush.key("x");
  const letter = "return document.querySelector('textarea').value";
  await becomes("the user's letter in the page", "typed", letter, value => value === "Dearx");
  expect(await inPage("typed", "return document.title")).toBe("Compose");
  // The page came here from the task's own window, and what Claude typed there can still be undone, one edit at a time.
  for (const left of ["Dear", "Der", ""]) {
    await hush.key("z", "cmd");
    await becomes(`"${left}" after Cmd+Z`, "typed", letter, value => value === left);
  }
  for (const left of ["Der", "Dear", "Dearx"]) {
    await hush.key("z", "cmd", "shift");
    await becomes(`"${left}" after Cmd+Shift+Z`, "typed", letter, value => value === left);
  }
  await backToTab();

  await hush.newTab(fixtures.url("/confirm?under"));
  await hush.waitFor("the tab's question", s => s.sheet !== null);
  await started("over");
  expect((await takenOver("over")).responder).toMatchObject({ inPage: true, inDialog: false });
  await hush.key("return");
  await hush.key("w", "cmd");
  const left = await hush.waitFor("the user's own tab", s => !s.tasks.some((t: any) => t.shownInCard));
  expect(left.sheet).toMatchObject({ kind: "confirm", message: "ok?" });
  await hush.waitFor("the question's keys", s => s.responder.class === "DialogPanel");
  await hush.key("escape");
  await hush.waitFor("the answer", s => s.page?.title === "confirm false");
  await hush.key("w", "cmd");
  expect((await mcp.tool("task_end", { task: "over" })).text).toBe("ended over");
  await hush.click(...center(rowOf(await hush.waitFor("the row Done", s => rowOf(s, "over")?.mark === "Done"), "over").frame));
  await hush.waitFor("the Done page", s => named(s, "over")?.shownInCard);
  await hush.key("w", "cmd");
  await hush.waitFor("the page closed", s => !named(s, "over"));
});

test("End Task in a row's menu ends the task, and task_start with a Done page's name closes that page and starts fresh", async () => {
  await started("menu");
  await hush.waitFor("Claude at rest", s => rowOf(s, "menu")?.working === false);
  await hush.menu(...center(rowOf(await hush.state(), "menu").frame), "End Task");
  await hush.waitFor("the task gone", s => !named(s, "menu") && !rowOf(s, "menu"));

  await started("again");
  await takenOver("again");
  await backToTab();
  expect((await mcp.tool("task_end", { task: "again" })).text).toBe("ended again");
  const done = await hush.waitFor("the row Done", s => rowOf(s, "again")?.mark === "Done");
  // Nobody can take over a finished task, so its menu only closes the page.
  const menu = await hush.menu(...center(rowOf(done, "again").frame), "Copy Link");
  expect(menu.items).toEqual(["Show Claude's page", "Copy Link", "Open in New Tab", "Close"]);
  const fresh = await mcp.tool("task_start", { name: "again", space: "general", allow: ["127.0.0.1"] });
  expect(fresh.text).toStartWith("task again in general, started");
  expect(fresh.text).not.toContain("/form");
  const s = await hush.waitFor("one page in its place", s => named(s, "again")?.state === "running" && s.counts.pages === done.counts.pages);
  expect(rowOf(s, "again").mark).toBeNull();
  expect((await mcp.tool("task_end", { task: "again" })).text).toBe("ended again");
  await hush.waitFor("the task gone", s => !named(s, "again"));
});
