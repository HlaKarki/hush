import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, macprobe, repo } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { cover, drawn, occlusionArgs, settled } from "../lib/frames";
import { center, row } from "../lib/sidebar";

// S17 tab sleep: a tab the user hasn't looked at for --hush-sleep-after seconds drops its renderer,
// a click wakes it where it was with its sessionStorage, its copy loads, and a tab holding unsent text stays awake.
// A fake claude reads a sleeping tab, so the read's wake and the sleep at the turn's end keep the sessionStorage too.
// A held restore shows that the woken view's first load waits for it, from its history state or its address.
const fixtures = serveFixtures();
const fake = join(repo, "verify/.build/fake-claude");
mkdirSync(join(repo, "verify/.build"), { recursive: true });
// Hush runs claude by path, so a wrapper hands the fake to this bun.
writeFileSync(fake, `#!/bin/sh\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
chmodSync(fake, 0o755);
let hush: Hush;

beforeAll(async () => {
  // --hush-restored-awake keeps a relaunch's tabs from sleeping, so this runs without it.
  hush = await Hush.launch("sleep", { cdp: false, args: [...occlusionArgs, "--hush-claude", fake, "--hush-url", fixtures.url("/hello"), "--hush-sleep-after", "1"] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
  writeFileSync(join(hush.dir, "claude-settings.json"), JSON.stringify({ model: "claude-test-model" }));
  await cover(hush, false);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const tab = (s: any, title: string) => open(s).find(t => t.title === title);

async function show(title: string) {
  const s = await hush.state();
  await hush.click(...center(row(s, tab(s, title).id).frame));
  return hush.waitFor(`${title} on screen`, s => s.page?.title === title && !s.page.loading);
}

// WebKit stops drawing a page whose window is covered, which saves battery while the user works in another app.
test("the shown tab draws while its window shows, stops while the window is covered, and draws again once it shows", async () => {
  const shown = { tab: (await hush.state()).tabs.general.active as string };
  expect((await hush.call("debug.agentLeft", shown) as any).occlusion).toBe(true);
  const before = await drawn(hush, shown);
  expect(before.visibility).toBe("visible");
  expect(before.frames).toBeGreaterThan(5);
  await cover(hush, true);
  await settled(hush, shown, "hidden");
  expect(await drawn(hush, shown)).toEqual({ frames: 0, visibility: "hidden" });
  await cover(hush, false);
  const again = await drawn(hush, shown);
  expect(again.visibility).toBe("visible");
  expect(again.frames).toBeGreaterThan(5);
});

test("a hidden tab sleeps, the shown one stays awake, and a click wakes it with its history", async () => {
  await hush.open(fixtures.url("/second"));
  await hush.waitFor("Second in the start tab", s => s.page?.title === "Second");
  await hush.newTab(fixtures.url("/third"));
  const asleep = await hush.waitFor("Second asleep", s => tab(s, "Second")?.life === "discarded");
  expect(tab(asleep, "Third").life).toBe("alive");
  await Bun.sleep(2000);
  expect(tab(await hush.state(), "Third").life).toBe("alive");

  await show("Second");
  // The reload starts a moment after the tab shows, so wait for the wake itself.
  const woke = await hush.waitFor("Second awake", s => tab(s, "Second")?.life === "alive" && s.page?.title === "Second" && !s.page.loading);
  expect(woke.page).toMatchObject({ url: fixtures.url("/second"), canGoBack: true });
  // A woken page that lost its view still reports visible, so the capture is what proves it draws.
  await hush.capture("woken-tab");

  await show("Third");
  await hush.waitFor("Second hidden again", s => s.pages.some((p: any) => p.title === "Second" && p.visibility === "hidden"));
  const slept = await hush.waitFor("Second asleep again", s => tab(s, "Second")?.life === "discarded");

  const source = tab(slept, "Second").id;
  await hush.menu(...center(row(slept, source).frame), "Duplicate Tab");
  // WebKit's copy loads the sleeping tab's saved state, which a history load takes from the cache with no request.
  const copy = await hush.waitFor("the copy loaded", s =>
    s.tabs.general.active !== source && s.page?.title === "Second" && !s.page.loading);
  expect(copy.page.canGoBack).toBe(true);
  expect(open(copy).find(t => t.id === source).life).toBe("discarded");
});

// Hush asks a page what it holds before the page sleeps, and a page stuck in a request answers late, so its tab can be taken in between.
for (const [who, take] of [
  ["the user opens", async (at: [number, number], id: string) => {
    await hush.click(...at);
    await hush.waitFor("the tab open", s => s.tabs.general.active === id);
  }],
  ["the user lends to Claude", (at: [number, number]) => hush.menu(...at, "Lend to Claude")],
] as const) {
  test(`a tab ${who} while it falls asleep stays awake`, async () => {
    const url = fixtures.url(`/second?${encodeURIComponent(who)}`);
    await hush.newTab(fixtures.url("/third"));
    const over = (await hush.waitFor("the other tab", s => s.page?.title === "Third" && !s.page.loading)).tabs.general.active;
    await hush.newTab(url);
    const id = (await hush.waitFor("the tab", s => s.page?.url === url && !s.page.loading)).tabs.general.active;
    const page = await hush.waitForPage("its page", p => p.url() === url);
    const asked = fixtures.held();
    await page.evaluate(() => { setTimeout(() => { const ask = new XMLHttpRequest(); ask.open("GET", "/held", false); ask.send(); }, 0); });
    await hush.waitFor("the page stuck in its request", () => fixtures.held() > asked);
    await hush.click(...center(row(await hush.state(), over).frame));
    const hidden = await hush.waitFor("the other tab over it", s => s.tabs.general.active === over);
    await hush.call("debug.hiddenFor", { tab: id, seconds: 60 });
    const at = center(row(hidden, id).frame);
    await take(at, id);
    fixtures.release();
    await Bun.sleep(700);
    const after = await hush.state();
    if (after.lends.length) await hush.menu(...at, "Stop Lending");
    expect(open(after).find(t => t.id === id).life).toBe("alive");
  });
}

// Only a hidden tab sleeps, so a second tab covers the session tab before its sleep.
async function sessionAsleep(name: string) {
  const url = fixtures.url(`/session?${name}`);
  await hush.newTab(url);
  const made = await hush.waitFor(`the ${name} session tab`, s => s.page?.url === url && / load 1$/.test(s.page.title) && !s.page.loading);
  const id = made.tabs.general.active as string;
  const token = /^Session new ([a-z0-9]+) load 1$/.exec(made.page.title)![1]!;
  await hush.newTab(fixtures.url(`/second?${name}`));
  await hush.waitFor("a tab over it", s => s.tabs.general.active !== id && s.page?.title === "Second" && !s.page.loading);
  await hush.call("debug.sleep", { tab: id });
  await hush.waitFor(`the ${name} session tab asleep`, s => open(s).find(t => t.id === id)?.life === "discarded");
  return { id, token };
}

// A sleeping tab shows its last title until its page runs again, so the wait is for a title the woken page set.
async function showSession(id: string) {
  const s = await hush.state();
  const before = open(s).find(t => t.id === id).title;
  await hush.click(...center(row(s, id).frame));
  const woke = await hush.waitFor("the session tab awake", s => s.tabs.general.active === id &&
    /^Session (kept|new) /.test(s.page?.title ?? "") && s.page.title !== before && !s.page.loading);
  return woke.page.title as string;
}

// WebKit's restore answers in about 9 ms and beats the woken view's first load by chance, so it is held back past that load.
async function holdRestores(ms: number, state = true) {
  await hush.call("debug.holdRestore", { ms, state });
}

// The page picks a new token when it finds none, so a woken page that lost its sessionStorage names another one.
test("a tab that sleeps keeps its sessionStorage when it shows again", async () => {
  const { id, token } = await sessionAsleep("show");
  await holdRestores(500);
  try {
    expect(await showSession(id)).toBe(`Session kept ${token} load 2`);
  } finally {
    await holdRestores(0);
  }
});

// WebKit can sleep a tab with no interactionState, which then wakes by its address.
test("a tab whose sleep kept no history state keeps its sessionStorage when it shows again", async () => {
  await holdRestores(500, false);
  try {
    const { id, token } = await sessionAsleep("address");
    expect(hush.log()).toContain(" with no state to wake from");
    expect(await showSession(id)).toBe(`Session kept ${token} load 2`);
  } finally {
    await holdRestores(0);
  }
});

test("a tab a read wakes keeps its sessionStorage, and keeps it again through the sleep at the turn's end", async () => {
  const { id, token } = await sessionAsleep("read");
  let s = await hush.state();
  await hush.click(...center(row(s, id).frame), "left", 1, ["cmd"]);
  s = await hush.waitFor("the session row picked", s => s.sidebar.rows.find((r: any) => r.id === id)?.picked);
  await hush.menu(...center(row(s, id).frame), "Ask Claude About 2 Tabs");
  await hush.waitFor("two chips", s => s.answerCard.open && s.answerCard.chips.length === 2 && s.answerCard.inField);
  await hush.type("read");
  await hush.key("return");
  s = await hush.waitFor("the turn with its read", s => s.answerCard.run != null &&
    s.runs.find((r: any) => r.name === s.answerCard.run)?.reads.length === 1);
  const chat = s.answerCard.run;
  const lend = s.runs.find((r: any) => r.name === chat).reads[0].lend;
  const dir = join(hush.dir, "ask", chat.split(":")[1]);
  const seen = () => existsSync(join(dir, "read.json")) ? JSON.parse(readFileSync(join(dir, "read.json"), "utf8")) : {};
  for (let i = 0; i < 200 && !existsSync(join(dir, "argv.json")); i++) await Bun.sleep(50);
  writeFileSync(join(dir, "go"), "");
  for (let i = 0; i < 300 && seen()[lend] == null; i++) await Bun.sleep(50);
  expect(/(kept|new) [a-z0-9]+ load \d+(?= in sessionStorage)/.exec(seen()[lend] ?? "")?.[0]).toBe(`kept ${token} load 2`);
  for (let i = 0; i < 300 && seen().refused == null; i++) await Bun.sleep(50);
  writeFileSync(join(dir, "go"), "");
  // The turn's end puts the tab it woke back to sleep, and that sleep keeps the storage the read's wake gave back.
  await hush.waitFor("the turn done and the session tab asleep again", s => s.runs.find((r: any) => r.name === chat)?.state === "done" &&
    s.lends.length === 0 && open(s).find(t => t.id === id)?.life === "discarded");
  expect(await showSession(id)).toBe(`Session kept ${token} load 3`);
});

// Synthetic keys stop reaching a page while the screen is locked.
const locked = macprobe("trusted").locked;
if (locked) console.log("skipping the draft check: the screen is locked");

test.skipIf(locked)("a tab with unsent text in a field stays awake", async () => {
  const before = open(await hush.state()).length;
  await hush.newTab(fixtures.url("/hello?named=createTreeWalker"));
  const typing = await hush.waitFor("Hello shown", s => open(s).length === before + 1 && s.page?.title === "Hello" && !s.page.loading);
  const draft = typing.tabs.general.active;
  await hush.type("half a reply");
  await hush.newTab(fixtures.url("/third"));
  await hush.waitFor("Third shown", s => s.tabs.general.active !== draft && s.page?.title === "Third");
  await Bun.sleep(3000);
  expect(open(await hush.state()).find(t => t.id === draft).life).toBe("alive");
});

// Without --hush-sleep-after the policy's own limits run: an open tab sleeps at an hour and a pinned one at four, at 10
// minutes and an hour under warning, and at one minute and 10 under critical. debug.hiddenFor ages a hidden page instead of waiting.
test("memory pressure makes hidden tabs sleep sooner, and a pinned tab outlasts an open one", async () => {
  const policy = await Hush.launch("sleep-mem", { cdp: false, args: [...occlusionArgs, "--hush-url", fixtures.url("/hello")] });
  try {
    const pages = (s: any) => [...s.tabs.general.pinned, ...s.tabs.general.open] as any[];
    const by = (s: any, title: string) => pages(s).find(t => t.title === title);
    const age = (title: string, seconds: number, s: any) => policy.call("debug.hiddenFor", { tab: by(s, title).id, seconds });
    await policy.waitFor("the start tab", s => s.page?.title === "Hello");
    await policy.newTab(fixtures.url("/second"));
    await policy.waitFor("Second shown", s => s.page?.title === "Second" && !s.page.loading);
    await policy.key("d", "cmd", "shift");
    await policy.waitFor("Second pinned", s => s.tabs.general.pinned.length === 1);
    await policy.newTab(fixtures.url("/third"));
    let s = await policy.waitFor("Third shown", s => s.page?.title === "Third" && !s.page.loading);

    await age("Hello", 4000, s);
    await age("Second", 4000, s);
    await policy.waitFor("the open tab asleep past an hour", s => by(s, "Hello")?.life === "discarded");
    await Bun.sleep(1500);
    expect(by(await policy.state(), "Second").life).toBe("alive");

    await age("Second", 700, s);
    await Bun.sleep(1500);
    expect(by(await policy.state(), "Second").life).toBe("alive");
    await policy.call("debug.pressure", { level: "warning" });
    await policy.waitFor("the pinned tab asleep at warning", s => by(s, "Second")?.life === "discarded");
    expect(policy.log()).toContain("memory pressure warning, hidden tabs due: 1");

    await policy.newTab(fixtures.url("/hello?again"));
    await policy.waitFor("a new tab shown", s => s.page?.url === fixtures.url("/hello?again") && !s.page.loading);
    await policy.newTab(fixtures.url("/third?again"));
    s = await policy.waitFor("a tab over it", s => s.page?.url === fixtures.url("/third?again") && !s.page.loading);
    const fresh = pages(s).find(t => t.url === fixtures.url("/hello?again"));
    await policy.call("debug.hiddenFor", { tab: fresh.id, seconds: 90 });
    await Bun.sleep(1500);
    expect(pages(await policy.state()).find(t => t.id === fresh.id).life).toBe("alive");
    await policy.call("debug.pressure", { level: "critical" });
    await policy.waitFor("the tab asleep at critical", s => pages(s).find(t => t.id === fresh.id)?.life === "discarded");
    await policy.call("debug.pressure", { level: "normal" });
  } finally {
    expectQuit(await policy.quit());
    policy.dropProfile();
  }
}, 60000);
