import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { constants, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { cover, drawn, occlusionArgs, settled } from "../lib/frames";
import { Mcp } from "../lib/mcp";
import { ControlClient } from "../../agent/src/control";
import { pageScripts } from "../../agent/src/webkit/injected";
import { markerScripts } from "../lib/marker";
import { networkCheck, networkSeen } from "../lib/network";
import { center } from "../lib/sidebar";

// S4 one agent step, with the task claim and the allow list: hush-agent drives a task's pages over MCP, every result
// carries proof, and the user's tabs never notice. An alert on the user's tab stays up unless
// something answers it. The fixtures serve 127.0.0.1, so localhost is the same server on a host the task may not visit.
const fixtures = serveFixtures();
let hush: Hush;
let mcp: Mcp;

const away = (path: string) => fixtures.url(path).replace("127.0.0.1", "localhost");
const refOf = (text: string, line: RegExp) => text.match(new RegExp(`${line.source}.*?\\[ref=(\\w+)\\]`))?.[1];
// WebKit's page has no title while its alert holds the load, so it shows its address the way Chromium titles a page with none.
const alertTitle = fixtures.url("/alert").replace("http://", "");
const userTab = async () => {
  const state = await hush.state();
  return { sheet: state.sheet !== null, title: state.page.title };
};

beforeAll(async () => {
  hush = await Hush.launch("agent", { cdp: false, args: [...occlusionArgs, "--hush-unclaimed-after", "1", "--hush-dialog-timeout", "3", "--hush-awake-for", "2", "--hush-nap-after", "2",
    "--host-resolver-rules=MAP wrap.test 127.0.0.1, MAP pay.test 127.0.0.1"] });
  await cover(hush, false);
  await hush.open(fixtures.url("/alert"));
  await hush.waitFor("the user's alert", s => s.sheet !== null, 5000);
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  // A task's pages get only the scripts its own connection sent, so the tasks the harness starts need these to be set up as an agent's.
  await hush.call("wk.prepare", pageScripts());
});

afterAll(async () => {
  fixtures.stop();
  mcp?.kill();
  if (hush?.alive()) await hush.quit();
});

test("hush-agent lists its tools and starts a task with its first page", async () => {
  // An older hush-agent drives pages through Hush's own verbs only when hello names no cdp.sock, so hello must name none.
  expect(hush.control.hello.cdp).toBe(null);
  const { tools } = await mcp.request("tools/list");
  expect(tools.map((t: any) => t.name)).toEqual(
    ["spaces_list", "tabs_list", "history_search", "space_create", "space_update", "space_delete", "sidebar_add",
     "sidebar_update", "sidebar_remove", "task_start", "task_list", "task_end", "execute", "dialog", "handoff", "approve", "snapshot", "screenshot", "events"]);

  const started = await mcp.tool("task_start", { name: "form", space: "general", allow: ["127.0.0.1"] });
  expect(started.isError).toBe(false);
  expect(started.text).toStartWith("task form in general, started\npages:\n  p1 about:blank (current)\npage p1:");
});

test("task_start's url loads before its snapshot, and a block, a failed load and a dialog read as they do from execute", async () => {
  const start = (url: string) => mcp.tool("task_start", { name: "opens", space: "general", allow: ["127.0.0.1"], url });
  const at = (how: string, url: string, title: string) => `task opens in general, ${how}\npages:\n  p1 ${url} (current)\npage p1: ${title}\nurl: ${url}\n`;
  const third = fixtures.url("/third");
  try {
    const fresh = await start(fixtures.url("/form"));
    expect(fresh.text).toStartWith(`${at("started", fixtures.url("/form"), "Form")}snapshot:\n`);
    expect(fresh.isError).toBe(false);
    const again = await start(third);
    expect(again.text).toStartWith(`${at("resumed", third, "Third")}snapshot:\n`);
    expect(again.isError).toBe(false);

    const blocked = await start(away("/second"));
    expect(blocked.text).toStartWith(`blocked_origin: ${away("/second")} isn't on task opens's allow list (127.0.0.1), so Hush stopped the navigation\n${at("resumed", third, "Third")}`);
    expect(blocked.isError).toBe(true);
    for (const [url, says] of [["http://127.0.0.1:1/", "code_failed: page.goto: "], ["http://", "code_failed: TypeError: "]] as const) {
      const failed = await start(url);
      expect(failed.text).toStartWith(says);
      expect(failed.text).toContain("\ntask opens in general, resumed\n");
      expect(failed.text).not.toMatch(/^\s*at /m);
      expect(failed.isError).toBe(true);
    }

    const asked = await start(fixtures.url("/alert"));
    expect(asked.text).toStartWith("paused: a dialog is open, so answer it with the dialog tool, which returns this code's result\ntask opens in general, resumed\n");
    expect((await mcp.tool("dialog", { task: "opens", accept: true })).text).toStartWith("page p1: after alert\n");

    expect((await mcp.tool("handoff", { task: "opens", message: "Sign in.", wait_s: 1 })).text).toStartWith("handoff_pending: ");
    const held = await start(third);
    expect(held.text).toContain(`\npaused: the task waits on the user's handoff, so call handoff with the same message to wait for the answer\nnote: ${third} wasn't loaded`);
    expect(held.text).toContain("\npage p1: after alert\n");
  } finally {
    await mcp.tool("task_end", { task: "opens" });
  }
});

test("execute returns the value with the page, URL and full snapshot after a navigation", async () => {
  const result = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))}); return 42` });
  expect(result.isError).toBe(false);
  expect(result.text).toStartWith(`value: 42\npage p1: Form\nurl: ${fixtures.url("/form")}\nsnapshot:\n`);
  expect(result.text).toContain(`heading "Sign in" [level=1]`);
});

test("a long page's snapshot is cut at 40,000 characters, and at 4,000 when the code returns a value", async () => {
  const bare = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/long"))})` });
  expect(bare.text).toMatch(/\n\[39\d{3} of \d+ characters shown/);
  await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` });
  const valued = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/long"))}); return 7` });
  expect(valued.text).toStartWith(`value: 7\npage p1: Long\n`);
  expect(valued.text).toMatch(/\n\[39\d\d of \d+ characters shown/);
  expect(valued.text.length).toBeLessThan(4400);
  await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` });
});

test("an agent's call keeps macOS from napping Hush until the agent rests, and a harness read holds nothing", async () => {
  const before = (await hush.waitFor("a nap allowed", s => !s.nap.held, 8000)).nap.holds;
  expect((await mcp.tool("spaces_list", {})).isError).toBe(false);
  // Under load the hold can end before a read sees it, so the count shows that it began.
  await hush.waitFor("a hold that began and ended", s => s.nap.holds > before && !s.nap.held, 8000);
});

// A hidden page runs its timers late and draws no animation frame, so an acting call keeps the task's pages visible for a while.
test("an acting call wakes the task's pages, so their timers run on time and they draw, they go hidden again after, and a started or opened page takes the same lease", async () => {
  const timers = `return await page.evaluate(async () => { const out = []; for (let i = 0; i < 6; i++) { const t = performance.now(); await new Promise(r => setTimeout(r, 50)); out.push(performance.now() - t); } return Math.round(out.sort((a, b) => a - b)[3]); })`;
  // Under load a 2 s lease can end before the reads that expect it, so the calls those reads follow take a lease that can't.
  await hush.call("debug.awakeFor", { seconds: 60 });
  // One failed expect would run the rest of the file under a 60 s lease, so the 2 s lease comes back whatever happens.
  try {
    const result = await mcp.tool("execute", { task: "form", code: timers });
    expect(result.isError).toBe(false);
    expect(Number(result.text.split("\n")[0]!.slice("value: ".length))).toBeLessThan(120);
    const leasing = (await hush.state()).tasks[0];
    expect(leasing.pages.map((p: any) => p.visibility)).toEqual(["visible"]);
    // WebKit draws only in a window that answers it is ordered in, so only its lease makes the hidden panel claim that.
    expect(leasing.claims).toBe(true);
    const form = { page: (await hush.state()).pages.find((p: any) => p.tab === null && p.url.endsWith("/form")).id as number };
    const leased = await drawn(hush, form);
    expect(leased.visibility).toBe("visible");
    expect(leased.frames).toBeGreaterThan(5);
    // A new acting call's lease takes the long one's place, so the page goes hidden once its 2 s run out.
    await hush.call("debug.awakeFor", { seconds: 2 });
    expect((await mcp.tool("execute", { task: "form", code: "return 1" })).isError).toBe(false);
    const rested = await hush.waitFor("the page hidden after the lease", s => s.tasks[0].pages.every((p: any) => p.visibility === "hidden"), 6000);
    expect(rested.tasks[0].claims).toBe(false);
    await settled(hush, form, "hidden");
    expect(await drawn(hush, form)).toEqual({ frames: 0, visibility: "hidden" });

    // A lazy list stops loading in a hidden page and no error says so, so a call that outlasts the lease keeps the pages visible.
    const long = await mcp.tool("execute", { task: "form", code: "return await page.evaluate(async () => { await new Promise(r => setTimeout(r, 4500)); return document.visibilityState; })" });
    expect(long.text).toStartWith("value: visible\n");
    await hush.waitFor("the page hidden once the long call's lease ran out", s => s.tasks[0].pages.every((p: any) => p.visibility === "hidden"), 6000);

    // Without a lease a new page's first commit hides it at once, so its renderer stays at background priority while hush-agent attaches.
    const born = (s: any) => s.tasks.find((t: any) => t.name === "born")?.pages ?? [];
    await hush.call("task.start", { name: "born", space: "general", allow: ["127.0.0.1"] });
    // The blank page commits within a few ms, so half a second later only a lease still holds it visible.
    await Bun.sleep(500);
    expect(born(await hush.state()).map((p: any) => p.visibility)).toEqual(["visible"]);
    await hush.waitFor("the started page hidden after its lease", s => born(s).every((p: any) => p.visibility === "hidden"), 6000);
    await hush.call("task.open", { name: "born", url: fixtures.url("/form") });
    const opened = await hush.waitFor("the opened page loaded", s => born(s).length === 2 && born(s)[1].title === "Form", 5000);
    expect(born(opened).map((p: any) => p.visibility)).toEqual(["visible", "visible"]);
    await hush.waitFor("both pages hidden after the lease", s => born(s).every((p: any) => p.visibility === "hidden"), 6000);
    // A lease keeps only driven pages drawing, so the last page's close ends the claim long before this lease runs out.
    const claims = (s: any) => s.tasks.find((t: any) => t.name === "born").claims;
    await hush.call("debug.awakeFor", { seconds: 60 });
    await hush.call("task.act", { name: "born" });
    expect(claims(await hush.state())).toBe(true);
    for (const page of (await hush.call("task.pages", { name: "born" })).targetIDs) await hush.call("wk.close", { name: "born", page });
    expect(claims(await hush.waitFor("the started task's pages closed", s => born(s).length === 0))).toBe(false);
    await hush.call("task.end", { name: "born" });
  } finally {
    await hush.call("debug.awakeFor", { seconds: 2 });
  }
});

// WebKit stops drawing the user's pages in a covered window, and AppKit calls a task's offscreen panel covered, so a task page
// keeps its check off and draws while the user peeks at it.
test("a task page draws nothing in its hidden window once its lease ends, and keeps drawing in the card, which AppKit calls covered", async () => {
  const task = (s: any) => s.tasks.find((t: any) => t.name === "drawn");
  expect((await mcp.tool("task_start", { name: "drawn", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await mcp.tool("execute", { task: "drawn", code: `await page.goto(${JSON.stringify(fixtures.url("/second"))})` })).isError).toBe(false);
  const page = { page: (await hush.state()).pages.find((p: any) => p.tab === null && p.url.endsWith("/second")).id as number };
  await hush.waitFor("the lease's end", s => task(s).pages.every((p: any) => p.visibility === "hidden"), 6000);
  await settled(hush, page, "hidden");
  expect(await drawn(hush, page)).toEqual({ frames: 0, visibility: "hidden" });
  await hush.key("e", "cmd");
  await hush.waitFor("the task's row", s => s.answerCard.open && s.tasks.some((t: any) => t.name === "drawn"));
  await hush.click(...center((await hush.chatRow("drawn")).frame));
  await hush.waitFor("the card", s => task(s)?.shownInCard && task(s).pages.some((p: any) => p.shown && p.visibility === "visible"));
  const peeked = await drawn(hush, page);
  expect(peeked.visibility).toBe("visible");
  expect(peeked.frames).toBeGreaterThan(5);
  // An acting call during the card leaves no lease claim on the hidden panel, so the panel's claim has to stay off there.
  expect((await mcp.tool("execute", { task: "drawn", code: "return 1" })).isError).toBe(false);
  expect(task(await hush.state()).claims).toBe(false);
  // Leaving gives the agent's next read a lease, so the hidden page must still draw through it.
  await hush.call("debug.awakeFor", { seconds: 60 });
  await hush.panel("drawn").key("w", "cmd");
  const left = await hush.waitFor("the card's end", s => !task(s)?.shownInCard);
  expect(task(left).claims).toBe(true);
  const kept = await drawn(hush, page);
  expect(kept.visibility).toBe("visible");
  expect(kept.frames).toBeGreaterThan(5);
  await hush.call("debug.awakeFor", { seconds: 2 });
  await hush.key("e", "cmd");
  await hush.waitFor("the Ask Claude panel closed", s => !s.answerCard.open);
  expect((await mcp.tool("task_end", { task: "drawn" })).isError).toBe(false);
});

// WebKit draws about:blank white, so Hush keeps the page view clear there and the card's own blank shows, [23,23,23] in a dark window.
test("a task page in the card on about:blank draws white in a light window and the card's dark blank in a dark one", async () => {
  const task = (s: any) => s.tasks.find((t: any) => t.name === "blank");
  await hush.call("debug.appearance", { name: "light" });
  expect((await mcp.tool("task_start", { name: "blank", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  await hush.key("e", "cmd");
  await hush.waitFor("the task's row", s => s.answerCard.open && s.tasks.some((t: any) => t.name === "blank"));
  await hush.click(...center((await hush.chatRow("blank")).frame));
  const state = await hush.waitFor("the card on about:blank", s => task(s)?.shownInCard &&
    task(s).pages.some((p: any) => p.shown && p.url === "about:blank" && p.visibility === "visible"));
  const t = task(state);
  const middle = async (name: string) => {
    await hush.call("debug.appearance", { name });
    const shot = await hush.panel("blank").capture(`blank page ${name}`);
    const k = readFileSync(shot).readUInt32BE(16) / state.window.frame.w;
    const x = String(Math.round((t.card.frame.x + t.card.frame.w / 2) * k));
    return macprobe("row", shot, String(Math.round((t.card.frame.y + t.card.frame.h / 2) * k)), x, x).rgbs[0];
  };
  const light = await middle("light"), dark = await middle("dark");
  await hush.panel("blank").key("w", "cmd");
  await hush.waitFor("the card's end", s => !task(s)?.shownInCard);
  await hush.key("e", "cmd");
  await hush.waitFor("the Ask Claude panel closed", s => !s.answerCard.open);
  await hush.call("debug.appearance", process.env.HUSH_APPEARANCE ? { name: process.env.HUSH_APPEARANCE } : {});
  expect((await mcp.tool("task_end", { task: "blank" })).isError).toBe(false);
  expect([light, dark]).toEqual([[255, 255, 255], [23, 23, 23]]);
});

test("hush-agent listens on no TCP port", async () => {
  const listening = Bun.spawnSync(["lsof", "-a", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fn", "-p", String(mcp.pid)]).stdout.toString();
  const ports = [...listening.matchAll(/^n127\.0\.0\.1:(\d+)$/gm)].map(m => m[1]);
  expect(ports).toEqual([]);
});

test("a ref fill and a ref click each come back as only the snapshot lines that changed", async () => {
  const full = (await mcp.tool("snapshot", { task: "form" })).text;
  const email = refOf(full, /textbox "Email"/);
  const send = refOf(full, /button "Send"/);
  expect(email && send).toBeTruthy();

  const filled = await mcp.tool("execute", { task: "form", code: `await ref("${email}").fill("sam@example.edu")` });
  expect(filled.text).toContain("snapshot changes:");
  expect(filled.text).toMatch(new RegExp(`\\+ +- textbox "Email" .*\\[ref=${email}\\]: sam@example\\.edu`));
  expect(filled.text).not.toContain("Sign in");

  const clicked = await mcp.tool("execute", { task: "form", code: `await ref("${send}").click()` });
  expect(clicked.text).toContain("sent sam@example.edu");
  // A step's proof leaves out what it already showed, and a call for the snapshot alone gets the whole tree each time.
  for (let i = 0; i < 2; i++) expect((await mcp.tool("snapshot", { task: "form" })).text).toMatch(/^page p1\nsnapshot:\n[^]*textbox "Email"[^]*button "Send"/);
});

// Every button on this site tells the top page it was clicked, so a click that lands on the wrong one shows.
const button = (label: string) => `<button onclick="top.clicked.push(this.textContent)">${label}</button>`;
async function onSite(pages: Record<string, () => string>, test: (url: string) => Promise<void>) {
  const site = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: req => new Response(`<!doctype html><script>if (top === window) window.clicked = []</script>${pages[new URL(req.url).pathname]?.() ?? ""}`,
    { headers: { "content-type": "text/html" } }) });
  try {
    expect((await mcp.tool("task_start", { name: "refs", space: "general", allow: ["127.0.0.1"], url: site.url.href })).isError).toBe(false);
    await test(site.url.href);
  } finally {
    await mcp.tool("task_end", { task: "refs" });
    site.stop(true);
  }
}
const inRefs = async (code: string) => {
  const ran = await mcp.tool("execute", { task: "refs", code: `const refOf = async line => (await snapshot()).match(new RegExp(line + ".*?\\\\[ref=(\\\\w+)\\\\]"))[1];
    const press = (locator, ref) => locator.click({ timeout: 2000 }).then(() => "clicked", error => error.message.replace(ref, "REF"));
    const clicked = () => page.evaluate(() => clicked);
    ${code}` });
  expect(ran.isError, ran.text).toBe(false);
  return JSON.parse(ran.text.split("\n")[0]!.slice("value: ".length));
};
// A click that waited names its timeout in front of the same words, so these match the whole text.
const oldRef = expect.stringMatching(/^locator\.click: (Error: )?the ref REF isn't from a current snapshot of this page, so take a new snapshot$/);
const leftPage = expect.stringMatching(/^locator\.click: (Error: )?the element with the ref REF left the page, so take a new snapshot$/);

test.each([
  ["a page that loaded again", "/", "await page.reload()"],
  ["a page that loaded another address", "/", `await page.goto(new URL("/other", page.url()).href)`],
  ["a frame that loaded again", "/framed", `await page.evaluate(() => new Promise(done => { const frame = document.querySelector("iframe"); frame.onload = () => done(); frame.contentWindow.location.reload(); }))`],
  ["a frame whose element moved in the page", "/framed", `await page.evaluate(() => new Promise(done => { const frame = document.querySelector("iframe"); frame.onload = () => done(); document.body.prepend(frame); }))`],
])("a ref from before fails at once and clicks nothing in %s", async (_, path, change) => {
  let label = "Keep";
  const page = () => button(label);
  await onSite({ "/": page, "/other": page, "/frame": page, "/framed": () => `<iframe src="/frame"></iframe>` }, async url => {
    const [ref] = await inRefs(`await page.goto(${JSON.stringify(new URL(path, url).href)}); return [await refOf('button "Keep"')]`);
    label = "Delete all";
    expect(await inRefs(`${change}; const said = await press(ref("${ref}"), "${ref}"); return [said, await clicked()]`)).toEqual([oldRef, []]);
  });
});

// WebKit goes on running scripts in a frame that was clicked in after its iframe left, and in no other.
test.each([["was clicked in", leftPage], ["was only read", oldRef]])("a ref in a frame that left fails a click at once, isn't visible and runs no code, when the frame %s", async (how, said) => {
  await onSite({ "/": () => `<title>Framed</title><iframe src="/frame"></iframe>`, "/frame": () => button("Keep") }, async () => {
    const got = await inRefs(`${how === "was clicked in" ? `await page.frameLocator("iframe").locator("button").click();` : ""} const keep = await refOf('button "Keep"'), before = (await clicked()).length;
      await page.evaluate(() => document.querySelector("iframe").remove());
      const said = await press(ref(keep), keep), visible = await ref(keep).isVisible();
      const ran = await ref(keep).evaluateAll(() => { document.title = "ran"; }).then(() => "ran", error => error.message);
      return { said, visible, ran, title: await page.title(), clicks: (await clicked()).length - before }`);
    expect(got).toEqual({ said, visible: false, ran: expect.stringContaining("the element of this ref left the page, so take a new snapshot"), title: "Framed", clicks: 0 });
  });
});

test("after a step back a ref from before works in a new snapshot, and one of the page in between fails", async () => {
  await onSite({ "/": () => button("Keep"), "/between": () => button("Between") }, async () => {
    expect(await inRefs(`const keep = await refOf('button "Keep"'); await page.goto(new URL("/between", page.url()).href); const between = await refOf('button "Between"');
      await page.goBack(); await snapshot();
      return [await press(ref(between), between), await press(ref(keep), keep), await clicked()]`)).toEqual([oldRef, "clicked", ["Keep"]]);
  });
});

test("a ref of a button the page moved into its own iframe fails, and the button in its old place gets no click", async () => {
  await onSite({ "/": () => `${button("Keep")}<iframe src="/frame"></iframe>`, "/frame": () => "" }, async () => {
    expect(await inRefs(`const keep = await refOf('button "Keep"');
      await page.evaluate(() => { const keep = document.querySelector("button"), other = keep.cloneNode(); other.textContent = "Delete all"; keep.replaceWith(other); frames[0].document.body.append(keep); });
      return [await press(ref(keep), keep), await clicked()]`)).toEqual([leftPage, []]);
  });
});

test("a ref still lands after a locator.ariaSnapshot(), and an old one inside another selector fails at once", async () => {
  await onSite({ "/": () => `<main>${button("Keep")}</main>` }, async () => {
    expect(await inRefs(`const keep = await refOf('button "Keep"'); await page.locator("main").ariaSnapshot();
      const landed = [await press(ref(keep), keep), await clicked()];
      await page.reload();
      return [...landed, await press(page.locator("main").locator("aria-ref=" + keep), keep), await clicked()]`)).toEqual(["clicked", ["Keep"], oldRef, []]);
  });
});

test("a frameLocator takes the ref of an iframe inside a frame", async () => {
  await onSite({ "/": () => `<iframe src="/outer"></iframe>`, "/outer": () => `<iframe src="/inner" title="Inner"></iframe>`, "/inner": () => button("Keep") }, async () => {
    expect(await inRefs(`const lines = (await snapshot()).split("\\n").filter(line => /- iframe/.test(line)), inner = /\\[ref=(\\w+)\\]/.exec(lines[1])[1];
      const keep = page.frameLocator("aria-ref=" + inner).locator("button"); return [lines.length, await keep.isVisible(), await keep.textContent()]`)).toEqual([2, true, "Keep"]);
  });
});

test("a goto a site's own redirect cancels ends on the page that replaced it, and one nothing replaces fails", async () => {
  expect((await mcp.tool("task_start", { name: "hop", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const go = (path: string) => mcp.tool("execute", { task: "hop", code: `await page.goto(${JSON.stringify(fixtures.url(path))}); return await page.title()` });
  try {
    expect((await go("/hop")).text).toStartWith("value: Second\n");

    // The page the goto leaves goes elsewhere on its own, which cancels the goto's load before it commits.
    await go("/hop-late");
    const replaced = await go("/stalls");
    expect(replaced.text).toStartWith("value: Second\n");
    expect(replaced.isError).toBe(false);

    for (const stops of ["/hop?stop", `/hop?${encodeURI(fixtures.url("/hop?stop"))}`]) {
      const began = performance.now();
      const stopped = await go(stops);
      expect(stopped.isError).toBe(true);
      expect(stopped.text).toStartWith("code_failed: page.goto: ");
      expect(performance.now() - began).toBeLessThan(5000);
    }

    expect((await go(`/hop?${encodeURI(fixtures.url("/second").replace("127.0.0.1", "localhost"))}`)).text).toStartWith("blocked_origin: ");
  } finally {
    await hush.call("task.end", { name: "hop" });
  }
});

// Stall's document is there at once while its load never ends.
test("a wait for domcontentloaded ends once the document is parsed, and a block, a redirect, a failure, a dialog and the limit end it as they end a full load", async () => {
  expect((await mcp.tool("task_start", { name: "parsed", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const run = (code: string) => mcp.tool("execute", { task: "parsed", code });
  const go = (url: string, more = "") => run(`await page.goto(${JSON.stringify(url)}, { waitUntil: "domcontentloaded"${more} }); return await page.title()`);
  try {
    const waits = await run(`const parsed = { waitUntil: "domcontentloaded" }, seen = [];
      const at = async () => seen.push(await page.evaluate(() => [document.title, document.readyState, performance.getEntriesByType("navigation")[0].domContentLoadedEventEnd > 0].join(" ")));
      await page.goto(${JSON.stringify(fixtures.url("/stall"))}, parsed); await at();
      await page.waitForLoadState("domcontentloaded"); await page.waitForURL("**/stall", parsed); await at();
      await Promise.all([page.waitForEvent("domcontentloaded"), page.reload(parsed)]); await at();
      await page.goto(${JSON.stringify(fixtures.url("/third"))}); await page.goBack(parsed); seen.push(await page.title());
      await page.goForward(parsed); seen.push(await page.title());
      await page.goto(${JSON.stringify(fixtures.url("/second"))}); await page.goBack(); await at();
      await page.evaluate(() => history.pushState(null, "", "#pushed")); await page.waitForURL("**/third#pushed"); await page.goBack(); return [...seen, page.url()]`);
    expect(waits.text).toStartWith(`value: ${JSON.stringify([...Array(3).fill("Stalled interactive true"), "Stalled", "Third", "Third complete true", fixtures.url("/third")])}\n`);

    // The address moves when the load starts, so the held answer leaves the old page under the new address until the script asks for its release.
    const asked = fixtures.held();
    fixtures.holdPage("/second");
    const moved = run(`await page.evaluate(() => { location.href = "/second" });
      while (!page.url().endsWith("/second")) await page.waitForTimeout(10);
      const ends = [], waits = ["commit", "domcontentloaded"].map(async waitUntil => { await page.waitForURL("**/second", { waitUntil }); ends.push(waitUntil + " " + await page.title()); });
      for (let reads = 0; reads < 4; reads++) await page.title();
      const early = [...ends]; await Promise.all([fetch(${JSON.stringify(fixtures.url("/held"))}), ...waits]); return { early, ends: ends.sort() }`);
    await hush.waitFor("the script's ask for the page", () => fixtures.held() > asked);
    fixtures.releasePages();
    fixtures.release();
    expect((await moved).text).toStartWith(`value: ${JSON.stringify({ early: [], ends: ["commit Second", "domcontentloaded Second"] })}\n`);

    expect((await go(fixtures.url("/only-frames-held"), ", timeout: 600")).text).toStartWith("code_failed: TimeoutError: page.goto: Timeout 600ms exceeded.");
    expect((await run(`for (const url of ${JSON.stringify([fixtures.url("/hop-late"), fixtures.url("/stalls")])}) await page.goto(url, { waitUntil: "domcontentloaded" }); return await page.title()`)).text).toStartWith("value: Second\n");
    expect((await go(away("/second"))).text).toStartWith("blocked_origin: ");
    expect((await go("http://127.0.0.1:1/")).text).toStartWith("code_failed: page.goto: ");
    expect((await go(fixtures.url("/alert"))).text).toStartWith("paused: ");
    expect((await mcp.tool("dialog", { task: "parsed", accept: true })).text).toStartWith("value: after alert\n");

    for (const wrong of [`goto("/third", { waitUntil: "ready" })`, `reload({ waitUntil: "ready" })`, `goBack({ waitUntil: "ready" })`, `waitForURL("**", { waitUntil: "ready" })`, `waitForLoadState("ready")`]) {
      expect((await run(`await page.${wrong}`)).text).toMatch(/^code_failed: page\.\w+: (waitUntil|state): expected one of \(load\|domcontentloaded\|networkidle\|commit\)/);
    }
  } finally {
    fixtures.releasePages();
    await mcp.tool("task_end", { task: "parsed" });
  }
});

test("locator.evaluate runs on the page's own element, in a frame and in an open shadow root too, and leaves nothing in the page", async () => {
  expect((await mcp.tool("task_start", { name: "switch", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  const run = (code: string) => mcp.tool("execute", { task: "switch", code });
  const value = async (code: string) => JSON.parse((await run(code)).text.match(/^value: (.*)$/m)![1]!);
  const up = `el => { const texts = []; for (let at = el.parentElement; at; at = at.parentElement) texts.push(at.innerText.trim()); return texts; }`;
  try {
    await run(`await page.goto(${JSON.stringify(fixtures.url("/switch"))})`);
    const texts = await value(`return await page.locator("[role=switch]").evaluate(${up})`);
    expect(texts[0]).toBe("Tell search engines");
    expect(texts).toHaveLength(5);
    expect(texts.every((text: string) => text.includes("Tell search engines"))).toBe(true);

    const box = await value(`return await page.locator("[role=switch]").evaluate((el, n) => { const r = el.getBoundingClientRect(); return [r.width, r.height, window.pageMark, n + 1]; }, 41)`);
    expect(box).toEqual([50, 20, "from the page", 42]);
    expect(await value(`return await page.locator("#host p").evaluate(el => [el.textContent, el.getRootNode().host.id])`)).toEqual(["in the shadow", "host"]);
    expect(await value(`return [await page.evaluate(() => [attributeChanges, Object.keys(window).filter(k => k.startsWith("node-")).length])]`)).toEqual([[0, 0]]);

    await run(`await page.locator("[role=switch]").evaluate(el => el.click())`);
    expect(await value(`return [await page.locator("[role=switch]").getAttribute("aria-checked")]`)).toEqual(["true"]);

    const both = await value(`return await Promise.all(["[role=switch]", "main", "#host p"].map(s => page.locator(s).evaluate(el => el.tagName)))`);
    expect(both).toEqual(["BUTTON", "MAIN", "P"]);

    const thrown = await run(`await page.locator("main").evaluate(() => { throw new Error("from fn") })`);
    expect(thrown.isError).toBe(true);
    expect(thrown.text).toContain("from fn");
    const none = await run(`page.setDefaultTimeout(400); await page.locator("#missing").evaluate(el => el)`);
    expect(none.isError).toBe(true);
    expect(none.text).toContain("no element matches");

    const shut = await run(`await page.locator("#shut b").evaluate(el => el.tagName)`);
    expect(shut.isError).toBe(true);
    expect(shut.text).toContain("no element matches");

    // A page that takes no listener can't keep the call waiting past its own limit.
    const began = performance.now();
    const refused = await run(`page.setDefaultTimeout(10000); await page.evaluate(() => { window.addEventListener = () => {}; }); await page.locator("main").evaluate(el => el.tagName)`);
    expect(refused.isError).toBe(true);
    expect(refused.text).toContain("the page didn't take the element");
    expect(performance.now() - began).toBeLessThan(9000);

    await run(`await page.goto(${JSON.stringify(fixtures.url("/switch-frame"))})`);
    expect((await value(`return await page.frameLocator("iframe").locator("[role=switch]").evaluate(${up})`))[0]).toBe("Tell search engines");
  } finally {
    await hush.call("task.end", { name: "switch" });
  }
});

// A button the user holds anywhere on the Mac would drag in the page, so the stand-in holds the left one and the move must carry none.
test("a hover reaches the page as a trusted pointer move, so :hover styles apply and a menu that opens on hover takes a click", async () => {
  expect(await hush.call("debug.mouseButtons", { held: 1 })).toEqual({ held: 1 });
  const hovered = await mcp.tool("execute", { task: "form", code: `await page.evaluate(() => {
      const style = document.createElement("style"); style.id = "hs";
      style.textContent = "#menu{position:fixed;left:0;bottom:0;width:200px;height:80px;background:#ccc} #menu .items{display:none} #menu:hover .items{display:block} #menu:hover{background:rgb(0, 128, 0)}";
      const menu = document.createElement("div"); menu.id = "menu"; menu.innerHTML = "Menu <div class=items><button id=item>Item</button></div>";
      menu.querySelector("#item").onclick = e => window.picked = e.isTrusted;
      window.seen = [];
      for (const type of ["mouseover", "mouseenter", "mousemove", "mouseleave"]) menu.addEventListener(type, e => seen.push(type + " " + e.isTrusted));
      window.held = []; menu.addEventListener("mousemove", e => held.push(e.buttons));
      document.head.append(style); document.body.append(menu); });
    await page.hover("#menu");
    const on = await page.evaluate(() => [document.querySelector("#menu").matches(":hover"), getComputedStyle(document.querySelector("#menu")).backgroundColor].join(" "));
    await page.locator("#item").click({ timeout: 3000 });
    await page.mouse.move(400, 10);
    const off = await page.evaluate(() => [window.picked, document.querySelector("#menu").matches(":hover"), [...new Set(seen)].join(", ")].join(" | "));
    const shown = await page.locator("#item").isVisible();
    const buttons = await page.evaluate(() => [...new Set(held)].join());
    await page.evaluate(() => { document.querySelector("#menu").remove(); document.querySelector("#hs").remove(); });
    return [on, off, shown, buttons].join(" | ")` }).finally(() => hush.call("debug.mouseButtons", {}));
  expect(hovered.text).toStartWith("value: true rgb(0, 128, 0) | true | false | mouseover true, mouseenter true, mousemove true, mouseleave true | false | 0\n");
});

test("a call with a wrong argument runs nothing and names the argument", async () => {
  const wrong = await mcp.tool("execute", { task: "form", code: "await page.evaluate(() => { window.ran = true })", timeout_ms: "5000", wait: 1 });
  expect(wrong.isError).toBe(true);
  expect(wrong.text).toBe(`bad_args: execute's timeout_ms must be a number, and it got "5000", so send a number without quotes\n` +
    "execute has no argument wait, it takes task, code, doing, timeout_ms");
  const filled = { task: "form", code: "return await page.evaluate(() => window.ran === true)", timeout_ms: null, doing: null };
  expect((await mcp.tool("execute", filled)).text).toStartWith("value: false\n");
});

test("a throw, a stale ref and a timeout come back as tool errors with the page they left", async () => {
  const thrown = await mcp.tool("execute", { task: "form", code: `const a = 1\nthrow new Error("boom")` });
  expect(thrown.isError).toBe(true);
  expect(thrown.text).toStartWith("code_failed: boom\nat line 2 of the code\npage p1: Form\n");

  const stale = await mcp.tool("execute", { task: "form", code: `await ref("e999").click({ timeout: 300 })` });
  expect(stale.isError).toBe(true);
  expect(stale.text).toContain("take a new snapshot");

  const slow = await mcp.tool("execute", { task: "form", code: `await new Promise(r => setTimeout(r, 3000))`, timeout_ms: 200 });
  expect(slow.isError).toBe(true);
  expect(slow.text).toStartWith("timeout: the code ran past 200 ms");
  expect(slow.text).toContain("page p1: Form");
});

test("a screenshot lands in the task folder and comes back as an image", async () => {
  const shot = await mcp.tool("screenshot", { task: "form" });
  expect(shot.text).toBe(join(hush.dir, "tasks/form/shots/1.png"));
  expect(readFileSync(shot.text).subarray(1, 4).toString()).toBe("PNG");
  expect(shot.images).toHaveLength(1);
  const code = "const shot = await page.screenshot(); return [shot instanceof Buffer, Buffer.isBuffer(shot), shot.toString('latin1', 1, 4), new URL('/x', page.url()).pathname]";
  expect((await mcp.tool("execute", { task: "form", code })).text).toStartWith(`value: [true,true,"PNG","/x"]\n`);
});

test("a shot sent with no name takes the number after the task's last one, across a resume, and leaves the earlier pictures as they were", async () => {
  const start = async () => {
    const started = await hush.call("task.start", { name: "numbered", space: "general", allow: ["127.0.0.1"] });
    return { resumed: started.resumed as boolean, page: started.targetIDs[0] as string };
  };
  const folder = join(hush.dir, "tasks/numbered/shots");
  const onForm = () => hush.waitFor("numbered on Form", s => s.tasks.find((t: any) => t.name === "numbered")?.pages[0]?.title === "Form");
  const first = await start();
  await hush.call("wk.load", { name: "numbered", page: first.page, url: fixtures.url("/form") });
  await onForm();
  // Each width gives different bytes, so an overwrite can't pass for the picture it replaced.
  const named = ["1.png", "2.png", "3.png", "frame-p9.jpg"];
  for (const [i, file] of named.entries()) {
    const sent = { name: "numbered", page: first.page, file, width: 200 + 100 * i, ...(file.endsWith(".jpg") ? { jpeg: 0.7 } : {}) };
    expect((await hush.call("wk.shot", sent)).path).toBe(join(folder, file));
  }
  const before = named.map(file => readFileSync(join(folder, file)));

  await hush.call("task.suspend", { name: "numbered", reason: "test" });
  const { resumed, page } = await start();
  expect(resumed).toBe(true);
  await onForm();
  const shoot = async (args: object = {}) => {
    const { path, bytes } = await hush.call("wk.shot", { name: "numbered", page, ...args });
    expect(readFileSync(path)).toHaveLength(bytes);
    return path;
  };
  expect(await shoot()).toBe(join(folder, "4.png"));
  const together = await Promise.all([shoot({ width: 300 }), shoot({ full: true })]);
  expect(together.sort()).toEqual([join(folder, "5.png"), join(folder, "6.png")]);
  expect(await shoot({ jpeg: 0.7 })).toBe(join(folder, "7.jpg"));
  expect(readdirSync(folder).sort()).toEqual([...named, "4.png", "5.png", "6.png", "7.jpg"].sort());
  expect(named.every((file, i) => readFileSync(join(folder, file)).equals(before[i]!))).toBe(true);
  await hush.call("task.end", { name: "numbered" });
});

// sips writes the cropped pixel as a bottom-up BMP, whose last row holds it as blue, green, red.
const pixel = (png: string, x: number, y: number) => {
  const out = join(hush.dir, "pixel.bmp");
  Bun.spawnSync(["sips", "-c", "1", "1", "--cropOffset", String(y), String(x), "-s", "format", "bmp", png, "--out", out]);
  const bmp = readFileSync(out);
  return [...bmp.subarray(bmp.readUInt32LE(10), bmp.readUInt32LE(10) + 3)].reverse();
};
const pngSize = (path: string) => { const png = readFileSync(path); return [png.readUInt32BE(16), png.readUInt32BE(20)]; };

test("page.setViewportSize sizes that page alone, past the display too, and a shot and a click reach its far corner", async () => {
  const sized = (code: string) => mcp.tool("execute", { task: "sized", code });
  const value = async (code: string) => {
    const result = await sized(code);
    expect(result.text).toStartWith("value: ");
    return JSON.parse(result.text.split("\n")[0]!.slice("value: ".length));
  };
  const inner = "await page.evaluate(() => [innerWidth, innerHeight, devicePixelRatio])";
  await mcp.tool("task_start", { name: "sized", space: "general", allow: ["127.0.0.1"] });
  const [, , scale] = await value(`await page.goto(${JSON.stringify(fixtures.url("/third"))}); await page.evaluate(() => {
    const corner = document.createElement("div"); corner.style.cssText = "position:fixed;right:0;bottom:0;width:40px;height:40px;background:#0a0";
    corner.onclick = e => document.title = "corner " + e.isTrusted; document.body.append(corner); }); return ${inner}`);
  for (const [width, height] of [[1440, 900], [390, 844], [3000, 1700]] as const) {
    const seen = await value(`await page.evaluate(() => document.title = "waiting"); await page.setViewportSize({ width: ${width}, height: ${height} });
      const size = ${inner}; await page.mouse.click(${width - 20}, ${height - 20});
      await page.waitForFunction(() => document.title !== "waiting", null, { timeout: 3000 }); return [size, await page.title(), await screenshot({})]`);
    expect(seen.slice(0, 2)).toEqual([[width, height, scale], "corner true"]);
    expect(pngSize(seen[2])).toEqual([width * scale, height * scale]);
    const green = pixel(seen[2], (width - 20) * scale, (height - 20) * scale);
    expect(green[1]! - Math.max(green[0]!, green[2]!)).toBeGreaterThan(90);
  }
  expect(await value(`const other = await context.newPage(); return await other.evaluate(() => [innerWidth, innerHeight])`)).toEqual([1280, 800]);
  expect(await value(`await page.close(); return await use("p1").evaluate(() => [innerWidth, innerHeight])`)).toEqual([3000, 1700]);
  for (const bad of ["{ width: 100, height: 800 }", "{ width: 1280, height: 5000 }", "{ width: 1280 }"]) {
    expect((await sized(`await page.setViewportSize(${bad})`)).text).toStartWith("code_failed: bad_args: a page is 240 to 3840 wide and 240 to 2400 high");
  }
  const log = readFileSync(join(hush.dir, "tasks/sized/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l)).filter(l => l.event === "sized");
  expect(log.map(l => [l.width, l.height])).toEqual([[1440, 900], [390, 844], [3000, 1700]]);
  await mcp.tool("task_end", { task: "sized" });
});

test("a page leaving the allow list stays where it was and the block is reported, while frames from other hosts load", async () => {
  const bad = await mcp.tool("task_start", { name: "form", space: "general", allow: ["127.0.0.1", "localhost/x"] });
  expect(bad.text).toStartWith("bad_allow: localhost/x isn't a host");

  const goto = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(away("/third"))})` });
  expect(goto.isError).toBe(true);
  expect(goto.text).toStartWith(`blocked_origin: ${away("/third")} isn't on task form's allow list (127.0.0.1), so Hush stopped the navigation\npage p1: Form\n`);
  const hop = fixtures.url(`/redirect?to=${encodeURIComponent(away("/second"))}`);
  const redirect = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(hop)})` });
  expect(redirect.text).toStartWith(`blocked_origin: ${away("/second")} isn't on task form's allow list`);
  expect(redirect.text).toContain(`url: ${fixtures.url("/form")}\n`);

  const link = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/leave"))}); await page.click("#link"); await page.click("#js")` });
  expect(link.isError).toBe(false);
  expect(link.text).toContain(`url: ${fixtures.url("/leave")}\n`);
  expect(link.text).toContain(`events:\n  blocked ${away("/second")}, which isn't on the allow list\n  blocked ${away("/second")}, which isn't on the allow list`);

  const frame = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/frame"))}); return await page.frameLocator("#f").locator("h1").textContent()` });
  expect(frame.text).toStartWith("value: third page\n");
  const log = readFileSync(join(hush.dir, "tasks/form/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l));
  expect(log.filter(l => l.event === "blocked").map(l => l.url)).toEqual([away("/third"), away("/second"), away("/second"), away("/second")]);
});

// A file loads with read access to its whole folder, so no list an agent passes may open one.
test("no agent request opens a file, even in a task whose list allows everything", async () => {
  const file = "file:///etc/hosts";
  const asked = (call: Promise<unknown>) => call.then(() => "opened", e => e.code);
  await hush.call("task.start", { name: "files", space: "general", allow: ["*"] });
  const [page] = (await hush.call("task.pages", { name: "files" })).targetIDs;
  const open = await asked(hush.call("task.open", { name: "files", url: file }));
  const load = await asked(hush.call("wk.load", { name: "files", page, url: file }));
  expect((await mcp.tool("task_start", { name: "anywhere", space: "general", allow: ["*"] })).isError).toBe(false);
  const goto = (await mcp.tool("execute", { task: "anywhere", code: `await page.goto(${JSON.stringify(file)})` })).text.split(",")[0];
  const rule = await asked(hush.call("task.start", { name: "files", space: "general", allow: ["file://localhost"] }));
  const pages = (await hush.state()).tasks.filter((t: any) => ["files", "anywhere"].includes(t.name)).flatMap((t: any) => t.pages.map((p: any) => p.url));
  expect({ open, load, goto, rule, pages }).toEqual({ open: "bad_url", load: "bad_url",
    goto: "code_failed: bad_url: Hush opens no file for an agent", rule: "bad_allow", pages: ["about:blank", "about:blank"] });
  await hush.call("task.end", { name: "files" });
  await mcp.tool("task_end", { task: "anywhere" });
});

// WebKit holds no input before a page's first paint, so the click lands without one.
test("the first click into a page that draws only frames lands", async () => {
  const clicked = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/only-frames"))});
    await page.frameLocator("#f").locator("#pad").click(); return await page.frameLocator("#f").locator("#pad").evaluate(() => log.map(l => l.split(" ").slice(0, 2).join(" ")))` });
  expect(clicked.text).toStartWith('value: ["mousedown true","mouseup true"]\n');
});

// A wait on DOMContentLoaded would send the click 2.7 s in.
test("the first click into a frames-only page whose DOMContentLoaded comes 2 s late lands within 1.2 s", async () => {
  const clicked = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/only-frames-held"))}, { waitUntil: "commit" });
    await page.frameLocator("#f").locator("#pad").click();
    const landed = await page.frameLocator("#f").locator("#pad").evaluate(() => log.map(l => l.split(" ")));
    await page.waitForLoadState("domcontentloaded");
    const { start, loaded } = await page.evaluate(() => ({ start: performance.timeOrigin, loaded: performance.getEntriesByType("navigation")[0].domContentLoadedEventStart }));
    return { kinds: landed.map(l => l[0] + " " + l[1]), click: Math.round(Number(landed[0]?.[2]) - start), loaded: Math.round(loaded) }` });
  const value = JSON.parse(clicked.text.split("\n")[0]!.slice("value: ".length));
  expect(value.kinds).toEqual(["mousedown true", "mouseup true"]);
  expect(value.loaded).toBeGreaterThanOrEqual(1900);
  expect(value.click).toBeLessThan(1200);
});

test("a site another Space owns gets a note at task_start and an event when a page lands there, once per host", async () => {
  const owned = "localhost belongs to the Campus Space, so a sign-in it needs lives there";
  expect((await mcp.tool("space_update", { space: "campus", sites: ["example.edu", "localhost"] })).isError).toBe(false);
  try {
    expect((await mcp.tool("task_start", { name: "signin", space: "general", allow: ["127.0.0.1"] })).text)
      .toStartWith("task signin in general, started\npages:\n");
    const home = await mcp.tool("execute", { task: "signin", code: `await page.goto(${JSON.stringify(fixtures.url("/form"))})` });
    expect(home.text).not.toContain("belongs to");

    const widened = await mcp.tool("task_start", { name: "signin", space: "general", allow: ["127.0.0.1", "localhost"] });
    expect(widened.text).toStartWith(`task signin in general, resumed\nnote: ${owned}. Start the job in Campus if it needs that ` +
      "account, rather than asking the user to sign in\npages:\n");
    const there = await mcp.tool("execute", { task: "signin", code: `await page.goto(${JSON.stringify(away("/form"))})` });
    expect(there.text.split("\nevents:\n")[1]).toContain(`  ${owned}: run the job in Campus rather than asking the user to sign in`);
    const again = await mcp.tool("execute", { task: "signin", code: `await page.goto(${JSON.stringify(away("/second"))})` });
    expect(again.text).not.toContain("belongs to");
    const log = readFileSync(join(hush.dir, "tasks/signin/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l));
    expect(log.filter(l => l.event === "owned")).toEqual([{ at: expect.any(String), event: "owned", url: away("/form"), host: "localhost", space: "Campus" }]);

    expect((await mcp.tool("task_start", { name: "signin-campus", space: "campus", allow: ["localhost"] })).text)
      .toStartWith("task signin-campus in campus, started\npages:\n");
    const own = await mcp.tool("execute", { task: "signin-campus", code: `await page.goto(${JSON.stringify(away("/form"))})` });
    expect(own.isError).toBe(false);
    expect(own.text).not.toContain("belongs to");
    // The user's own tab is on 127.0.0.1 in General, while only the agent's pages went to localhost there.
    const used = await mcp.tool("task_start", { name: "signin-campus", space: "campus", allow: ["localhost", "127.0.0.1"] });
    expect(used.text).toStartWith("task signin-campus in campus, resumed\nnote: the user used 127.0.0.1 in the General Space (today), so a sign-in " +
      "it needs may be in General. If a page lands signed out, start the job there rather than asking the user to sign in\npages:\n");
    expect(readFileSync(join(hush.dir, "tasks/signin-campus/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l)).filter(l => l.event === "used"))
      .toEqual([{ at: expect.any(String), event: "used", site: "127.0.0.1", spaces: ["General"] }]);
    expect((await mcp.tool("task_end", { task: "signin-campus" })).text).toBe("ended signin-campus");
    expect((await mcp.tool("task_end", { task: "signin" })).text).toBe("ended signin");
  } finally {
    await mcp.tool("space_update", { space: "campus", sites: [] });
  }
});

test("a saved password fills a sign-in for the agent, and no result shows a password, saved or typed", async () => {
  const pass = "s4-pass-Zq81";
  const typed = ["typed-secret-42", "framed-secret-77", "shaded-secret-93"];
  expect((await mcp.tool("task_start", { name: "keys", space: "general", allow: ["127.0.0.1", "localhost"] })).isError).toBe(false);
  const results: string[] = [];
  const run = async (tool: string, args: object) => {
    const result = await mcp.tool(tool, args);
    results.push(result.text);
    return result;
  };

  // These stand in for a password the user types during a handoff.
  const own = await run("execute", { task: "keys", code: `await page.goto(${JSON.stringify(away("/password"))}); await page.fill("#p", "${typed[0]}"); return await page.inputValue("#p")` });
  expect(own.text).toStartWith("value: (hidden password)\n");
  expect(own.text).not.toContain("saved password");
  const framed = await run("execute", { task: "keys", code: `await page.goto(${JSON.stringify(fixtures.url("/password-framed"))});
    const field = page.frameLocator("iframe").locator("#p"); await field.fill("${typed[1]}"); return await field.inputValue()` });
  expect(framed.text).toStartWith("value: (hidden password)\n");
  expect(framed.text).toMatch(/textbox "Password" (\[active\] )?\[ref=\w+\]: \(hidden password\)/);
  // Text goes wherever the focus is, so the page has to take its own autofocus before the frame's field gets any.
  const shaded = await run("execute", { task: "keys", code: `await page.goto(${JSON.stringify(fixtures.url("/hello"))}); await page.waitForFunction(() => document.activeElement.id === "box");
    await page.evaluate(src => new Promise(done => { const host = document.createElement("div"), f = document.createElement("iframe"); f.src = src; f.onload = () => done();
      document.body.append(host); host.attachShadow({ mode: "open" }).append(f); }), ${JSON.stringify(away("/password"))});
    const field = page.frameLocator("iframe").locator("#p"); await field.fill("${typed[2]}"); return await field.inputValue()` });
  expect(shaded.text).toStartWith("value: (hidden password)\n");

  for (const secret of [pass, ...typed]) expect(results.filter(text => text.includes(secret))).toEqual([]);
  expect(readFileSync(join(hush.dir, "tasks/keys/log.jsonl"), "utf8")).not.toContain(pass);
  expect((await mcp.tool("task_end", { task: "keys" })).text).toBe("ended keys");
});

test("Hush lists a typed password and a frame on a page that names its elements after members of document or of a form", async () => {
  await hush.call("task.start", { name: "names", space: "general", allow: ["127.0.0.1", "localhost"] });
  await hush.call("wk.prepare", pageScripts());
  const open = async (path: string) => {
    const { targetID: page } = await hush.call("task.open", { name: "names", url: fixtures.url(path) });
    await hush.waitFor(`${path} open`, s => s.tasks.find((t: any) => t.name === "names")?.pages.some((p: any) => p.url === fixtures.url(path) && p.title === "Password sign-in"), 5000);
    return { name: "names", page };
  };
  const fill = (text: string) => `const field = document.querySelector("#p"); field.value = "${text}"; return field.value`;
  const listed = async (args: object) => (await hush.call("wk.fields", args) as any).values;

  const named = await open("/password?named=querySelectorAll");
  await hush.call("wk.js", { ...named, body: fill("named-secret-51") });
  expect(await listed(named)).toEqual(["named-secret-51"]);
  await hush.call("wk.js", { ...named, body: `return await new Promise(done => { const f = document.createElement("iframe"); f.src = ${JSON.stringify(away("/password"))};
    f.onload = () => done(1); document.body.append(f); })` });
  expect(await hush.call("wk.frames", named)).toMatchObject([{ name: "f1", main: false }]);
  await hush.call("wk.js", { ...named, frame: "f1", body: fill("framed-secret-52") });
  expect((await listed(named)).sort()).toEqual(["framed-secret-52", "named-secret-51"]);

  // Two fields of one name give their form a list in place of its own member.
  const paired = await open("/password");
  await hush.call("wk.js", { ...paired, body: `document.querySelector("form").insertAdjacentHTML("beforeend", '<input name="shadowRoot"><input name="shadowRoot">'); ${fill("paired-secret-53")}` });
  expect(await listed(paired)).toEqual(["paired-secret-53"]);
  await hush.call("task.end", { name: "names" });
});

test.each(["body", "title", "documentElement", "elementFromPoint"])("Claude reads and clicks the whole of a page with a form named %s", async name => {
  const started = await mcp.tool("task_start", { name: "whole", space: "general", allow: ["127.0.0.1"], url: fixtures.url(`/form?named=${name}`) });
  try {
    expect(started.text).toContain('heading "Sign in"');
    const step = await mcp.tool("execute", { task: "whole", code: `await page.click("button", { timeout: 3000 });
      return [await page.title(), (await page.content()).includes("Terms and privacy"), await page.evaluate(() => document.querySelector("#out").textContent)]` });
    expect(step.text).toStartWith('value: ["Form",true,"sent "]\n');
  } finally {
    await mcp.tool("task_end", { task: "whole" });
  }
});

test("tabs, popups and new pages from the task stay in it and become the current page", async () => {
  const tab = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/popup"))}); await Promise.all([context.waitForEvent("page"), page.click("#open")])` });
  expect(tab.isError).toBe(false);
  expect(tab.text).toContain("events:\n  p2 opened");
  const popup = await mcp.tool("execute", { task: "form", code: `await Promise.all([context.waitForEvent("page"), use("p1").click("#window")])` });
  expect(popup.isError).toBe(false);
  expect(popup.text).toContain("  p3 opened");
  const opened = await mcp.tool("execute", { task: "form", code: `const p = await context.newPage(); await p.goto(${JSON.stringify(fixtures.url("/third"))}); return pages()` });
  expect(opened.text).toContain("page p4: Third");
  expect(JSON.parse(opened.text.split("\n")[0]!.slice("value: ".length)).map((p: any) => p.id)).toEqual(["p1", "p2", "p3", "p4"]);

  // A popup whose first URL is blocked never commits, and it still has to stop drawing like the rest.
  const away2 = JSON.stringify(away("/second"));
  // WebKit asks Hush before it makes a popup's page, so a blocked first URL opens no page.
  const stuck = await mcp.tool("execute", { task: "form", code: `await use("p1").evaluate(u => { window.open(u, "away", "width=480,height=360") }, ${away2}); await use("p1").waitForTimeout(300); use("p4")` });
  expect(stuck.text).toContain(`  blocked ${away("/second")}, which isn't on the allow list`);
  const state = await hush.waitFor("every task page hidden", s => s.tasks[0]?.pages.length === 4 && s.tasks[0].pages.every((p: any) => p.visibility === "hidden"), 5000);
  expect(state.popups).toEqual([]);
  expect(state.tasks[0]).toMatchObject({ name: "form", shownInCard: false, key: false });
});

// Hush answers what WebKit lacks from hush-agent itself, so the reason comes at once and never as a stack.
const lacks = async (call: Promise<{ text: string; isError: boolean }>, reason: string) => {
  const at = Date.now();
  const result = await call;
  expect(result.text).toStartWith(reason);
  expect(result.isError).toBe(true);
  expect(result.text).not.toMatch(/^\s+at /m);
  expect(Date.now() - at).toBeLessThan(1_000);
  return result;
};
const noCDP = "not_on_webkit: this Hush runs its pages on WebKit, which has no CDP, so do it in execute with page.evaluate or a locator, and to see the network, watch loads with";

test("events reach the task's pages, and raw CDP is refused", async () => {
  const code = `await page.evaluate(() => setTimeout(() => console.error("late trouble"), 50))`;
  // A hidden task page runs its timers late, so the line comes with a later reply, and on a busy Mac with this one.
  let { text } = await mcp.tool("execute", { task: "form", code });
  const end = performance.now() + 5000;
  while (!text.includes("late trouble") && performance.now() < end) {
    await Bun.sleep(100);
    text = (await mcp.tool("events", { task: "form" })).text;
  }
  expect(text).toContain("events:\n  p4 console error: late trouble");
  await lacks(mcp.tool("execute", { task: "form", code: `return await cdp("Runtime.evaluate", { expression: "1" })` }), noCDP);
});

// WebKit has no network domain, so Hush reports each load itself.
test("network waits and listeners see a load's address, method, kind and status, a redirect's hops and a failure", async () => {
  const closed = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: () => new Response("") });
  const port = closed.port;
  closed.stop(true);
  const result = await mcp.tool("execute", { task: "form", code: networkCheck(fixtures.url("/redirect?to=/hello"), port) });
  expect(result.isError).toBe(false);
  expect(JSON.parse(result.text.split("\n")[0]!.slice("value: ".length))).toEqual(networkSeen(fixtures.url("/hello"), port));
  // A load that ended before the wait began never answers it.
  const late = await mcp.tool("execute", { task: "form", code: `return await page.waitForResponse("**/hello", { timeout: 500 }).then(() => "heard", e => e.name)` });
  expect(late.text).toStartWith("value: TimeoutError\n");
  await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/third"))})` });
  const body = await mcp.tool("execute", { task: "form", code: `const [r] = await Promise.all([page.waitForResponse("**/nothing"), page.evaluate(() => fetch("/nothing").then(() => {}))]); return await r.text()` });
  expect(body.text).toStartWith("not_on_webkit: response.text() isn't available in Hush's WebKit engine, which sees a load's status and headers but not its body, so fetch the URL in page.evaluate to read it");
  await lacks(mcp.tool("execute", { task: "form", code: `await page.route("**/*.png", r => r.abort())` }),
    "not_on_webkit: page.route() isn't available in Hush's WebKit engine, which can't stop, change or answer a request, so watch loads with");
  await lacks(mcp.tool("execute", { task: "form", code: `await context.route("**", r => r.continue())` }),
    "not_on_webkit: context.route() isn't available in Hush's WebKit engine, which can't stop");
  const down = await mcp.tool("execute", { task: "form", code: `await page.mouse.down({ button: "middle" })` });
  expect(down.text).toStartWith(`not_on_webkit: page.mouse.down with button "middle" isn't available in Hush's WebKit engine, which sends the left and right buttons only`);
});

test("a proof names the page's failed data loads after its url, a new document starts over, and a missing image is no failed load", async () => {
  const due = await mcp.tool("execute", { task: "form", code: `await Promise.all([page.waitForResponse("**/down"), page.goto(${JSON.stringify(fixtures.url("/due"))})])` });
  expect(due.text).toMatch(new RegExp(`\\nurl: ${fixtures.url("/due")}\\nfailed loads: GET /down 503 \\(\\d+ s ago\\), so what the page shows may be missing data\\nsnapshot:`));
  const next = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/hello"))})` });
  expect(next.text).toContain(`\nurl: ${fixtures.url("/hello")}\nsnapshot:`);
  const image = await mcp.tool("execute", { task: "form", code: `await Promise.all([page.waitForResponse("**/no-image.png"), page.goto(${JSON.stringify(fixtures.url("/broken-image"))})])` });
  expect(image.text).toContain(`\nurl: ${fixtures.url("/broken-image")}\nsnapshot:`);
});

test("page.frames() names frameLocator, a locator names its page, a frameLocator picks among iframes and names what it lacks", async () => {
  await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/frame"))})` });
  await lacks(mcp.tool("execute", { task: "form", code: `return page.frames().length` }),
    "not_on_webkit: page.frames() isn't available in Hush's WebKit engine, so reach into a frame with page.frameLocator(selector)");
  await lacks(mcp.tool("execute", { task: "form", code: `return page.frameLocator("#f").owner()` }),
    "not_on_webkit: frameLocator.owner() isn't available in Hush's WebKit engine");
  const reached = await mcp.tool("execute", { task: "form", code: `return [page.locator("#f").page().url(), await page.frameLocator("iframe").first().locator("h1").textContent(),
    await page.frameLocator("iframe").last().getByTitle("none").count()]` });
  expect(reached.text).toStartWith(`value: ${JSON.stringify([fixtures.url("/frame"), "third page", 0])}\n`);
});

test("an image that fails to load is no uncaught error, and an uncaught error is", async () => {
  const result = await mcp.tool("execute", { task: "form", code: `await page.evaluate(async () => {
      const image = new Image(); const failed = new Promise(r => image.onerror = r); image.src = "/nothing"; document.body.append(image); await failed;
      const thrown = new Promise(r => addEventListener("error", r, { once: true })); setTimeout(() => { throw new Error("spilled") }); await thrown;
    }); await page.waitForTimeout(200)` });
  expect(result.text.match(/uncaught:.*/g)).toEqual(["uncaught: Error: spilled"]);
});

// Playwright's headers() leaves the cookie headers out, so code that dumps them on the user's lent tab hands Claude no session cookie.
// WebKit hands Hush no cookie header at all, so there the page's own cookie is what shows the crumb was set.
test("headers() leaves out a request's cookie and a response's set-cookie, and allHeaders() and headerValue() keep them", async () => {
  const crumb = JSON.stringify(fixtures.url("/crumb"));
  const result = await mcp.tool("execute", { task: "form", code: `
    const at = r => new URL(r.url()).pathname === "/crumb";
    const [set] = await Promise.all([page.waitForResponse(at), page.evaluate(u => fetch(u).then(() => {}), ${crumb})]);
    const [sent] = await Promise.all([page.waitForRequest(at), page.evaluate(u => fetch(u).then(() => {}), ${crumb})]);
    const named = headers => Object.keys(headers).filter(name => name.includes("cookie"));
    return { set: [named(set.headers()), (await set.allHeaders())["set-cookie"] ?? null, await set.headerValue("set-cookie")],
      sent: [named(sent.headers()), (await sent.allHeaders()).cookie ?? null, await sent.headerValue("cookie")],
      jar: await page.evaluate(() => document.cookie.includes("hushcrumb=crumb1")) };` });
  expect(result.isError).toBe(false);
  expect(JSON.parse(result.text.split("\n")[0]!.slice("value: ".length))).toEqual({ set: [[], null, null], sent: [[], null, null], jar: true });
});

// A page menu from a task page would pop up over the user's screen, so an agent's right click reaches only the page.
test("a right click and a Control click fire the page's own contextmenu, and no page menu opens", async () => {
  const helds = () => hush.log().split("held back the page menu").length - 1;
  const clicked = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/pointer"))});
    await page.click("#pad", { button: "right" }); await page.waitForTimeout(300); return await page.evaluate(() => log.pad.join(", "))` });
  expect(clicked.text).toStartWith("value: mousedown true 2, contextmenu true 2, mouseup true 2\n");
  // The page left the event alone, so the engine went on to ask for its menu, and Hush is what kept it shut.
  await hush.waitFor("the held-back menu", () => helds() === 1);
  // A Control click is the Mac's other way to ask for a menu, and it comes as the left button.
  const control = await mcp.tool("execute", { task: "form", code: `await page.evaluate(() => { log.pad.length = 0; });
    await page.click("#pad", { modifiers: ["Control"] }); await page.waitForTimeout(300); return await page.evaluate(() => log.pad.join(", "))` });
  expect(control.text).toStartWith("value: mousedown true 0, contextmenu true 0, mouseup true 0\n");
  await hush.waitFor("the second held-back menu", () => helds() === 2);
  expect(hush.log()).not.toContain("FAIL native menu");
  const state = await hush.state();
  expect(state.pageMenu ?? null).toBeNull();
  expect(state.nativeMenus).toEqual([]);
});

// WebKit asks for a clipboard read and a PDF's menu with menus of its own, past the delegate a page menu takes.
test("a task page's clipboard read is refused, and a right click on a PDF opens no menu", async () => {
  await hush.call("debug.clipboard", { text: "from the user" });
  const read = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/clipread"))});
    await page.click("#read"); await page.waitForFunction(() => document.title !== "Clip read"); return await page.title()` });
  expect(read.text).toStartWith("value: Refused NotAllowedError\n");
  expect(read.text).toContain(`refused clipboard for ${fixtures.url("/")}`);
  // A page that keeps its menu shut leaves no menu to end the right click's claim, so the reads inside that click and after it still get their answer.
  const right = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/pointer?prevent"))});
    await page.click("#pad", { button: "right" }); await page.waitForFunction(() => log.reads.length === 1); return await page.evaluate(() => log.reads.join(", "))` });
  expect(right.text).toStartWith("value: Refused NotAllowedError\n");
  const left = await mcp.tool("execute", { task: "form", code: `await page.click("#pad"); await page.waitForFunction(() => log.reads.length === 2);
    return await page.evaluate(() => log.reads.join(", "))` });
  expect(left.text).toStartWith("value: Refused NotAllowedError, Refused NotAllowedError\n");
  const refusals = (text: string) => text.split(`refused clipboard for ${fixtures.url("/")}`).length - 1;
  // WebKit refuses a read in a contextmenu handler before any Paste menu, since no press's gesture runs there.
  expect([refusals(right.text), refusals(left.text)]).toEqual([0, 1]);
  // The Paste menu goes the way of any menu no press opened on a task window, and the log names it by its class.
  expect(hush.log()).toMatch(/closed a menu no press opened on a task window, \w+, delegate \w*DOMPaste\w*/);
  const pdf = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/doc.pdf"))});
    await page.mouse.click(200, 150, { button: "right" }); return page.url()` });
  expect(pdf.isError).toBe(false);
  // WebKit's PDF view asks for its menu a moment after the press, so the held-back line is what says it asked.
  await hush.waitFor("the PDF's held-back menu", () => hush.log().includes("held back a page menu an agent's press asked for"));
  expect(hush.log()).not.toContain("FAIL native menu");
  expect((await hush.state()).nativeMenus).toEqual([]);
  expect((await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/pointer"))})` })).isError).toBe(false);
});

// A native drag would follow the user's own pointer, so WebKit never starts one for an agent's press.
test("a drag the page hands to macOS never starts, and the agent hears why", async () => {
  const native = await mcp.tool("execute", { task: "form", code: `await page.locator("#card").dragTo(page.locator("#bin"))` });
  expect(native.text).toStartWith("not_on_webkit: the page began a native drag there");
  const after = await mcp.tool("execute", { task: "form", code: `await page.waitForTimeout(200); const drags = await page.evaluate(() => log.drags.join());
    await page.locator("#knob").dragTo(page.locator("#pad")); const knob = await page.evaluate(() => log.knob);
    await page.goto(${JSON.stringify(fixtures.url("/pointer"))}); return drags + " " + knob` });
  // The page hears its drag end with no drop, and the next press drags again.
  expect(after.text).toStartWith("value: dragstart,dragend 80\n");
  // WebKit answers a hover only once the page draws, and this page draws nothing until its stylesheet comes 1 s later, so the drag's up has to wait for its moves.
  const asked = fixtures.held();
  expect((await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/pointer?held"))}, { waitUntil: "commit" })` })).isError).toBe(false);
  await hush.waitFor("the pointer page's held stylesheet", () => fixtures.held() > asked, 5000);
  const release = setTimeout(() => fixtures.release(), 1000);
  const loading = await mcp.tool("execute", { task: "form", code: `await page.locator("#card").dragTo(page.locator("#bin"))` });
  clearTimeout(release);
  fixtures.release();
  expect(loading.text).toStartWith("not_on_webkit: the page began a native drag there");
  expect((await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/pointer"))})` })).isError).toBe(false);
});

test("a held button drags what the page moves with its own mouse handlers", async () => {
  const dragged = await mcp.tool("execute", { task: "form", code: `await page.hover("#knob"); await page.mouse.down();
    await page.mouse.move(220, 120, { steps: 4 }); await page.mouse.up();
    return await page.evaluate(() => [log.knob, log.moves > 1, [...new Set(log.held)].join()].join(" "))` });
  // Each move reached the page with the left button held, where WebKit merges moves sent in one go into the last.
  expect(dragged.text).toStartWith("value: 180 true 1\n");
  const dropped = await mcp.tool("execute", { task: "form", code: `await page.locator("#knob").dragTo(page.locator("#stop"));
    const knob = await page.evaluate(() => log.knob); await page.goto(${JSON.stringify(fixtures.url("/third"))}); return knob` });
  expect(dropped.text).toStartWith("value: 300\n");
});

// A frame's content starts where its iframe's box does, so a press in a nested frame lands only if every frame's place adds up.
test("a right click and a drag land on their controls in a frame from a third site, inside a frame from another", async () => {
  const helds = () => hush.log().split("held back the page menu").length - 1;
  const before = helds();
  const frame = 'page.frameLocator("#f").frameLocator("#f")';
  const clicked = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/nest?wrap.test,pay.test"))});
    await ${frame}.locator("#pad").click({ button: "right" }); await page.waitForTimeout(300);
    return await ${frame}.locator("#pad").evaluate(() => [location.host.split(":")[0], ...log.pad].join(", "))` });
  expect(clicked.text).toStartWith("value: pay.test, mousedown true 2, contextmenu true 2, mouseup true 2\n");
  await hush.waitFor("the frame's held-back menu", () => helds() === before + 1);
  const dragged = await mcp.tool("execute", { task: "form", code: `await ${frame}.locator("#knob").dragTo(${frame}.locator("#stop"));
    const knob = await ${frame}.locator("#knob").evaluate(() => log.knob); await page.goto(${JSON.stringify(fixtures.url("/third"))}); return knob` });
  expect(dragged.text).toStartWith("value: 300\n");
  expect(hush.log()).not.toContain("FAIL native menu");
  expect((await hush.state()).nativeMenus).toEqual([]);
});

test("a click lands on its control in a frame the page scales or turns, in a frame inside that one, and in one from another site", async () => {
  const other = fixtures.url("/pad").replace("127.0.0.1", "pay.test");
  const landed = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/third"))});
    await page.evaluate(async other => {
      window.hits = [];
      const add = (doc, name, css, src) => new Promise(done => {
        const frame = doc.createElement("iframe");
        frame.className = name;
        frame.style.cssText = "position:absolute;width:300px;height:200px;border:4px solid;padding:6px;transform-origin:0 0;" + css;
        frame.onload = () => {
          frame.contentDocument?.addEventListener("click", e => hits.push(name + " " + e.target.tagName));
          done(frame.contentDocument);
        };
        if (src) frame.src = src;
        else frame.srcdoc = "<!doctype html><body style='margin:0'><button style='position:absolute;left:200px;top:140px;width:60px;height:30px'>go</button>";
        doc.body.append(frame);
      });
      await add(document, "plain", "left:0;top:100px");
      const scaled = await add(document, "scaled", "left:400px;top:100px;transform:scale(0.5)");
      await add(scaled, "inner", "left:0;top:0;transform:scale(0.5)");
      await add(document, "turned", "left:1100px;top:100px;transform:rotate(90deg)");
      const zoomed = await add(document, "zoomed", "left:1000px;top:900px;zoom:0.5");
      await add(zoomed, "deep", "left:0;top:0;transform:scale(0.5)");
      await add(document, "far", "left:0;top:400px;transform:scale(0.5)", other);
    }, ${JSON.stringify(other)});
    const button = frame => frame.locator("button");
    const inner = page.frameLocator(".scaled").frameLocator(".inner"), far = page.frameLocator(".far").locator("#pad");
    const zoomed = page.frameLocator(".zoomed");
    for (const frame of [page.frameLocator(".plain"), page.frameLocator(".scaled"), inner, page.frameLocator(".turned"), zoomed, zoomed.frameLocator(".deep")]) await button(frame).click();
    await far.click();
    const { x, y, width, height } = await button(inner).boundingBox();
    await button(inner).hover();
    const hovered = await button(inner).evaluate(el => el.matches(":hover"));
    return [...await page.evaluate(() => hits), await far.evaluate(() => log.filter(line => line.startsWith("mouseup")).length), hovered, x, y, width, height].join(", ")` });
  // The button's 200, 140 and each frame's 10 px of border and padding halve twice, from the outer frame's 400, 100.
  expect(landed.text).toStartWith("value: plain BUTTON, scaled BUTTON, inner BUTTON, turned BUTTON, zoomed BUTTON, deep BUTTON, 1, true, 457.5, 142.5, 15, 7.5\n");

  // A frame with no size has no scale to read, and an engine that drops WebKit's point conversion leaves the frame's own box.
  const bare = await mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/third"))});
    await page.evaluate(async () => {
      const add = (name, css) => new Promise(done => {
        const frame = document.createElement("iframe");
        frame.className = name;
        frame.style.cssText = "position:absolute;left:100px;top:100px;" + css;
        frame.onload = () => done();
        frame.srcdoc = "<!doctype html><body style='margin:0'><button style='position:absolute;left:20px;top:30px;width:60px;height:30px' onclick='parent.pressed = true'>go</button>";
        document.body.append(frame);
      });
      await add("none", "width:0;height:0;border:0;padding:0");
      await add("some", "width:300px;height:200px;border:4px solid;padding:6px");
    });
    const box = async name => Object.values(await page.frameLocator(name).locator("button").boundingBox()).join(" ");
    const sizeless = await box(".none");
    await page.locator("html").evaluateAll(() => { globalThis.webkitConvertPointFromNodeToPage = globalThis.webkitConvertPointFromPageToNode = undefined; });
    await page.frameLocator(".some").locator("button").click();
    await page.frameLocator(".some").locator("button").click();
    return [sizeless, await box(".some"), await page.evaluate(() => window.pressed === true)].join(", ")` });
  expect(bare.text).toStartWith("value: 120 130 60 30, 130 140 60 30, true\n");
  const steps = readFileSync(join(hush.dir, "tasks/form/log.jsonl"), "utf8").split("\n").filter(line => line.includes("no_point_conversion"));
  expect(steps).toHaveLength(1);
});

test("a click on a disabled control says the page didn't report it, and a click a page took any other way doesn't", async () => {
  const button = `<button id="b" style="width:200px;height:100px">go</button>`;
  const frame = (more: string) => `<iframe id="f" style="width:300px;height:200px;border:0" ${more}></iframe>`;
  const inFrame = (more: string) => frame(`srcdoc='${button.replace(">go", ` ${more}>go`)}'`);
  const cases: [name: string, html: string, script?: string][] = [
    ["a link that navigates", `<a href="/hello" style="display:block;width:200px;height:100px">go</a>`],
    ["a button that navigates on the press", button, `b.onmousedown = () => { location.href = "/hello"; }`],
    ["a button that removes itself on the press", button, "b.onmousedown = () => b.remove()"],
    ["a button that removes itself on the click", button, "b.onclick = () => b.remove()"],
    ["a button that takes the pointer itself", button, "b.onpointerdown = e => e.preventDefault()"],
    ["a button the press disables", button, "b.onmousedown = () => { b.disabled = true; }"],
    ["a button the pointer disables", button, "b.onpointerdown = () => { b.disabled = true; }"],
    ["a page that writes itself anew on the press", button, `b.onmousedown = () => { document.open(); document.write("<p>new"); document.close(); }`],
    ["a page that keeps every event to itself", button, `for (const type of ["pointerdown", "mousedown", "mouseup", "click"]) addEventListener(type, e => e.stopImmediatePropagation(), true)`],
    ["a page busy for a second", button, "b.onmousedown = () => { const end = Date.now() + 1000; while (Date.now() < end); }"],
    ["a frame's border", frame(`srcdoc="x"`), `f.style.border = "80px solid"`],
    ["a frame's button", inFrame("")],
    ["a frame its button removes", inFrame(`onmousedown="frameElement.remove()"`)],
    ["a frame its button navigates", inFrame('onmousedown="location.href = `/hello`"')],
    ["another site's frame", frame(`src="${fixtures.url("/pad").replace("127.0.0.1", "wrap.test")}"`)],
    ["a frame that runs no scripts", inFrame("").replace("<iframe", "<iframe sandbox")],
    ["a frame in a closed shadow root", `<div id="d" style="width:300px;height:200px"></div>`, `d.attachShadow({ mode: "closed" }).innerHTML = ${JSON.stringify(inFrame(""))}`],
    ["a link among disabled controls", `<fieldset disabled style="margin:0;border:0;padding:0"><a href="#x" style="display:block;width:200px;height:100px">go</a></fieldset>`],
    ["a disabled button the pointer enables", button, "b.disabled = true; b.onpointerdown = () => { b.disabled = false; }"],
    ["a disabled button whose pointer opens a page", button, `b.disabled = true; b.onpointerdown = () => { location.href = "/hello"; }`],
    ["a link around a disabled button that lets the click through", `<a href="/hello">${button.replace("<button", "<button disabled").replace(`style="`, `style="pointer-events:none;`)}</a>`],
    ["a frame its disabled button navigates", inFrame('disabled onpointerdown="location.href = `/hello`"')],
    ["an empty page", ""],
  ];
  const line = /p\d+(?: didn't report the click|'s control at ).*/g;
  const click = (html: string, script = "") => mcp.tool("execute", { task: "form", code: `await page.goto(${JSON.stringify(fixtures.url("/third"))});
    await page.evaluate(async ([html, script]) => { document.body.style.margin = "0"; document.body.innerHTML = html; (0, eval)(script);
      const frame = document.querySelector("iframe"); if (frame) await new Promise(done => { frame.onload = () => done(); }); }, ${JSON.stringify([html, script])});
    await page.mouse.click(40, 40)` });
  const wrong: string[] = [];
  for (const [name, html, script] of cases) {
    const { text, isError } = await click(html, script);
    if (isError || text.match(line)) wrong.push(`${name}: ${text.match(line) ?? text}`);
  }
  expect(wrong).toEqual([]);
  const off = button.replace("<button", "<button disabled").replace("go", "<b>go</b>");
  const through = button.replace("<button", "<button disabled").replace(`style="`, `style="pointer-events:none;`);
  const unreported = /^p\d+ didn't report the click at 40, 40, where the control was disabled, so read the page before the next step$/;
  const passedOn = /^p\d+'s control at 40, 40 is disabled and lets clicks through, so the click went to what is behind it\. Read the page before the next step$/;
  const loud: [html: string, says: RegExp][] = [
    [off, unreported],
    [frame(`srcdoc='${off}'`), unreported],
    [`<fieldset disabled style="margin:0;border:0;padding:0">${button}</fieldset>`, unreported],
    [frame(`srcdoc='${off}'`).replace(`style="`, `style="transform:scale(0.5);transform-origin:0 0;`), unreported],
    [through, passedOn],
    [frame(`srcdoc='${through}'`), passedOn],
    [`<div onclick="document.title = 'heard'">${through}</div>`, passedOn],
  ];
  for (const [html, says] of loud) {
    const missed = await click(html);
    expect({ html, error: missed.isError, lines: missed.text.match(line) }).toEqual({ html, error: false, lines: [expect.stringMatching(says)] });
  }
});

// S5 and S6: dialogs pause the code until the agent answers, prompts Hush refuses come back as events, uploads stay
// inside the user's folders and Hush's task folders, and downloads land in the task's folder. "paperwork" lists after "form" while both run.
test("a confirm and a prompt pause the code, and answering them returns the code's result", async () => {
  await mcp.tool("task_start", { name: "paperwork", space: "general", allow: ["127.0.0.1"] });
  const paused = await mcp.tool("execute", { task: "paperwork", code: `await page.goto(${JSON.stringify(fixtures.url("/ask"))}); await page.click("#ask"); return await page.title()` });
  expect(paused.isError).toBe(false);
  expect(paused.text).toStartWith("paused: a dialog is open, so answer it with the dialog tool, which returns this code's result\npage p1: ");
  expect(paused.text).toContain(`snapshot skipped: p1 has a confirm open\nevents:\n  p1 confirm "Delete the draft?", open`);
  const busy = await mcp.tool("execute", { task: "paperwork", code: "return 1" });
  expect(busy.text).toStartWith("dialog_open: p1 has a confirm open, so answer it with the dialog tool first");

  const accepted = await mcp.tool("dialog", { task: "paperwork", accept: true });
  expect(accepted.text).toStartWith("value: answer true\npage p1: answer true\n");
  expect(accepted.text).not.toContain("the paused code");
  expect((await mcp.tool("dialog", { task: "paperwork", accept: true })).text).toStartWith("no_dialog:");

  await mcp.tool("execute", { task: "paperwork", code: `await page.click("#name"); return await page.title()` });
  const named = await mcp.tool("dialog", { task: "paperwork", accept: true, text: "Sam" });
  expect(named.text).toStartWith("value: name Sam\n");
});

// A goto nothing ends rejects too once its 25 s run out, so only an ERR_ABORTED reads as stayed.
const leaveFor = (url: string) =>
  `return await page.goto(${JSON.stringify(url)}).then(() => "left", e => /ERR_ABORTED/.test(e.message) ? "stayed" : e.message.split("\\n")[0])`;

test("a beforeunload the agent dismisses keeps the page where it was, and one it accepts leaves", async () => {
  const leave = leaveFor(fixtures.url("/third"));
  // A click before the page's first paint can go missing, and the page then never arms its Leave this page?.
  const leaving = await mcp.tool("execute", { task: "paperwork",
    code: `await page.goto(${JSON.stringify(fixtures.url("/beforeunload"))}); await page.waitForFunction(() => document.title === "Unload ready"); await page.click("p"); ${leave}` });
  expect(leaving.text).toStartWith("paused: ");
  expect(leaving.text).toContain(`  p1 beforeunload "", open`);
  const stayed = await mcp.tool("dialog", { task: "paperwork", accept: false });
  expect(stayed.text).toStartWith(`value: stayed\npage p1: Unload armed\nurl: ${fixtures.url("/beforeunload")}\n`);
  await mcp.tool("execute", { task: "paperwork", code: leave });
  expect((await mcp.tool("dialog", { task: "paperwork", accept: true })).text).toStartWith("value: left\npage p1: Third\n");
});

// WebKit runs no beforeunload on a load to another site, so a task page takes Hush's own ask there, as the user's tabs do.
test("a goto to another site from a page the agent clicked asks Leave this page? too", async () => {
  await mcp.tool("task_start", { name: "crossing", space: "general", allow: ["127.0.0.1", "pay.test"] });
  const away = fixtures.url("/third").replace("127.0.0.1", "pay.test");
  const leave = leaveFor(away);
  const leaving = await mcp.tool("execute", { task: "crossing",
    code: `await page.goto(${JSON.stringify(fixtures.url("/beforeunload"))}); await page.waitForFunction(() => document.title === "Unload ready"); await page.click("p"); ${leave}` });
  expect(leaving.text).toStartWith("paused: ");
  expect(leaving.text).toContain(`  p1 beforeunload "", open`);
  const stayed = await mcp.tool("dialog", { task: "crossing", accept: false });
  expect(stayed.text).toStartWith(`value: stayed\npage p1: Unload armed\nurl: ${fixtures.url("/beforeunload")}\n`);
  await mcp.tool("execute", { task: "crossing", code: leave });
  expect((await mcp.tool("dialog", { task: "crossing", accept: true })).text).toStartWith(`value: left\npage p1: Third\nurl: ${away}\n`);
  expect((await mcp.tool("task_end", { task: "crossing" })).isError).toBe(false);
});

test("a reload and a step back wait for the answer to a page's Leave this page?, and Stay leaves the page and its address", async () => {
  await mcp.tool("task_start", { name: "steps", space: "general", allow: ["127.0.0.1", "pay.test"] });
  const unload = fixtures.url("/beforeunload"), third = fixtures.url("/third"), other = third.replace("127.0.0.1", "pay.test");
  const ask = async (from: string, step: string) => {
    const asked = await mcp.tool("execute", { task: "steps", code: `await page.goto(${JSON.stringify(from)}); await page.goto(${JSON.stringify(unload)});
      await page.waitForFunction(() => document.title === "Unload ready"); await page.click("p"); await page.${step}; return page.url() + " " + await page.title()` });
    expect(asked.text).toStartWith("paused: ");
    expect(asked.text).toContain(`  p1 beforeunload "", open`);
  };
  const answer = async (accept: boolean) => (await mcp.tool("dialog", { task: "steps", accept })).text.split("\n")[0];
  try {
    for (const [from, step] of [[third, "reload({ timeout: 5000 })"], [third, "goBack({ timeout: 5000 })"], [other, "goBack({ timeout: 5000 })"]] as const) {
      await ask(from, step);
      expect(`${step} to ${from}: ${await answer(false)}`).toBe(`${step} to ${from}: value: ${unload} Unload armed`);
      await mcp.tool("execute", { task: "steps", code: `await page.goto(${JSON.stringify(third)})` });
      expect(await answer(true)).toBe("page p1: Third");
    }
    for (const from of [third, other]) {
      await ask(from, "goBack({ timeout: 5000 })");
      expect(await answer(true)).toBe(`value: ${from} Third`);
    }
  } finally {
    await mcp.tool("task_end", { task: "steps" });
  }
});

test("a dialog nobody answers is dismissed by Hush, and the next execute runs", async () => {
  await mcp.tool("execute", { task: "paperwork", code: `await page.goto(${JSON.stringify(fixtures.url("/ask"))}); await page.click("#ask")` });
  await Bun.sleep(3800);
  const events = (await mcp.tool("events", { task: "paperwork" })).text;
  // The confirm and beforeunload answered earlier settled Hush's own wait, so only this confirm times out.
  expect(events.match(/Hush dismissed/g)).toHaveLength(1);
  expect(events).toContain(`  Hush dismissed the confirm "Delete the draft?" on p1, which nobody answered in time`);
  expect(events).toContain("  the paused code finished");
  expect((await mcp.tool("execute", { task: "paperwork", code: "return await page.title()" })).text).toStartWith("value: answer false\n");
});

test("a Leave this page? nobody answers is dismissed by Hush, so the page stays and the next execute runs", async () => {
  const unload = fixtures.url("/beforeunload");
  const leave = leaveFor(fixtures.url("/third"));
  const leaving = await mcp.tool("execute", { task: "paperwork",
    code: `await page.goto(${JSON.stringify(unload)}); await page.waitForFunction(() => document.title === "Unload ready"); await page.click("p"); ${leave}` });
  expect(leaving.text).toStartWith("paused: ");
  expect(leaving.text).toContain(`  p1 beforeunload "", open`);
  await Bun.sleep(3800);
  // The timeout quotes the dialog as its open line did, and the page's handler kept the page, so the paused goto failed.
  expect((await mcp.tool("events", { task: "paperwork" })).text).toBe(
    `events:\n  the paused code finished: stayed\n  Hush dismissed the beforeunload "" on p1, which nobody answered in time`);
  const after = await mcp.tool("execute", { task: "paperwork", code: "return await page.title()" });
  expect(after.text).toStartWith(`value: Unload armed\npage p1: Unload armed\nurl: ${unload}\n`);
  await mcp.tool("execute", { task: "paperwork", code: leave });
  expect((await mcp.tool("dialog", { task: "paperwork", accept: true })).text).toStartWith("value: left\npage p1: Third\n");
  await mcp.tool("execute", { task: "paperwork", code: `await page.goto(${JSON.stringify(fixtures.url("/ask"))})` });
});

test("a permission request, a file chooser and a blocked pop-up come back as refusals, and uploads only come from the user's folders", async () => {
  const refused = await mcp.tool("execute", { task: "paperwork", code: `await page.click("#geo"); await page.waitForFunction(() => document.title.startsWith("geo ")); await page.click("#file"); await page.waitForTimeout(300); return await page.title()` });
  expect(refused.text).toStartWith("value: geo 1\n");
  expect(refused.text).toContain(`events:\n  refused location for ${fixtures.url("/")}\n  a file chooser closed without a panel, so use locator.setInputFiles(path)`);
  const note = await mcp.tool("execute", { task: "paperwork", code: `await page.click("#note"); await page.waitForFunction(() => document.title.startsWith("note ")); return await page.title()` });
  expect(note.text).toStartWith("value: note denied\n");
  expect(note.text).toContain(`events:\n  refused notifications for ${fixtures.url("/")}`);
  // Only the user's own tab opens the Mac's panel for a file input, so a task's click asked for none.
  expect((await hush.state()).savePanels).toEqual([]);
  const popup = await mcp.tool("execute", { task: "paperwork", code: `await page.goto(${JSON.stringify(fixtures.url("/pops"))}); const title = await page.title(); await page.goto(${JSON.stringify(fixtures.url("/ask"))}); return title` });
  expect(popup.text).toStartWith("value: Pops blocked\n");
  expect(popup.text).toContain(`  blocked a pop-up from ${new URL(fixtures.url("/")).host} that no click opened, so click the control that opens it`);

  const inside = join(hush.dir, "tasks/paperwork/cv.txt");
  const outside = join(hush.dir, "secret.txt");
  writeFileSync(inside, "cv\n");
  writeFileSync(outside, "key\n");
  const uploaded = await mcp.tool("execute", { task: "paperwork", code: `await page.setInputFiles("#file", ${JSON.stringify(inside)}); return await page.textContent("#files")` });
  expect(uploaded.text).toStartWith("value: cv.txt 3\n");
  const blocked = await mcp.tool("execute", { task: "paperwork", code: `await page.setInputFiles("#file", ${JSON.stringify(outside)})` });
  expect(blocked.isError).toBe(true);
  expect(blocked.text).toContain(`path_not_allowed: ${outside} is outside ~/Downloads, ~/Desktop, ~/Documents and Hush's task folders`);
  expect(blocked.text).toStartWith("path_not_allowed: ");

  // hush-agent hands a page the bytes of a file it checked, so Hush itself takes no path to a file from any connection.
  await hush.call("task.start", { name: "paths", space: "general", allow: ["127.0.0.1"] });
  const [page] = (await hush.call("task.pages", { name: "paths" })).targetIDs;
  await expect(hush.call("wk.files", { name: "paths", page, paths: [outside] })).rejects.toMatchObject({ code: "bad_verb", reason: "no wk verb files" });
  await hush.call("task.end", { name: "paths" });
});

// A frame from another site opens its pop-up through the page that holds it, so the task hears of a blocked one under that page's site.
test("a window.open from a frame from another site opens nothing with no click, and opens in the task's window after the agent's click there", async () => {
  expect((await mcp.tool("task_start", { name: "framepop", space: "general", allow: ["127.0.0.1", "pay.test"] })).isError).toBe(false);
  const pages = "return [await page.title(), ...context.pages().map(p => p.url())].join(\" \")";
  const tabs = async () => (await hush.state()).tabs.general.open.map((t: any) => t.url);
  const theUsers = await tabs();
  const load = await mcp.tool("execute", { task: "framepop", code: `await page.goto(${JSON.stringify(fixtures.url("/popframe?load"))}); await page.waitForFunction(() => document.title !== "PopFrame"); ${pages}` });
  expect(load.text).toStartWith(`value: PopFrame blocked ${fixtures.url("/popframe?load")}\n`);
  expect(load.text).toContain(`  blocked a pop-up from ${new URL(fixtures.url("/")).host} that no click opened, so click the control that opens it`);
  const opened: string[] = [];
  for (const kind of ["tab", "window"]) {
    const popped = fixtures.url(`/hello?popped-${kind}`).replace("127.0.0.1", "pay.test");
    const clicked = await mcp.tool("execute", { task: "framepop", code: `const top = context.pages()[0]; await top.goto(${JSON.stringify(fixtures.url(`/popframe?${kind}`))});
      await top.waitForFunction(() => document.title === "PopFrame ready"); await top.frameLocator("#f").locator("#pop").click();
      await top.waitForFunction(() => document.title === "PopFrame opened"); for (let i = 0; i < 50 && !context.pages().some(p => p.url() === ${JSON.stringify(popped)}); i++) await top.waitForTimeout(100);
      return [await top.title(), ...context.pages().map(p => p.url())].join(" ")` });
    opened.push(popped);
    expect(clicked.text).toStartWith(`value: PopFrame opened ${fixtures.url(`/popframe?${kind}`)} ${opened.join(" ")}\n`);
  }
  const s = await hush.state();
  expect(s.tasks.find((t: any) => t.name === "framepop").pages.map((p: any) => p.url)).toEqual([fixtures.url("/popframe?window"), ...opened]);
  expect(s.popups).toEqual([]);
  expect(await tabs()).toEqual(theUsers);
  expect((await mcp.tool("task_end", { task: "framepop" })).isError).toBe(false);
});

test("a site whose pop-ups the user allows still opens none from a task page with no click, and the agent's click there still opens one", async () => {
  const top = fixtures.url("/");
  await hush.call("debug.popups", { space: "general", url: top });
  try {
    expect((await mcp.tool("task_start", { name: "allowpop", space: "general", allow: ["127.0.0.1", "pay.test"] })).isError).toBe(false);
    const load = await mcp.tool("execute", { task: "allowpop", code: `await page.goto(${JSON.stringify(fixtures.url("/popframe?load"))}); await page.waitForFunction(() => document.title !== "PopFrame");
      return [await page.title(), ...context.pages().map(p => p.url())].join(" ")` });
    expect(load.text).toStartWith(`value: PopFrame blocked ${fixtures.url("/popframe?load")}\n`);
    expect(load.text).toContain(`  blocked a pop-up from ${new URL(top).host} that no click opened, so click the control that opens it`);
    const popped = fixtures.url("/hello?popped-tab").replace("127.0.0.1", "pay.test");
    const clicked = await mcp.tool("execute", { task: "allowpop", code: `await page.goto(${JSON.stringify(fixtures.url("/popframe?tab"))});
      await page.waitForFunction(() => document.title === "PopFrame ready"); await page.frameLocator("#f").locator("#pop").click();
      await page.waitForFunction(() => document.title === "PopFrame opened"); for (let i = 0; i < 50 && !context.pages().some(p => p.url() === ${JSON.stringify(popped)}); i++) await page.waitForTimeout(100);
      return [await page.title(), ...context.pages().map(p => p.url())].join(" ")` });
    expect(clicked.text).toStartWith(`value: PopFrame opened ${fixtures.url("/popframe?tab")} ${popped}\n`);
    expect((await mcp.tool("task_end", { task: "allowpop" })).isError).toBe(false);
  } finally {
    await hush.call("debug.popups", { space: "general", url: top, allow: false });
  }
});

test("a download from a task page lands in the task's downloads folder", async () => {
  const saved = join(hush.dir, "tasks/paperwork/downloads/report.txt");
  let text = (await mcp.tool("execute", { task: "paperwork", code: `await page.click("#dl"); await page.waitForTimeout(500)` })).text;
  // The engine can take a few seconds to mark a finished file done, longer than the 5 s Hush waits on a result.
  const end = performance.now() + 15_000;
  while (!text.includes("downloaded ") && performance.now() < end) {
    await Bun.sleep(250);
    text += (await mcp.tool("events", { task: "paperwork" })).text;
  }
  // WebKit names the file's own address, never the page that started the download.
  const from = fixtures.url("/report.txt");
  const started = text.indexOf(`  download from ${from} started, saving to ${saved}\n`);
  expect(started).toBeGreaterThanOrEqual(0);
  expect(text.indexOf(`  downloaded ${saved} from ${from}`)).toBeGreaterThan(started);
  expect(readFileSync(saved, "utf8")).toBe("grades\n");
  expect(existsSync(join(hush.dir, "Downloads/report.txt"))).toBe(false);
  // The user's sidebar lists only the user's own downloads.
  expect((await hush.state()).downloads.rows).toEqual([]);
});

// The engine hands a site's notification to Hush and calls no macOS API, so this Allow can't put a banner on the user's screen.
test("a task's page on a site the user allowed posts no banner, and the task hears its notification was refused", async () => {
  const notes = (s: any) => s.notifications.filter((n: any) => n.site !== undefined);
  const tabIDs = (s: any) => [...s.tabs.general.pinned, ...s.tabs.general.open].map((t: any) => t.id as string);
  const theUsers = new Set(tabIDs(await hush.state()));
  const backToAlert = () => hush.waitFor("the user's alert again", s => s.sheet !== null && s.page.title === alertTitle);
  try {
    await hush.newTab(away("/notes"));
    // WebKit answers a load's ask denied without a word to Hush, so the user's click on the page asks again.
    const loaded = await hush.waitFor("the load's ask turned down", s => s.page?.title === "notes denied" && !s.page.loading);
    await hush.click(...center(loaded.panes[0].frame));
    const asking = await hush.waitFor("the notifications prompt", s => s.permission?.lines?.[0] === "Show notifications");
    await hush.click(...center(asking.permission.allow));
    await hush.waitFor("the user's banner", s => notes(s).length === 1 && s.page.title === "notes granted show");
    await hush.key("w", "cmd");
    await backToAlert();

    expect((await mcp.tool("task_start", { name: "notes", space: "general", allow: ["localhost"] })).isError).toBe(false);
    // WebKit keeps the user's grant from a task's page, so only the page's own ask inside a click reaches Hush.
    const asked = await mcp.tool("execute", { task: "notes", code: `await page.goto(${JSON.stringify(away("/noteask"))});
      await page.waitForFunction(() => document.title.startsWith("asked 1 "));
      await page.click("div");
      await page.waitForFunction(() => document.title.startsWith("asked 2 "));
      return await page.title()` });
    expect(asked.text).toStartWith("value: asked 2 denied\n");
    expect(asked.text).toContain(`events:\n  refused notifications for ${away("/")}`);
    const posted = await mcp.tool("execute", { task: "notes", code: `await page.goto(${JSON.stringify(away("/hello"))});
      return await page.evaluate(() => new Promise(done => {
        const read = Notification.permission;
        const note = new Notification("Task note");
        note.onclose = () => done(read + " closed");
        note.onerror = () => done(read + " error");
        setTimeout(() => done(read + " still up"), 3000);
      }))` });
    expect(posted.text).toStartWith("value: denied error\n");
    expect(notes(await hush.state()).length).toBe(1);
    expect(hush.log().match(/banner posted: site-\d+/g)).toEqual(["banner posted: site-1"]);

    await hush.newTab(away("/hello"));
    await hush.waitFor("the user's tab at the task page's address", s => s.page?.url === away("/hello") && !s.page.loading);
    const shared = await mcp.tool("execute", { task: "notes", code: `return await page.evaluate(() => new Promise(done => {
        const note = new Notification("Shared note");
        note.onclose = () => done("closed");
        note.onerror = () => done("error");
        setTimeout(() => done("still up"), 1500);
      }))` });
    // WebKit names the page a note comes from, so the user's tab at the same address lets nothing of the task's through.
    expect(shared.text).toStartWith("value: error\n");
    expect(notes(await hush.state()).length).toBe(1);
    expect(hush.log().match(/banner posted: site-\d+/g)).toEqual(["banner posted: site-1"]);
    await hush.key("w", "cmd");
    await backToAlert();
    expect((await mcp.tool("task_end", { task: "notes" })).text).toBe("ended notes");
  } finally {
    // A red above leaves its tabs and the task behind, so the tests after it would start on the wrong tab.
    await mcp.tool("task_end", { task: "notes" }).catch(() => {});
    const left = tabIDs(await hush.state()).filter(id => !theUsers.has(id));
    for (const tab of left) await hush.call("debug.close", { tab }).catch(() => {});
    if (left.length) await backToAlert().catch(() => {});
  }
});

test("a second agent can't take a held task, and a task whose agent died suspends and resumes elsewhere", async () => {
  const other = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    const held = await other.tool("task_start", { name: "form", space: "general", allow: ["127.0.0.1"] });
    expect(held.isError).toBe(true);
    expect(held.text).toStartWith("task_held:");
    expect((await other.tool("task_list")).text).toContain("form (general) running\n");
    // The harness holds no claim on the task either, so it opens no page there, ends no wait and takes no event.
    const pages = async () => onTask(await hush.state(), "form").pages.length;
    const had = await pages();
    const refused = [];
    for (const verb of ["task.open", "task.act", "task.events"]) refused.push(await hush.call(verb, { name: "form" }).then(() => "answered", e => e.code));
    expect({ refused, opened: await pages() - had }).toEqual({ refused: ["task_held", "task_held", "task_held"], opened: 0 });

    // A client that starts a hush-agent for each call ends the session after every call, so the next one finds the task with no holder.
    const first = await Mcp.start(join(hush.dir, "control.sock"));
    expect((await first.tool("task_start", { name: "relay", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
    await first.tool("execute", { task: "relay", code: `await page.goto(${JSON.stringify(fixtures.url("/second"))})` });
    expect(await first.close()).toBe(0);
    const lost = await other.tool("execute", { task: "relay", code: "return 1" });
    expect(lost.isError).toBe(true);
    expect(lost.text).toBe("no_session: this session hasn't started task relay, so call task_start with that name first. A task that an ended session left picks up where it was");
    const picked = await other.tool("task_start", { name: "relay", space: "general", allow: ["127.0.0.1"] });
    expect(picked.text).toStartWith(`task relay in general, resumed\npages:\n  p1 ${fixtures.url("/second")}`);
    expect((await other.tool("execute", { task: "relay", code: "return await page.title()" })).text).toStartWith("value: Second\n");
    expect((await other.tool("task_end", { task: "relay" })).text).toBe("ended relay");
    const ended = await other.tool("execute", { task: "relay", code: "return 1" });
    expect(ended.isError).toBe(true);
    expect(ended.text).toStartWith("no_session:");
    await hush.waitFor("relay gone from Hush's tasks", s => !s.tasks.some((t: any) => t.name === "relay"));

    mcp.kill();
    const task = () => JSON.parse(readFileSync(join(hush.dir, "tasks/form/task.json"), "utf8"));
    const end = performance.now() + 5000;
    while (task().state !== "suspended" && performance.now() < end) await Bun.sleep(100);
    expect(task().state).toBe("suspended");
    const log = readFileSync(join(hush.dir, "tasks/form/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l));
    expect(log.at(-1)).toMatchObject({ event: "suspended", reason: "unclaimed" });
    expect(log.filter(l => l.event === "execute").every(l => /^[0-9a-f]{12}$/.test(l.code))).toBe(true);

    // The user can leave a task's page on a file, and an agent that resumes the task gets no file.
    const saved = task();
    writeFileSync(join(hush.dir, "tasks/form/task.json"), JSON.stringify({ ...saved, pages: [...saved.pages, "file:///etc/hosts"] }));
    const resumed = await other.tool("task_start", { name: "form", space: "general", allow: ["127.0.0.1"] });
    expect(resumed.text).toStartWith("task form in general, resumed\npages:\n  p1 ");
    expect(resumed.text).toContain(fixtures.url("/third"));
    expect(resumed.text).not.toContain("file:");
    expect((await other.tool("task_end", { task: "form" })).text).toBe("ended form");
    expect(await other.close()).toBe(0);
    expect(other.stderr).toBe("");
  } finally {
    other.kill();
  }
});

test("a task the user took over, or whose sign-in they finished, leaves the sidebar once its session is gone and they are off its page", async () => {
  for (const [name, reason, button, off] of [["left", "user", "buttonFrame", "backFrame"], ["left-asked", "handoff", null, "done"]] as const) {
    const gone = await Mcp.start(join(hush.dir, "control.sock"));
    const task = (s: any) => s.tasks.find((t: any) => t.name === name);
    const row = (s: any) => s.sidebar.claude?.rows.find((r: any) => r.task === name);
    try {
      expect((await gone.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
      await gone.tool("execute", { task: name, code: `await page.goto(${JSON.stringify(fixtures.url("/second"))})` });
      if (!button) void gone.tool("handoff", { task: name, message: "Sign in." }).catch(() => {});
      await hush.waitFor("the ask, if any", s => button || task(s)?.reason === reason);
      await hush.click(...center(row(await hush.state()).frame));
      const open = await hush.waitFor("the task's page in the card", s => task(s)?.shownInCard && task(s).card.bar[button ?? off]);
      if (button) await hush.click(...center(task(open).card.bar[button]));
      await hush.waitFor("the page the user's", s => task(s)?.reason === reason);
    } finally {
      gone.kill();
    }
    // The launch argument makes the 10 minutes one second, so this outlasts it.
    await Bun.sleep(2000);
    const kept = await hush.state();
    expect(task(kept)).toMatchObject({ state: "paused", shownInCard: true });
    await hush.click(...center(task(kept).card.bar[off]));
    const s = await hush.waitFor("the task gone", s => !task(s) && !row(s));
    expect(s.counts.pages).toBe(kept.counts.pages - 1);
    const log = readFileSync(join(hush.dir, `tasks/${name}/log.jsonl`), "utf8").trim().split("\n").map(l => JSON.parse(l));
    expect(log.at(-1)).toMatchObject({ event: "suspended", reason: "unclaimed" });
  }
});

test("a task left idle sleeps and frees its pages, and task_start wakes it where it was", async () => {
  const idle = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_IDLE_MS: "1500" });
  try {
    expect((await idle.tool("task_start", { name: "nap", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
    await idle.tool("execute", { task: "nap", code: `await page.goto(${JSON.stringify(fixtures.url("/second"))})` });
    const long = await idle.tool("execute", { task: "nap", code: "await new Promise(r => setTimeout(r, 2500)); return 'awake'" });
    expect(long.text).toStartWith("value: awake\n");

    const task = () => JSON.parse(readFileSync(join(hush.dir, "tasks/nap/task.json"), "utf8"));
    const end = performance.now() + 5000;
    while (task().state !== "suspended" && performance.now() < end) await Bun.sleep(100);
    expect(task()).toMatchObject({ state: "suspended", pages: [fixtures.url("/second")] });
    expect((await hush.state()).tasks.map((t: any) => t.name)).not.toContain("nap");
    const log = readFileSync(join(hush.dir, "tasks/nap/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l));
    expect(log.at(-1)).toMatchObject({ event: "suspended", reason: "idle", pages: 1 });

    const slept = await idle.tool("execute", { task: "nap", code: "return 1" });
    expect(slept.isError).toBe(true);
    expect(slept.text).toStartWith("hush_gone: task nap went to sleep after sitting idle");
    const woke = await idle.tool("task_start", { name: "nap", space: "general", allow: ["127.0.0.1"] });
    expect(woke.text).toStartWith(`task nap in general, resumed\npages:\n  p1 ${fixtures.url("/second")} (current)\n`);
    expect((await idle.tool("task_end", { task: "nap" })).text).toBe("ended nap");
    expect(await idle.close()).toBe(0);
    expect(idle.stderr).toBe("");
  } finally {
    idle.kill();
  }
});

test("a call that starts while Hush answers an idle suspend gets its own answer, and the task wakes for it", async () => {
  const idle = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_IDLE_MS: "1500" });
  const task = () => JSON.parse(readFileSync(join(hush.dir, "tasks/doze/task.json"), "utf8"));
  try {
    expect((await idle.tool("task_start", { name: "doze", space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
    const second = fixtures.url("/second");
    expect((await idle.tool("execute", { task: "doze", code: `await page.goto(${JSON.stringify(second)})` })).isError).toBe(false);
    // Hush answers the suspend 3 s after it closes the pages, so a call made in that time starts before hush-agent hears the answer.
    await hush.call("debug.holdSuspend", { ms: 3000 });
    const end = performance.now() + 6000;
    while (task().state !== "suspended" && performance.now() < end) await Bun.sleep(50);
    expect(task().state).toBe("suspended");
    await hush.call("debug.holdSuspend", { ms: 0 });
    const raced = await idle.tool("execute", { task: "doze", code: "return page.url()" });
    expect({ error: raced.isError, head: raced.text.split("\n")[0] }).toEqual({ error: false, head: `value: ${second}` });
    const log = readFileSync(join(hush.dir, "tasks/doze/log.jsonl"), "utf8").trim().split("\n").map(l => JSON.parse(l).event);
    const slept = log.lastIndexOf("suspended");
    expect({ state: task().state, events: log.slice(slept, slept + 2) }).toEqual({ state: "running", events: ["suspended", "resumed"] });
    expect((await idle.tool("task_end", { task: "doze" })).text).toBe("ended doze");
    expect(await idle.close()).toBe(0);
    expect(idle.stderr).toBe("");
  } finally {
    await hush.call("debug.holdSuspend", { ms: 0 });
    idle.kill();
  }
});

// A page script runs in every document of the pages it reaches, so one agent's must never reach a page another agent drives.
test("a page script reaches only the tasks of the connection that sent it, and a task that changes hands takes its new holder's", async () => {
  const sock = join(hush.dir, "control.sock");
  const [one, two, none] = await Promise.all([1, 2, 3].map(() => ControlClient.connect(sock)));
  const start = async (agent: ControlClient, name: string, take = false): Promise<string> =>
    (await agent.call("task.start", { name, space: "general", allow: ["127.0.0.1"], take })).targetIDs[0];
  const whose = (agent: ControlClient, name: string, page: string) => Promise.all(["hush", "page"].map(world =>
    agent.call("wk.js", { name, page, world, body: "return globalThis.__hush?.() ?? globalThis.marker ?? null" })));
  const load = async (agent: ControlClient, name: string, page: string, path: string, title: string) => {
    await agent.call("wk.load", { name, page, url: fixtures.url(path) });
    await hush.waitFor(`${name} on ${title}`, s => s.tasks.find((t: any) => t.name === name).pages[0].title === title);
  };
  try {
    await one.call("wk.prepare", markerScripts("one"));
    const mine = await start(one, "mine"), theirs = await start(two, "theirs");
    await two.call("wk.prepare", markerScripts("two"));
    const both = async () => ({ mine: await whose(one, "mine", mine), theirs: await whose(two, "theirs", theirs) });
    expect(await both()).toEqual({ mine: ["one", "one"], theirs: ["two", "two"] });
    await load(one, "mine", mine, "/form", "Form");
    await load(two, "theirs", theirs, "/form", "Form");
    expect(await both()).toEqual({ mine: ["one", "one"], theirs: ["two", "two"] });
    const { targetID: opened } = await one.call("task.open", { name: "mine", url: fixtures.url("/second") });
    await hush.waitFor("the opened page", s => s.tasks.find((t: any) => t.name === "mine").pages[1]?.title === "Second");
    expect(await whose(one, "mine", opened)).toEqual(["one", "one"]);

    // A takeover puts the new holder's scripts into the documents showing and into the next ones.
    expect(await start(two, "mine", true)).toBe(mine);
    expect(await whose(two, "mine", mine)).toEqual(["two", "two"]);
    expect(await whose(two, "mine", opened)).toEqual(["two", "two"]);
    await load(two, "mine", mine, "/third", "Third");
    expect(await whose(two, "mine", mine)).toEqual(["two", "two"]);

    // A holder that sent no scripts gets none of the last one's from the next load on.
    await start(none, "mine", true);
    await load(none, "mine", mine, "/form", "Form");
    expect(await whose(none, "mine", mine)).toEqual([null, null]);
    await none.call("task.end", { name: "mine" });
    await two.call("task.end", { name: "theirs" });
  } finally {
    for (const agent of [one, two, none]) agent.close();
  }
});

// AppKit runs any action name a page's view answers, and paste: would hand an agent the user's clipboard.
test("an agent's input selects and deletes by name, and runs no other action of the page's view", async () => {
  await hush.call("debug.clipboard", { text: "from the user" });
  await hush.call("task.start", { name: "named", space: "general", allow: ["127.0.0.1"] });
  const { targetID: page } = await hush.call("task.open", { name: "named", url: fixtures.url("/compose") });
  const title = (s: any) => s.tasks.find((t: any) => t.name === "named")?.pages[1]?.title ?? "";
  await hush.waitFor("the compose page", s => title(s) === "Compose");
  const args = { name: "named", page };
  const send = (selector: string) => hush.call("wk.input", { ...args, kind: "selector", selector }).then(() => "sent", e => e.code);
  await hush.call("wk.js", { ...args, world: "page", body: `const field = document.querySelector("textarea"); field.focus();
    field.addEventListener("input", () => { document.title = "[" + field.value + "]" })` });
  const pasted = await send("paste:");
  // The page takes input in the order it came, so once the dot shows a paste would show too.
  await hush.call("wk.input", { ...args, kind: "insert", text: "." });
  const field = title(await hush.waitFor("the typed dot", s => title(s).includes(".")));
  expect({ pasted, field }).toEqual({ pasted: "bad_args", field: "[.]" });
  expect([await send("selectAll:"), await send("deleteBackward:")]).toEqual(["sent", "sent"]);
  await hush.waitFor("the emptied field", s => title(s) === "[]");
  await hush.call("task.end", { name: "named" });
});

// WebKit's public script calls run as a click in the page, so every other call Hush makes in a task page goes without one.
test("Hush's own scripts give a task page and its frame no activation, while the agent's own script call does", async () => {
  const quiet = (s: any) => s.tasks.find((t: any) => t.name === "quiet")?.pages.at(-1)?.title ?? "";
  const polls = (title: string) => Number(title.split(" ").at(-1));
  await hush.call("task.start", { name: "quiet", space: "general", allow: ["127.0.0.1"] });
  const { targetID: page } = await hush.call("task.open", { name: "quiet", url: fixtures.url("/activation") });
  await hush.waitFor("the page polling", s => /^Idle [1-9]/.test(quiet(s)), 5000);
  const args = { name: "quiet", page };
  // hush-agent prepares every task page again at each task_start, so the same scripts go into the page already showing.
  await hush.call("wk.prepare", pageScripts());
  expect(await hush.call("wk.frames", args)).toMatchObject([{ name: "f1", main: false }]);
  await hush.call("wk.fields", args);
  expect(await hush.call("wk.stage", { ...args, mark: "none", frame: "f1" })).toEqual({ armed: false });
  expect(await hush.call("wk.stage", { ...args, gone: true, frame: "f1" })).toEqual({ gone: false });
  const after = polls(quiet(await hush.state()));
  const read = await hush.waitFor("two polls past Hush's calls", s => polls(quiet(s)) >= after + 2, 5000);
  expect(quiet(read)).toStartWith("Idle ");
  await hush.call("wk.js", { ...args, body: "return 1" });
  await hush.waitFor("the agent's own call gave the page activation", s => quiet(s).startsWith("Active "), 5000);
  await hush.call("task.end", { name: "quiet" });
});

const onTask = (s: any, name: string) => s.tasks.find((t: any) => t.name === name);
// The strip's one button reads Pause while Claude has the page and Hand back while the user does.
const press = async (name: string) => {
  await hush.panel(name).open();
  await hush.panel(name).click(...center(onTask(await hush.state(), name).card.bar.buttonFrame));
};
const take = async (name: string) => {
  await press(name);
  await hush.waitFor("the takeover", s => onTask(s, name).reason === "user");
};
const waits = (name: string) => hush.waitFor("the waiting call", s => onTask(s, name)?.waiting === true);
const within = <T>(call: Promise<T>, what: string) => Promise.race([call,
  Bun.sleep(10_000).then((): never => { throw new Error(`${what} never answered`) })]);
const handedBack = "handed_back: the user had this page and handed it back";
const startOn = async (agent: Mcp, name: string, path: string) => {
  expect((await agent.tool("task_start", { name, space: "general", allow: ["127.0.0.1"] })).isError).toBe(false);
  expect((await agent.tool("execute", { task: name, code: `await page.goto(${JSON.stringify(fixtures.url(path))})` })).isError).toBe(false);
};

test("a takeover stops a running script, and execute answers after Hand back with where it stopped", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  await startOn(agent, "halt", "/compose");
  const titled = (title: string) => hush.waitFor(`the title ${title}`, s => onTask(s, "halt").pages[0].title === title);
  const stops = agent.tool("execute", { task: "halt", code: `await page.evaluate(() => { document.title = 'first' });
await new Promise(r => setTimeout(r, 2000));
await page.locator('textarea').fill('two');
await page.evaluate(() => { document.title = 'ran' })` });
  await titled("first");
  await take("halt");
  await waits("halt");
  await press("halt");
  const stopped = await within(stops, "the stopped script");
  expect(stopped.isError).toBe(true);
  expect(stopped.text).toStartWith(handedBack);
  expect(stopped.text).toContain("at line 3 of the code");
  expect(stopped.text).toContain("nothing after that ran");
  expect(stopped.text).toContain(`page p1: first\nurl: ${fixtures.url("/compose")}\n`);
  expect(stopped.text).toContain("snapshot");
  expect(stopped.text).not.toContain("stays paused");

  const catches = agent.tool("execute", { task: "halt", code: `await page.evaluate(() => { document.title = 'second' });
await new Promise(r => setTimeout(r, 2000));
try { await page.locator('textarea').fill('two') } catch {}
try { await page.evaluate(() => { document.title = 'ran' }) } catch {}
return 'carried on'` });
  await titled("second");
  await take("halt");
  await waits("halt");
  await press("halt");
  const caught = await within(catches, "the script that caught the refusal");
  expect(caught.text).toStartWith(handedBack);
  expect(caught.text).toContain("nothing after that ran");
  expect(caught.text).not.toContain("carried on");
  expect((await agent.tool("execute", { task: "halt", code: "return await page.title()" })).text).toStartWith("value: second\n");

  // The refusal ends the script while the other half of its Promise.all still waits, and that half must find the page closed to it.
  const halves = agent.tool("execute", { task: "halt", code: `const paying = new Promise(r => { globalThis.pay = r });
const watch = async () => { for (;;) { await page.evaluate(() => { document.title = 'watching' }); await new Promise(r => setTimeout(r, 100)) } };
const pay = async () => { await paying; await page.locator('textarea').fill('paid'); await page.evaluate(() => { document.title = 'paid' }) };
await Promise.all([watch(), pay()])` });
  await titled("watching");
  await take("halt");
  await waits("halt");
  await press("halt");
  expect((await within(halves, "the script in two halves")).text).toContain("nothing after that ran");
  const later = await agent.tool("execute", { task: "halt", code: `pay(); await new Promise(r => setTimeout(r, 1500));
return [await page.title(), await page.locator('textarea').inputValue()]` });
  expect(later.text).toStartWith(`value: ["watching",""]\n`);
  expect((await agent.tool("task_end", { task: "halt" })).isError).toBe(false);
  expect(await agent.close()).toBe(0);
  expect(agent.stderr).toBe("");
});

test("a script between two steps at the takeover runs no more of them, and hears of the hand back", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  await startOn(agent, "edit", "/compose");
  const titled = (title: string) => hush.waitFor(`the title ${title}`, s => onTask(s, "edit").pages[0].title === title);
  const script = (title: string) => agent.tool("execute", { task: "edit", code: `await page.evaluate(() => { document.title = '${title}' });
await new Promise(r => setTimeout(r, 4000));
await page.evaluate(() => { document.title = 'ran' })` });
  const read = "return await page.title()";

  // Nothing waits at this Hand back, but Claude is still inside its call, so the user hears nothing of it.
  await hush.waitFor("the last toast gone", s => !s.toast?.shown);
  const between = script("first");
  await titled("first");
  // A read beside the script ends its own call only.
  expect((await agent.tool("snapshot", { task: "edit" })).isError).toBe(false);
  await take("edit");
  await press("edit");
  const back = await hush.waitFor("running", s => onTask(s, "edit").state === "running");
  expect(back.toast?.shown).toBeFalsy();
  const stopped = await within(between, "the script between two steps");
  expect(stopped.text).toStartWith(handedBack);
  expect(stopped.text).toContain("nothing after that ran");
  expect((await agent.tool("execute", { task: "edit", code: read })).text).toStartWith("value: first\n");

  // Another call takes the Hand back first, and the script still stops.
  const running = script("second");
  await titled("second");
  await take("edit");
  const woken = agent.tool("execute", { task: "edit", code: "await page.evaluate(() => { document.title = 'ran' })" });
  await waits("edit");
  expect((await agent.tool("snapshot", { task: "edit" })).isError).toBe(false);
  await press("edit");
  expect((await within(woken, "the waiting call")).text).toStartWith(`${handedBack}, so nothing ran\n`);
  const late = await within(running, "the script behind it");
  expect(late.text).toStartWith(handedBack);
  expect(late.text).toContain("nothing after that ran");
  expect((await agent.tool("execute", { task: "edit", code: read })).text).toStartWith("value: second\n");

  // A call that failed is over, so a Hand back with nothing waiting says so again.
  expect((await agent.tool("dialog", { task: "edit", accept: true, page: "p9" })).isError).toBe(true);
  await take("edit");
  await press("edit");
  await hush.waitFor("the toast", s => s.toast?.shown && s.toast.text === "Claude isn't waiting on this page");
  expect((await agent.tool("task_end", { task: "edit" })).isError).toBe(false);
  expect(await agent.close()).toBe(0);
  expect(agent.stderr).toBe("");
});

test("a waiting call reports progress to a client that asked, and execute, dialog and approve all run nothing", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_AGENT_PROGRESS_MS: "200" });
  const progress = (token: string) => agent.notifications.filter(n => n.method === "notifications/progress" && n.params.progressToken === token);
  try {
    await startOn(agent, "slow", "/compose");
    const ref = refOf((await agent.tool("snapshot", { task: "slow" })).text, /button "Send"/)!;
    await take("slow");
    const run = agent.begin("execute", { task: "slow", code: "await page.evaluate(() => { document.title = 'ran' })" }, { progressToken: "run" });
    const dialog = agent.begin("dialog", { task: "slow", accept: true }, { progressToken: "dialog" });
    const approve = agent.tool("approve", { task: "slow", summary: "Send the draft.", ref });
    await waits("slow");
    await Bun.sleep(1500);
    const seen = progress("run").map(n => n.params.progress);
    expect(seen.length).toBeGreaterThan(3);
    expect(seen).toEqual([...seen].sort((a, b) => a - b));
    expect(new Set(seen).size).toBe(seen.length);
    expect(progress("dialog").length).toBeGreaterThan(3);
    expect(agent.notifications.every(n => ["run", "dialog"].includes(n.params.progressToken))).toBe(true);
    expect(onTask(await hush.state(), "slow")).toMatchObject({ state: "paused", waiting: true, approval: null });

    await press("slow");
    for (const call of [run.reply, dialog.reply, approve]) {
      const reply = await within(call, "a waiting call");
      expect(reply.isError).toBe(true);
      expect(reply.text).toStartWith(`${handedBack}, so nothing ran\npage p1: Compose\n`);
    }
    const after = progress("run").length;
    await Bun.sleep(600);
    expect(progress("run")).toHaveLength(after);
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
  await hush.call("task.end", { name: "slow" });
});

const countClicks = "await page.evaluate(() => { if (!('clicks' in window)) addEventListener('click', () => { clicks++ }, true); window.clicks = 0 });";
const sleep = (ms: number) => `await new Promise(r => setTimeout(r, ${ms}));`;
// The page answers nothing while it is busy, so a click's read of its target is still out when the script is stopped.
const busy = (ms: number) => `await page.evaluate(ms => { setTimeout(() => { const end = Date.now() + ms; while (Date.now() < end); }) }, ${ms});`;
const press1 = "await page.locator('button').click();";

test("a script stopped by its timeout or by a cancel never acts on the page again", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    await startOn(agent, "stopped", "/compose");
    const clicks = async () => (await agent.tool("execute", { task: "stopped", code: "return await page.evaluate(() => clicks)" })).text.split("\n")[0];
    const timeOut = async (code: string) => {
      const reply = await agent.tool("execute", { task: "stopped", code: countClicks + code, timeout_ms: 700 });
      expect(reply.text).toStartWith("timeout: the code ran past 700 ms");
      return reply.text;
    };
    const cancel = async (code: string) => {
      const run = agent.begin("execute", { task: "stopped", code: countClicks + code });
      run.reply.catch(() => {});
      await Bun.sleep(700);
      agent.notify("notifications/cancelled", { requestId: run.id });
      return run.id;
    };

    const seen: Record<string, string | undefined> = {};
    const told = await timeOut(sleep(1500) + press1);
    await Bun.sleep(2000);
    seen["timeout, asleep"] = await clicks();
    await timeOut(busy(2000) + press1);
    await Bun.sleep(2500);
    seen["timeout, a click under way"] = await clicks();
    // Page events reach a listener from outside the script that set it.
    await timeOut(`page.on("request", () => page.locator("button").click());` + sleep(1500));
    await agent.tool("execute", { task: "stopped", code: `await page.evaluate(() => fetch("/hello").then(r => r.text()))` });
    await Bun.sleep(1000);
    seen["timeout, a listener"] = await clicks();
    // Bun runs these callbacks outside the script's async context.
    await timeOut(`const late = AbortSignal.timeout(1500), { port1, port2 } = new MessageChannel();
      late.addEventListener("abort", () => page.locator("button").click());
      AbortSignal.timeout(1500).onabort = () => context.pages()[0].mouse.click(9, 9);
      port1.onmessage = () => { port1.close(); ref("e1").page().click("button"); };
      setTimeout(() => port2.postMessage(1), 1500);` + sleep(1500));
    await Bun.sleep(2000);
    seen["timeout, callbacks outside the script"] = await clicks();
    // A loop that catches everything would hold up every task's calls if a stopped script's steps failed at once.
    await within(timeOut("for (;;) try { await page.evaluate(() => 1) } catch {}"), "the loop that catches");
    seen["timeout, a loop that catches"] = await within(clicks(), "a call beside a stopped loop");
    for (const wait of [`page.waitForURL("**/never"`, `page.waitForEvent("popup"`, `page.waitForResponse("**/never"`, `context.waitForEvent("page"`]) {
      await timeOut(`globalThis.turns = 0; for (;;) { turns++; await ${wait}, { timeout: 20 }).catch(() => {}) }`);
      const turned = await agent.tool("execute", { task: "stopped", code: `const before = turns; ${sleep(500)} return before > 1 ? turns - before : "never ran"` });
      seen[`timeout, a loop on ${wait}`] = turned.text.split("\n")[0];
    }

    const asleep = await cancel(sleep(1500) + press1);
    await Bun.sleep(2000);
    seen["cancel, asleep"] = await clicks();
    const under = await cancel(busy(2000) + press1);
    await Bun.sleep(2500);
    seen["cancel, a click under way"] = await clicks();
    expect(seen).toEqual(Object.fromEntries(Object.keys(seen).map(name => [name, "value: 0"])));
    expect(told).toContain("so it was stopped, and nothing it does from here reaches the page");
    expect(agent.answered.has(asleep) || agent.answered.has(under)).toBe(false);

    expect((await agent.tool("execute", { task: "stopped", code: countClicks + press1 + "return await page.evaluate(() => clicks)" })).text).toStartWith("value: 1\n");
    expect((await agent.tool("task_end", { task: "stopped" })).isError).toBe(false);
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
});

test("two tasks run code at once and one runs out of time, which stops that one alone", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    for (const task of ["cut", "beside"]) {
      await startOn(agent, task, "/compose");
      await agent.tool("execute", { task, code: countClicks });
    }
    const loop = (name: string, more = "true") => `globalThis.${name} = 0; while (${more}) { ${press1} ${name}++ }`;
    const cut = agent.tool("execute", { task: "cut", code: loop("cutTurns"), timeout_ms: 1000 });
    // This one goes on until it has turned 5 times past the other's stop.
    const beside = agent.begin("execute", { task: "beside", code: loop("besideTurns", "!globalThis.stopAt || besideTurns < stopAt") + " return besideTurns >= stopAt" });
    expect((await cut).text).toStartWith("timeout: the code ran past 1000 ms");
    const clicks = async () => (await agent.tool("execute", { task: "cut", code: "return await page.evaluate(() => clicks)" })).text.split("\n")[0];
    const landed = await clicks();
    await agent.tool("execute", { task: "cut", code: "globalThis.stopAt = besideTurns + 5" });
    expect((await within(beside.reply, "the task beside")).text).toStartWith("value: true\n");
    expect(landed).toMatch(/^value: [1-9]/);
    expect(await clicks()).toBe(landed);
    for (const task of ["cut", "beside"]) expect((await agent.tool("task_end", { task })).isError).toBe(false);
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
});

test("a stopped script leaves the pointer, the held button and the current page as they were, and every result names a button still down", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    await startOn(agent, "holding", "/compose");
    const execute = (code: string, more: object = {}) => agent.tool("execute", { task: "holding", code, ...more });
    const cancel = async (code: string) => {
      const run = agent.begin("execute", { task: "holding", code });
      run.reply.catch(() => {});
      await Bun.sleep(700);
      agent.notify("notifications/cancelled", { requestId: run.id });
    };
    const lift = (button = "left", page = "p1") => `use("${page}").mouse.up({ button: "${button}" })`;
    const down = (button = "left", page = "p1") => `\n  ${page} still has the ${button} mouse button down, so let go with ${lift(button, page)}`;
    const trail = `await page.evaluate(() => { window.trail = []; for (const type of ["mousedown", "mouseup"]) addEventListener(type, e => trail.push([type, e.button, e.clientX, e.clientY].join(" ")), true) });`;
    const letGo = "await page.mouse.up(); return await page.evaluate(() => trail.splice(0).join())";

    expect((await execute(`${trail} await page.mouse.move(40, 40); await page.mouse.down()`)).text).toContain(down());
    const late = await execute(sleep(700) + "await page.mouse.click(300, 300)", { timeout_ms: 300 });
    expect(late.text).toStartWith("timeout: ");
    expect(late.text).toContain(down());
    await Bun.sleep(1000);
    const up = await execute(letGo);
    expect(up.text).toStartWith("value: mousedown 0 40 40,mouseup 0 40 40\n");
    expect(up.text).not.toContain("still has the");

    await cancel("await page.mouse.move(50, 50); await page.mouse.down();" + sleep(1500));
    expect((await execute("return 1")).text).toContain(down());
    expect((await execute(letGo)).text).toStartWith("value: mousedown 0 50 50,mouseup 0 50 50\n");
    await cancel(`await page.locator("button").dragTo(page.locator("nav"))`);
    expect((await execute("return 1")).text).toContain(down());
    expect((await execute(letGo)).text).toMatch(/^value: mousedown 0 (\S+ \S+),mouseup 0 \1\n/);

    // The page takes 2 s over the press, so the right button is still down when the time runs out.
    const pressed = await execute(`await page.evaluate(() => addEventListener("mousedown", () => { const end = Date.now() + 2000; while (Date.now() < end); }, { once: true }));
      await page.mouse.click(60, 60, { button: "right" })`, { timeout_ms: 700 });
    expect(pressed.text).toStartWith("timeout: ");
    expect(pressed.text).toContain(down("right"));
    const right = await execute(letGo);
    expect(right.text).toStartWith("value: mousedown 2 60 60,mouseup 2 60 60\n");
    expect(right.text).not.toContain("still has the");

    expect((await execute("await context.newPage()", { timeout_ms: 1 })).text).toStartWith("timeout: ");
    await hush.waitFor("the page the stopped script opened", s => onTask(s, "holding").pages.length === 2);
    const pages = await execute("return pages().map(page => page.id + ' ' + page.current).join()");
    expect(pages.text).toStartWith("value: p1 true,p2 false\npage p1: ");

    const both = await execute(`await page.mouse.move(70, 70); await page.mouse.down(); await page.mouse.down({ button: "right" })`);
    expect(both.text).toContain(down() + down("right"));
    const one = await execute(`await page.mouse.click(70, 70, { button: "right" })`);
    expect(one.text).toContain(down());
    expect(one.text).not.toContain(down("right"));
    const other = await execute(`await use("p2").mouse.down()`);
    expect(other.text).toStartWith("page p2: ");
    expect(other.text).toContain(down() + down("left", "p2"));
    const lifted = await execute(`await ${lift()}; return await use("p1").evaluate(() => trail.splice(0).at(-1))`);
    expect(lifted.text).toStartWith("value: mouseup 0 70 70\npage p1: ");
    expect(lifted.text).not.toContain(down());
    expect(lifted.text).toContain(down("left", "p2"));
    expect((await execute(`await use("p2").close()`)).text).not.toContain("still has the");
    expect((await agent.tool("task_end", { task: "holding" })).isError).toBe(false);
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
});

test("the time a dialog holds a script doesn't count against its timeout, and the rest of the script still has one", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    await startOn(agent, "clocked", "/ask");
    const ask = (rest: string) => agent.tool("execute", { task: "clocked", timeout_ms: 1500,
      code: `await page.click("#ask"); ${rest} return await page.title()` });
    const answer = () => agent.tool("dialog", { task: "clocked", accept: true });
    expect((await ask("")).text).toStartWith("paused: ");
    await Bun.sleep(2000);
    expect((await answer()).text).toStartWith("value: answer true\n");

    expect((await ask(sleep(4000))).text).toStartWith("paused: ");
    expect((await answer()).text).toStartWith("timeout: the code ran past 1500 ms");

    // Nobody answers this one, so Hush dismisses it after 3 s and the rest runs out of time with no call to tell.
    expect((await ask(sleep(4000))).text).toStartWith("paused: ");
    await Bun.sleep(3000 + 1500 + 800);
    expect((await agent.tool("events", { task: "clocked" })).text).toContain("the paused code failed: the code ran past 1500 ms");
    expect((await agent.tool("task_end", { task: "clocked" })).isError).toBe(false);
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
});

test("a cancelled call stops waiting, sends no response, and its handoff stays on the user's screen", async () => {
  const agent = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    await startOn(agent, "quit", "/compose");
    await take("quit");
    const run = agent.begin("execute", { task: "quit", code: "await page.evaluate(() => { document.title = 'ran' })" });
    run.reply.catch(() => {});
    await waits("quit");
    agent.notify("notifications/cancelled", { requestId: run.id });
    await hush.waitFor("the orange gone", s => onTask(s, "quit").waiting === false);
    await press("quit");
    await hush.waitFor("the toast", s => s.toast?.shown && s.toast.text === "Claude isn't waiting on this page");
    await Bun.sleep(500);
    expect(agent.answered.has(run.id)).toBe(false);
    expect(onTask(await hush.state(), "quit").pages[0].title).toBe("Compose");

    const mark = "await page.evaluate(() => { document.title = 'ran' })";
    const read = "return await page.title()";
    // A stopped Hush holds its answer until the call is cancelled, so the hand back arrives for nobody.
    process.kill(hush.pid, "SIGSTOP");
    try {
      const lost = agent.begin("execute", { task: "quit", code: mark });
      lost.reply.catch(() => {});
      await Bun.sleep(500);
      agent.notify("notifications/cancelled", { requestId: lost.id });
      await Bun.sleep(500);
    } finally {
      process.kill(hush.pid, "SIGCONT");
    }
    expect((await agent.tool("execute", { task: "quit", code: mark })).text).toStartWith(`${handedBack}, so nothing ran\n`);
    expect((await agent.tool("execute", { task: "quit", code: read })).text).toStartWith("value: Compose\n");

    // A cancelled script that runs on must not ask for the hand back, since nothing would read the answer.
    const asleep = agent.begin("execute", { task: "quit", code: `await page.evaluate(() => { document.title = 'asleep' });
await new Promise(r => setTimeout(r, 5000));
${mark}` });
    asleep.reply.catch(() => {});
    await hush.waitFor("the script asleep", s => onTask(s, "quit").pages[0].title === "asleep");
    const woken = Bun.sleep(5500);
    agent.notify("notifications/cancelled", { requestId: asleep.id });
    await take("quit");
    await press("quit");
    await woken;
    expect((await agent.tool("execute", { task: "quit", code: mark })).text).toStartWith(handedBack);
    expect((await agent.tool("execute", { task: "quit", code: read })).text).toStartWith("value: asleep\n");

    const handoff = agent.begin("handoff", { task: "quit", message: "Sign in to the portal." });
    handoff.reply.catch(() => {});
    await hush.waitFor("the handoff", s => onTask(s, "quit").reason === "handoff");
    agent.notify("notifications/cancelled", { requestId: handoff.id });
    await Bun.sleep(500);
    expect(agent.answered.has(handoff.id)).toBe(false);
    const asked = onTask(await hush.state(), "quit");
    expect(asked).toMatchObject({ reason: "handoff", handoff: "Sign in to the portal." });
    await hush.panel("quit").open();
    await hush.panel("quit").click(...center(onTask(await hush.state(), "quit").card.bar.done));
    await hush.waitFor("the handoff done", s => onTask(s, "quit").reason === null);
    // No call took the answer, so it waits for the agent as an event.
    expect((await agent.tool("events", { task: "quit" })).text).toContain("the user finished the handoff, so the task runs again");
    expect(await agent.close()).toBe(0);
    expect(agent.stderr).toBe("");
  } finally {
    agent.kill();
  }
  await hush.call("task.end", { name: "quit" });
});

test("the user's alert stayed up through all of it, and Hush quits clean", async () => {
  expect(await userTab()).toEqual({ sheet: true, title: alertTitle });
  expect(existsSync(join(hush.dir, "tasks/form/task.json"))).toBe(true);
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

describe("who connects", () => {
  test("Hush names each connection by the program and script behind it before its first reply", async () => {
    const hush = await Hush.launch("callers", { cdp: false });
    try {
      const [harness] = (await hush.call("debug.state")).callers;
      // This process runs as `bun test`, so its first argument is a word and names no script.
      expect(harness).toMatchObject({ client: 1, script: "inline", path: null, host: "bun", storable: false });

      writeFileSync(join(hush.dir, "caller.ts"), `require("node:net").connect(${JSON.stringify(join(hush.dir, "control.sock"))});`);
      const script = Bun.spawn([process.execPath, join(hush.dir, "caller.ts")]);
      try {
        const { callers } = await hush.waitFor("the script's connection read", s => s.callers.length === 2);
        expect(callers[1]).toMatchObject({ client: 2, script: "file", path: realpathSync(join(hush.dir, "caller.ts")), host: "bun" });
        expect(callers[1].name).toStartWith("caller.ts");
      } finally {
        script.kill();
      }
      await hush.waitFor("the script's connection gone", s => s.callers.length === 1);

      const copy = join(hush.dir, "bun");
      copyFileSync(process.execPath, copy, constants.COPYFILE_FICLONE);
      expect(Bun.spawnSync(["codesign", "--force", "--sign", "-", copy]).exitCode).toBe(0);
      const driver = join(hush.dir, "driver");
      copyFileSync(copy, driver, constants.COPYFILE_FICLONE);
      const start = join(hush.dir, "start.ts");
      writeFileSync(start, `process.exit(await Bun.spawn([${JSON.stringify(process.execPath)}, ...process.argv.slice(2)], { stdio: ["inherit", "inherit", "inherit"] }).exited);`);
      // Mcp.start runs whichever bun is first on PATH, so this one becomes the driver and starts the agent under it.
      mkdirSync(join(hush.dir, "driven"));
      writeFileSync(join(hush.dir, "driven/bun"), `#!/bin/sh\nexec "${driver}" "${start}" "$@"\n`, { mode: 0o755 });
      const agent = await Mcp.start(join(hush.dir, "control.sock"), { PATH: `${join(hush.dir, "driven")}:${process.env.PATH}` });
      try {
        await agent.tool("spaces_list", {});
        const { callers } = await hush.call("debug.state");
        expect(callers).toHaveLength(2);
        expect(callers[1]).toMatchObject({ client: 3, name: "driver", script: "agent", path: null, host: "bun", driver: "program", storable: true });
        expect(await agent.close()).toBe(0);
      } finally {
        agent.kill();
      }
      await hush.waitFor("the closed connection gone", s => s.callers.length === 1);

      // Another signer's bun can run anything, so the agent's path in its arguments proves nothing.
      const impostor = await Mcp.start(join(hush.dir, "control.sock"), { PATH: `${hush.dir}:${process.env.PATH}` });
      try {
        await impostor.tool("spaces_list", {});
        expect((await hush.call("debug.state")).callers[1]).toMatchObject({ client: 4, name: "bun", script: null, host: null, driver: "program" });
      } finally {
        impostor.kill();
      }

      const { unknownCallers } = await hush.call("debug.state");
      expect(unknownCallers).toBe(0);
      // A stopped Hush accepts the connection only after the program that made it has ended.
      process.kill(hush.pid, "SIGSTOP");
      try {
        const gone = `require("node:net").connect(${JSON.stringify(join(hush.dir, "control.sock"))}, () => process.exit(7))`;
        expect(Bun.spawnSync([process.execPath, "-e", gone]).exitCode).toBe(7);
      } finally {
        process.kill(hush.pid, "SIGCONT");
      }
      await hush.waitFor("the program that ended counted", s => s.unknownCallers === 1);
      expect(hush.log()).toContain("control client 5 ended, changed or took too long before Hush could read which program it is");
      expectQuit(await hush.quit());
    } finally {
      if (hush.alive()) await hush.quit();
    }
    hush.dropProfile();
  });

  test("a page's answer nested too deep, holding itself or growing too large fails its step by name, NaN and Infinity come back as null, and the next step still answers", async () => {
    const hush = await Hush.launch("deep", { cdp: false });
    const agent = await Mcp.start(join(hush.dir, "control.sock"));
    try {
      await agent.tool("task_start", { name: "deep", space: "general", allow: ["127.0.0.1"] });
      const nested = (depth: number) => ({ task: "deep", code: `return await page.evaluate(() => {
        let value = 1;
        for (let level = 0; level < ${depth}; level++) value = { a: value };
        return value;
      })` });
      const tooDeep = "code_failed: too_deep: the page's answer nests more than 63 levels deep or holds itself";
      expect((await agent.tool("execute", nested(200))).text).toStartWith(tooDeep);
      const loop = await agent.tool("execute", { task: "deep", code: "return await page.evaluate(() => { const a = {}; a.self = a; return a; })" });
      expect(loop.text).toStartWith(tooDeep);
      const shared = await agent.tool("execute", { task: "deep", code: "return await page.evaluate(() => { let v = {}; for (let i = 0; i < 26; i++) v = { a: v, b: v }; return v; })" });
      expect(shared.text).toStartWith("code_failed: too_large: the page's answer holds more than 100000 values or 12 million characters");
      const endless = await agent.tool("execute", { task: "deep", code: `const read = [];
        for (const n of ["NaN", "Infinity", "-Infinity", "({ a: NaN, b: [Infinity, -Infinity, 1] })"]) read.push(await page.evaluate(n));
        return read` });
      expect(endless.text).toStartWith(`value: [null,null,null,{"a":null,"b":[null,null,1]}]\n`);
      const next = await agent.tool("execute", nested(3));
      expect(next.isError).toBe(false);
      expect(next.text).toStartWith(`value: {"a":{"a":{"a":1}}}\n`);
      expect(await agent.close()).toBe(0);
      expectQuit(await hush.quit());
    } finally {
      agent.kill();
      if (hush.alive()) await hush.quit();
    }
    hush.dropProfile();
  });
});
