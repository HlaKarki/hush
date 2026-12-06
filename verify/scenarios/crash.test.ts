import { afterAll, beforeAll, expect, test } from "bun:test";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center, row } from "../lib/sidebar";
import { served } from "../lib/speaker";

// S31 crashed pages: a tab whose renderer goes away shows a cover with Reload over its card, a hidden one reloads when
// it shows and its copy loads, a lent one ends its lend, and an agent page closes with a crashed event and page_crashed.
const fixtures = serveFixtures();
const host = new URL(fixtures.url("/hello")).hostname;
let hush: Hush;
let mcp: Mcp;

beforeAll(async () => {
  hush = await Hush.launch("crash", { args: ["--hush-url", fixtures.url("/hello")] });
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  await hush.waitFor("Hello", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  expect(await mcp.close()).toBe(0);
  expect(mcp.stderr).toBe("");
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const tab = (s: any, path: string) => open(s).find(t => t.url.endsWith(path));
const cover = { title: "This page crashed", line: `Reload to open ${host} again.` };

// Ends the tab's content process the way a crash does, since chrome://kill never reaches a hidden tab through the shell.
async function kill(path: string) {
  const target = tab(await hush.state(), path);
  if (!target) throw new Error(`no tab at ${path}`);
  await hush.call("debug.kill", { tab: target.id });
}

test("an agent page that crashes closes, and the execute returns page_crashed with a crashed event", async () => {
  expect((await mcp.tool("task_start", { name: "crasher", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const third = fixtures.url("/third");
  expect((await mcp.tool("execute", { task: "crasher", code: `await page.goto(${JSON.stringify(third)})` })).isError).toBe(false);
  const began = performance.now();
  const crashed = await mcp.tool("execute", { task: "crasher", code: `await page.goto("chrome://kill")` });
  // A crashed page reports no end for its load, so the execute ends at the page's close and never waits out goto's 25 s.
  expect(performance.now() - began).toBeLessThan(15_000);
  expect(crashed.isError).toBe(true);
  expect(crashed.text).toStartWith(`page_crashed: p1 at ${third} crashed, so Hush closed it. Open it again with context.newPage()`);
  expect(crashed.text).toEndWith(`events:\n  p1 at ${third} crashed, so Hush closed it`);
  expect(crashed.text).not.toContain("snapshot failed");
  await hush.waitFor("the page closed", s => s.tasks.find((t: any) => t.name === "crasher")?.pages.length === 0);

  const reopened = await mcp.tool("execute", {
    task: "crasher", code: `const fresh = await context.newPage(); await fresh.goto(${JSON.stringify(third)}); return fresh.url()`,
  });
  expect(reopened.isError).toBe(false);
  expect(reopened.text).toStartWith(`value: ${third}\npage p2: Third`);
  expect(reopened.text).not.toContain("p1 closed");
  expect((await mcp.tool("task_end", { task: "crasher" })).text).toBe("ended crasher");
  expect(hush.log()).toContain(`page crashed (crashed) at ${third}, its content process was killed`);
});

// Hush reports a WebKit chrome://kill before it ends the process, so only a kill from outside reaches WebKit's own report.
test("a task page whose content process a SIGKILL from outside ends closes, and the task hears it crashed at its URL", async () => {
  expect((await mcp.tool("task_start", { name: "sigkill", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const third = fixtures.url("/third?sigkill");
  expect((await mcp.tool("execute", { task: "sigkill", code: `await page.goto(${JSON.stringify(third)})` })).isError).toBe(false);
  const s = await hush.state();
  const pid = s.pages.find((p: any) => p.url === third)?.process;
  // The kill ends every page its process runs, so this process must run the task's page alone.
  expect(s.pages.filter((p: any) => p.process === pid).map((p: any) => p.url)).toEqual([third]);
  expect(served(hush.pid)).toContain(pid);
  process.kill(pid, "SIGKILL");
  await hush.waitFor("the page closed", s => s.tasks.find((t: any) => t.name === "sigkill")?.pages.length === 0);
  expect((await mcp.tool("events", { task: "sigkill" })).text).toBe(`events:\n  p1 at ${third} crashed, so Hush closed it`);
  expect(hush.log()).toContain(`page crashed (crashed) at ${third}, WebKit's content process ended, reason 3: it crashed`);
  expect((await mcp.tool("task_end", { task: "sigkill" })).text).toBe("ended sigkill");
});

// WebKit kills a content process for its memory only past 4 GB here, so the test hands WebKit's report the reason itself.
test("WebKit's memory end reads out of memory in the task's event and on the cover, and its crash still reads crashed", async () => {
  expect((await mcp.tool("task_start", { name: "oom", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const third = fixtures.url("/third?oom");
  expect((await mcp.tool("execute", { task: "oom", code: `await page.goto(${JSON.stringify(third)})` })).isError).toBe(false);
  await hush.call("debug.processEnd", { task: "oom", reason: 0 });
  await hush.waitFor("the page closed", s => s.tasks.find((t: any) => t.name === "oom")?.pages.length === 0);
  expect((await mcp.tool("events", { task: "oom" })).text).toBe(`events:\n  p1 at ${third} ran out of memory, so Hush closed it`);
  expect(hush.log()).toContain(`page crashed (out_of_memory) at ${third}, WebKit's content process ended, reason 0: it went over its memory limit`);
  expect((await mcp.tool("task_end", { task: "oom" })).text).toBe("ended oom");

  const shown = tab(await hush.state(), "/hello");
  for (const [reason, title] of [[0, "This page ran out of memory"], [3, "This page crashed"]] as const) {
    await hush.call("debug.processEnd", { tab: shown.id, reason });
    const ended = await hush.waitFor(`the cover for reason ${reason}`, s => tab(s, "/hello")?.life === "crashed" && s.crash);
    expect(ended.crash).toMatchObject({ title, line: cover.line });
    await hush.click(...center(ended.crash.reload));
    await hush.waitFor("Hello again", s => tab(s, "/hello")?.life === "alive" && s.crash === null && !s.page.loading);
  }
});

test("the shown tab's crash covers the card, and Reload brings the page back", async () => {
  await hush.open("chrome://kill");
  const crashed = await hush.waitFor("the cover", s => tab(s, "/hello")?.life === "crashed" && s.crash);
  expect(crashed.crash).toMatchObject(cover);
  expect(crashed.page.title).toBe("Hello");
  expect(crashed.crash.frame).toEqual(crashed.sidebar.card);
  await hush.capture("crashed");

  await hush.click(...center(crashed.crash.reload));
  // The state can read not loading before the reload's load starts, so the wait is for the page's own title.
  await hush.waitFor("Hello again", s => tab(s, "/hello")?.life === "alive" && s.crash === null && !s.page.loading && s.page.title === "Hello");
  await hush.capture("reloaded");
});

test("a Cmd+L to a missing file from a crashed tab drops the cover for the failure page, and Cmd+R keeps its address", async () => {
  await hush.open("chrome://kill");
  await hush.waitFor("the cover", s => tab(s, "/hello")?.life === "crashed" && s.crash);
  const missing = `file://${hush.dir}/missing.html`;
  const fails = () => hush.log().split("navigation failed").length - 1;
  const before = fails();
  await hush.open(missing);
  const failed = await hush.waitFor("the failure page", s => s.crash === null && s.page?.url === missing && !s.page.loading && fails() === before + 1);
  expect(failed.page.title).toBe(missing);
  expect(open(failed).find(t => t.id === failed.tabs.general.active).life).toBe("alive");
  await hush.capture("missing file");

  await hush.key("r", "cmd");
  const again = await hush.waitFor("a second failure", s => fails() === before + 2 && !s.page.loading);
  expect(again.crash).toBeNull();
  expect(again.page.url).toBe(missing);
  await hush.open(fixtures.url("/hello"));
  await hush.waitFor("Hello again", s => s.page?.title === "Hello" && !s.page.loading);
});

test("a new tab that crashes before its first commit shows its own address, and Reload opens it again", async () => {
  const crashes = () => hush.log().split("page crashed").length - 1;
  await hush.newTab("chrome://kill");
  // The bar opens the text as typed, with no slash after the host.
  const killed = "chrome://kill";
  const crashed = await hush.waitFor("the cover", s => s.crash && tab(s, killed)?.life === "crashed");
  expect(crashed.page.url).toBeNull();
  expect(crashed.address).toBe("chrome://kill/");

  const before = crashes();
  await hush.click(...center(crashed.crash.reload));
  await hush.waitFor("a second crash", () => crashes() === before + 1);
  await hush.key("w", "cmd");
  await hush.waitFor("Hello again", s => open(s).length === 1 && s.page?.title === "Hello");
});

test("a hidden tab that crashes shows no cover, and showing it reloads it in place", async () => {
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("Second", s => s.page?.title === "Second" && !s.page.loading);
  await kill("/hello");
  const hidden = await hush.waitFor("the hidden crash", s => tab(s, "/hello")?.life === "crashed");
  expect(hidden.crash).toBeNull();
  expect(hidden.page.title).toBe("Second");

  const requests = fixtures.cacheControl("/hello").length;
  await hush.menu(...center(row(hidden, tab(hidden, "/hello").id).frame), "Duplicate Tab");
  // WebKit's copy of a crashed page is a new view that takes the source's entry from its cache, so the copy's own commit shows it loaded.
  const loaded = (s: any) => s.pages.find((p: any) => p.tab === s.tabs.general.active)?.commits >= 1 && fixtures.cacheControl("/hello").length === requests;
  const copied = await hush.waitFor("the copy loaded", s => loaded(s) && open(s).length === 3 && s.page?.title === "Hello" && !s.page.loading);
  expect(tab(copied, "/hello").life).toBe("crashed");
  await hush.click(...center(row(copied, tab(copied, "/second").id).frame));
  await hush.waitFor("Second again", s => s.page?.title === "Second");
  await hush.menu(...center(row(copied, copied.tabs.general.active).frame), "Close Tab");
  await hush.waitFor("the copy closed", s => open(s).length === 2);

  await hush.click(...center(row(hidden, tab(hidden, "/hello").id).frame));
  const shown = await hush.waitFor("Hello reloaded", s => s.page?.title === "Hello" && tab(s, "/hello").life === "alive" && !s.page.loading);
  expect(shown.crash).toBeNull();
  expect(open(shown).length).toBe(2);
});

test("a lent tab's crash ends the lend, and Cmd+R brings the page back", async () => {
  await hush.key("l", "cmd", "shift");
  await hush.waitFor("the lend", s => s.lends.length === 1);
  await kill("/hello");
  const ended = await hush.waitFor("the lend to end", s => s.lends.length === 0 && s.crash);
  expect(ended.toast).toMatchObject({ shown: true, text: "Stopped lending lent-1: the page crashed", action: null, button: null });
  expect(tab(ended, "/hello").lent).toBeNull();
  expect(ended.crash).toMatchObject(cover);

  await hush.key("r", "cmd");
  await hush.waitFor("Hello again", s => tab(s, "/hello")?.life === "alive" && s.crash === null && !s.page.loading);
});

// A link's tab runs in its opener's content process on WebKit, so killing either would crash both.
test("a kill refuses while the tab's content process also runs another tab", async () => {
  await hush.open(fixtures.url("/popup"));
  const shown = (await hush.waitFor("Popup", s => s.page?.title === "Popup" && !s.page.loading)).tabs.general.active;
  await (await hush.waitForPage("the popup", p => p.url() === fixtures.url("/popup"))).click("#open");
  const linked = await hush.waitFor("the link's tab", s => s.page?.title === "Second" && open(s).some(t => t.opener === shown));
  const refused = await hush.call("debug.kill", { tab: shown }).then(() => null, (e: any) => e);
  expect(refused?.code).toBe("shared_process");
  expect(refused.reason).toMatch(new RegExp(`^tab ${shown}'s content process \\d+ also runs tab ${open(linked).find(t => t.opener === shown).id}$`));
  expect(tab(await hush.state(), "/popup").life).toBe("alive");
});

// A Peek's page belongs to no Space until it grows into a tab, and one a window.open made keeps its opener and so the pinned tab's process.
test("a kill refuses while the tab's content process also runs its Peek", async () => {
  await hush.newTab(fixtures.url("/peek"));
  await hush.waitFor("Peek", s => s.page?.title === "Peek" && !s.page.loading);
  await hush.key("d", "cmd", "shift");
  const pinned = (await hush.waitFor("the tab pinned", s => s.tabs.general.pinned.some((t: any) => t.url === fixtures.url("/peek"))))
    .tabs.general.active;
  const card = (await hush.state()).sidebar.card;
  // The fixture stacks its links in fifths, and the third is its window.open button to localhost.
  await hush.click(card.x + card.w / 2, card.y + card.h * 0.5);
  const peeked = await hush.waitFor("the Peek", s => s.peek?.title === "Third" && !s.peek.loading);
  expect(peeked.peek.tab).toBe(pinned);
  const refused = await hush.call("debug.kill", { tab: pinned }).then(() => null, (e: any) => e);
  expect(refused?.code).toBe("shared_process");
  expect(refused.reason).toMatch(new RegExp(`^tab ${pinned}'s content process \\d+ also runs a page at localhost$`));
  const after = await hush.state();
  expect(after.peek?.title).toBe("Third");
  expect(after.tabs.general.pinned.find((t: any) => t.id === pinned).life).toBe("alive");
  await hush.key("w", "cmd");
  await hush.waitFor("the Peek closed", s => s.peek === null);
});
