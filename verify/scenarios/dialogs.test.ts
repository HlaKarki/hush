import { afterAll, afterEach, beforeAll, describe, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { mkdirSync, realpathSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// S5: a dialog never freezes a page. On the user's tab it shows inside the card, in Hush's own dialog, and keys and clicks
// answer it, and an HTTP sign-in is one too. No window sheet takes the keyboard, so the sidebar and Ctrl+Tab still leave
// the tab.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  // 127.0.0.1 counts as a secure origin, so a made up name shows the sheet an http site gets.
  hush = await Hush.launch("dialogs", { cdp: false, args: ["--host-resolver-rules=MAP staging.test 127.0.0.1"] });
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

async function sheetFor(path: string) {
  await hush.open(fixtures.url(path));
  const state = await hush.waitFor(`a dialog on ${path}`, s => s.sheet !== null, 5000);
  expect(state.nativeSheet).toBe(false);
  return state.sheet;
}

// The answered dialog leaves the window with the keyboard, so the page takes it back.
async function settlesOn(title: string) {
  const state = await hush.waitFor(`title "${title}"`, s => s.page?.title === title, 5000);
  expect(state.sheet).toBeNull();
  expect(state.responder.inPage).toBe(true);
}

test("alert() shows a sheet and Return lets the page carry on", async () => {
  await hush.call("debug.motion", { clear: true });
  const sheet = await sheetFor("/alert");
  expect(sheet).toMatchObject({ kind: "alert", message: "hi", buttons: ["OK"], keys: ["↩"] });
  // A dialog shows up without the user pressing anything, so its panel grows in the way a Peek's card does.
  expect((await hush.state()).motion.filter((m: any) => m.view === "dialog")).toEqual([{ view: "dialog", kind: "enter", duration: 0.2, scale: 0.97, reduced: false }]);
  await hush.capture("alert-sheet");
  // A toast shows at the top center too, so one that comes while the dialog is up starts 8 pt under its panel.
  await hush.key("c", "cmd", "shift");
  const noted = await hush.waitFor("the copy's toast", s => s.toast.shown && s.toast.text === "Copied URL");
  expect(noted.toast.frame.y).toBe(sheet.frame.y + sheet.frame.h + 8);
  await hush.key("return");
  await settlesOn("after alert");
});

test("confirm() answers true on Return and false on Escape", async () => {
  expect(await sheetFor("/confirm")).toMatchObject({ kind: "confirm", message: "ok?", buttons: ["OK", "Cancel"], keys: ["↩", "esc"] });
  await hush.key("return");
  await settlesOn("confirm true");
  // A dialog that comes under a showing toast steps the toast down at once.
  await hush.key("c", "cmd", "shift");
  await hush.waitFor("the copy's toast", s => s.toast.shown && s.toast.text === "Copied URL");
  const again = await sheetFor("/confirm?again");
  const stepped = await hush.state();
  expect(stepped.toast.shown).toBe(true);
  expect(stepped.toast.frame.y).toBe(again.frame.y + again.frame.h + 8);
  await hush.key("escape");
  await settlesOn("confirm false");
});

test("a click on a dialog's button answers it, and a click beside the dialog doesn't", async () => {
  let sheet = await sheetFor("/confirm?outside");
  // The page asked, so only an answer the user means may reach it, and the dimmed page around the dialog isn't one.
  await hush.click(sheet.frame.x + sheet.frame.w / 2, sheet.frame.y + sheet.frame.h + 60);
  await Bun.sleep(300);
  const still = await hush.state();
  expect(still.sheet).toMatchObject({ kind: "confirm", message: "ok?" });
  // WebKit sends a page's title once its parser yields, and the head's confirm holds the parser, so the page shows its address until the answer.
  expect(still.page.title).toBe(fixtures.url("/confirm?outside").replace("http://", ""));
  await hush.click(...center(sheet.buttonFrames[0]));
  await settlesOn("confirm true");

  sheet = await sheetFor("/confirm?cancel");
  await hush.click(...center(sheet.buttonFrames[1]));
  await settlesOn("confirm false");
});

test("prompt() starts with the page's default text and returns what was typed", async () => {
  expect(await sheetFor("/prompt")).toMatchObject({ kind: "prompt", message: "name?", text: "x", typing: 0, keys: ["↩", "esc"] });
  await hush.capture("prompt-sheet");
  await hush.key("a", "cmd");
  await hush.type("sam");
  // What was typed waits with the tab, as the page's question does.
  const tab = (await hush.state()).tabs.general.active;
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("another tab with no sheet", s => s.page?.title === "Hello" && s.sheet === null);
  await hush.key("tab", "ctrl");
  await hush.flags();
  const back = await hush.waitFor("the prompt back with its tab", s => s.tabs.general.active === tab && s.sheet?.kind === "prompt");
  expect(back.sheet.text).toBe("sam");
  await hush.key("return");
  await settlesOn("prompt sam");
});

const signInSheet = (s: any) => s.sheet?.kind === "signIn";
const logCount = (line: string) => hush.log().split("\n").filter(l => l.includes(line)).length;

test("an HTTP sign-in asks in a sheet with two fields, Cancel leaves the site's own 401 page, and the pill marks the site Not Secure", async () => {
  const site = `staging.test:${new URL(fixtures.url("/")).port}`;
  await hush.open(`http://${site}/auth-cancel`);
  const { sheet, nativeSheet } = await hush.waitFor("a sign-in sheet", signInSheet, 5000);
  expect(nativeSheet).toBe(false);
  expect(sheet).toMatchObject({ kind: "signIn", title: `Sign in to ${site}`, text: "", typing: 0,
    message: "This site doesn't use a secure connection, so others on the network can see the password.",
    fields: ["Username", "Password"], buttons: ["Sign In", "Cancel"], keys: ["↩", "esc"] });
  await hush.capture("signin-sheet");
  await hush.key("escape");
  await settlesOn("Unauthorized");

  // The page came over plain http from a named host, so the marker leads the address, and a local page loses the marker.
  const inside = (inner: any, outer: any) =>
    inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.w <= outer.x + outer.w && inner.y + inner.h <= outer.y + outer.h;
  const s = await hush.waitFor("the Not Secure marker", s => s.toolbar.insecure.shown);
  expect(s.toolbar.insecure).toMatchObject({ text: "Not Secure", compact: false,
    label: "This site doesn't use a secure connection, so others on the network can see what you type." });
  expect(inside(s.toolbar.insecure.frame, s.toolbar.pill)).toBe(true);
  expect(s.toolbar.insecure.frame.x).toBe(s.toolbar.pill.x + 6);
  expect(s.toolbar.field.x).toBe(s.toolbar.insecure.frame.x + s.toolbar.insecure.frame.w + 4);
  await hush.capture("not-secure");

  // The toolbar's address has room for both, so the marker keeps its words while the zoom badge ends the address.
  await hush.key("=", "cmd");
  const zoomed = await hush.waitFor("the zoom badge", s => s.toolbar.zoom.shown);
  expect(zoomed.toolbar.insecure).toMatchObject({ shown: true, compact: false, frame: s.toolbar.insecure.frame });
  expect(zoomed.toolbar.zoom.frame.x + zoomed.toolbar.zoom.frame.w).toBe(zoomed.toolbar.pill.x + zoomed.toolbar.pill.w - 6);
  expect(zoomed.toolbar.field.x + zoomed.toolbar.field.w).toBeLessThanOrEqual(zoomed.toolbar.zoom.frame.x);
  await hush.capture("not-secure-zoomed");
  await hush.key("0", "cmd");
  await hush.waitFor("the badge gone at 100%", s => !s.toolbar.zoom.shown && s.toolbar.insecure.shown);
  await hush.open(fixtures.url("/hello"));
  await hush.waitFor("a local page with no marker", s => s.page?.title === "Hello" && !s.toolbar.insecure.shown);
});

test("a page that navigates away takes its sign-in sheet down", async () => {
  await sheetFor("/login-framed");
  await hush.waitFor("the page moved on with no sheet", s => s.page?.title === "Hello" && s.sheet === null, 6000);
});

test("a hidden tab's sign-ins wait for the tab to show, then ask one at a time", async () => {
  const waits = logCount("waits for its tab to show");
  // A hidden tab's timers run late on a loaded Mac, so the page's request starts while its tab shows and the server answers it once the tab hides.
  fixtures.holdPage("/login-two");
  await hush.open(fixtures.url("/login-two"));
  for (const end = Date.now() + 5000; fixtures.pagesHeld() === 0 && Date.now() < end;) await Bun.sleep(25);
  expect(fixtures.pagesHeld()).toBe(1);
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("the new tab", s => s.page?.title === "Hello");
  fixtures.releasePages();
  for (const end = Date.now() + 8000; logCount("waits for its tab to show") < waits + 2 && Date.now() < end;) await Bun.sleep(200);
  expect(logCount("waits for its tab to show")).toBe(waits + 2);
  expect((await hush.state()).sheet).toBeNull();

  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("the first sign-in on the shown tab", s => s.page?.title === "Two sign-ins" && signInSheet(s));
  const cancels = logCount("cancelled");
  await hush.key("escape");
  await hush.waitFor("the second sign-in", s => signInSheet(s) && logCount("cancelled") === cancels + 1);
  await hush.key("escape");
  await hush.waitFor("both answered", s => s.sheet === null && logCount("cancelled") === cancels + 2);
});

// The engine sends a password it took to every later request on the site, so the right one goes in last.
test("Tab moves to the password, a wrong password asks again, and the right one loads the page", async () => {
  await hush.newTab(fixtures.url("/hello?fresh"));
  await hush.waitFor("a fresh tab for the sign-in", s => s.page?.url?.endsWith("?fresh") && !s.page.loading);
  await sheetFor("/auth-right");
  await hush.type("nope");
  await hush.key("tab");
  await hush.type("bad");
  expect((await hush.state()).sheet).toMatchObject({ text: "nope", typing: 1 });
  await hush.key("return");
  const asked = await hush.waitFor("a fresh sheet after the wrong password", s => signInSheet(s) && s.sheet.text === "");

  // The sign-in belongs to its tab, so it leaves with the tab and comes back when the tab shows.
  const tab = asked.tabs.general.active;
  const cancels = logCount("cancelled");
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("another tab with no sheet", s => s.tabs.general.active !== tab && s.sheet === null);
  await hush.key("tab", "ctrl");
  await hush.flags();
  await hush.waitFor("the sign-in back with its tab",
    s => s.tabs.general.active === tab && signInSheet(s) && s.sheet.text === "" && s.sheet.typing === 0);
  const other = asked.sidebar.rows.find((r: any) => r.id !== tab);
  await hush.click(...center(other.frame));
  await hush.waitFor("a sidebar click leaves the sign-in", s => s.tabs.general.active === other.id && s.sheet === null);
  const back = (await hush.state()).sidebar.rows.find((r: any) => r.id === tab);
  await hush.click(...center(back.frame));
  await hush.waitFor("the sign-in back after a sidebar click",
    s => s.tabs.general.active === tab && signInSheet(s) && s.sheet.typing === 0);
  expect(logCount("cancelled")).toBe(cancels);
  await hush.type("s5-user");
  await hush.key("tab");
  await hush.type("s5-pass");
  await hush.key("return");
  await settlesOn("Signed in");
  expect(fixtures.signedIn("/auth-right")).toBe(1);
  expect(hush.log()).not.toContain("s5-pass");
});

test("closing a tab runs its page's pagehide and unload, shown or hidden", async () => {
  const sent = (tag: string) => fixtures.said().filter(line => line.endsWith(`-${tag}`)).sort();
  const ran = (tag: string) => [`pagehide-${tag}`, `unload-${tag}`];
  const ids: Record<string, string> = {};
  for (const tag of ["bye-hidden", "bye-shown"]) {
    await hush.newTab(fixtures.url(`/bye?${tag}`));
    const s = await hush.waitFor(tag, s => s.page?.title === `Bye ${tag}` && !s.page.loading);
    ids[tag] = s.tabs[s.space].active;
  }
  await hush.hover(...center(row(await hush.state(), ids["bye-hidden"]).frame));
  const lit = await hush.waitFor("the hidden row's X", s => row(s, ids["bye-hidden"]).closeShown);
  await hush.click(...center(row(lit, ids["bye-hidden"]).close));
  await hush.waitFor("the hidden tab closed", s => !s.tabs[s.space].open.some((t: any) => t.id === ids["bye-hidden"]));
  await hush.key("w", "cmd");
  for (const end = Date.now() + 5000; (sent("bye-shown").length < 2 || sent("bye-hidden").length < 2) && Date.now() < end;) await Bun.sleep(100);
  expect(sent("bye-shown")).toEqual(ran("bye-shown"));
  expect(sent("bye-hidden")).toEqual(ran("bye-hidden"));
});

describe("on a page the user clicked", () => {
  let withCdp: Hush;

  beforeAll(async () => {
    withCdp = await Hush.launch("dialogs-cdp");
  });

  // A close's ask can land after its test ends, so it never stays up into the next test.
  afterEach(async () => {
    if ((await withCdp.state()).sheet === null) return;
    await withCdp.key("return");
    await withCdp.waitFor("a leftover sheet answered", s => s.sheet === null, 5000);
  });

  afterAll(async () => {
    const quit = await withCdp.quit();
    expectQuit(quit);
    withCdp.dropProfile();
  });

  async function armedUnloadPage(url = fixtures.url("/beforeunload")) {
    await withCdp.open(url);
    await withCdp.waitFor("unload page", s => s.page?.title === "Unload ready" && s.page.url === url && !s.page.loading);
    // A page asks only after a user gesture, and a click from the address field must not reload the page.
    await withCdp.key("l", "cmd");
    await withCdp.waitFor("address focus", s => s.responder.inAddress);
    await withCdp.click(400, 300);
    const armed = await withCdp.waitFor("the page saw the click", s => s.page?.title === "Unload armed");
    expect(armed.sheet).toBeNull();
  }

  test("leaving a page with a beforeunload handler asks first, Stay keeps the page at its address, and Leave navigates", async () => {
    const page = withCdp.page();
    // A listener that never answers stops the harness from dismissing the dialog, so the sheet decides.
    const hold = () => {};
    page.on("dialog", hold);
    try {
      await armedUnloadPage();
      const away = fixtures.url("/second");
      const here = fixtures.url("/beforeunload");
      await withCdp.open(away);
      let { sheet } = await withCdp.waitFor("a beforeunload sheet", s => s.sheet !== null, 5000);
      expect(sheet.kind).toBe("beforeUnload");
      // The ask comes before the navigation starts, so every place that names the page keeps its address until the user answers.
      const asking = await withCdp.state();
      expect(asking.page.url).toBe(here);
      expect(asking.tabs[asking.space].open.find((t: any) => t.id === asking.tabs[asking.space].active)?.url).toBe(here);
      expect(asking.devBar.url).toBe(here);
      await withCdp.key("escape");
      // WebKit keeps the address it was asked to leave for, which the page must not show after Stay.
      await withCdp.waitFor("the page kept after Stay", s => s.sheet === null && s.page?.title === "Unload armed" &&
        s.page.url === fixtures.url("/beforeunload") && !s.page.loading, 5000);
      expect(await page.evaluate(() => location.pathname)).toBe("/beforeunload");

      const ran = fixtures.cacheControl("/unload-ran").length;
      await withCdp.open(away);
      ({ sheet } = await withCdp.waitFor("the second beforeunload sheet", s => s.sheet !== null, 5000));
      expect(sheet.kind).toBe("beforeUnload");
      expect((await withCdp.state()).page.url).toBe(here);
      await withCdp.key("return");
      const state = await withCdp.waitFor(`the second page after Leave`, s => s.page?.title === "Second" && s.page.url === away, 5000);
      expect(state.sheet).toBeNull();
      // WebKit keeps a page's process for its own site and asks itself, so Hush's own run of the handler stays out of it.
      await loadThird();
      expect(fixtures.cacheControl("/unload-ran").length - ran).toBe(1);
    } finally {
      page.off("dialog", hold);
    }
  });

  // WebKit runs no beforeunload handler for a load that moves the page to another site's process, so Hush runs it first.
  const elsewhere = (path: string) => fixtures.url(path).replace("127.0.0.1", "localhost");
  const asks = () => (withCdp.log().match(/ beforeUnload on /g) ?? []).length;

  async function waitUntil(what: string, test: () => boolean, ms: number) {
    const end = performance.now() + ms;
    while (!test()) {
      if (performance.now() > end) throw new Error(`timed out waiting for ${what}`);
      await Bun.sleep(25);
    }
  }

  // A beacon or an ask that comes late lands before a later page finishes loading.
  async function loadThird() {
    await withCdp.open(fixtures.url("/third"));
    await withCdp.waitFor("the third page", s => s.page?.title === "Third" && !s.page.loading, 5000);
  }

  async function leaveOnce(what: string, leave: () => Promise<void>, landed: (s: any) => boolean) {
    const before = asks();
    const ran = fixtures.cacheControl("/unload-ran").length;
    await leave();
    const { sheet } = await withCdp.waitFor(`a beforeunload sheet for ${what}`, s => s.sheet !== null, 5000);
    expect(sheet.kind).toBe("beforeUnload");
    await withCdp.key("return");
    expect((await withCdp.waitFor(`${what} after Leave`, s => s.sheet !== null || landed(s), 5000)).sheet).toBeNull();
    await loadThird();
    expect(asks() - before).toBe(1);
    return fixtures.cacheControl("/unload-ran").length - ran;
  }

  test("a load to another site from a page the user clicked asks once, Stay keeps the page at its address, and Leave runs the page's handler once", async () => {
    const page = withCdp.page();
    const hold = () => {};
    page.on("dialog", hold);
    try {
      const here = fixtures.url("/beforeunload");
      const away = elsewhere("/second");
      await armedUnloadPage();
      const address = (await withCdp.state()).address;
      const before = asks();
      await withCdp.open(away);
      const { sheet } = await withCdp.waitFor("a beforeunload sheet", s => s.sheet !== null, 5000);
      expect(sheet.kind).toBe("beforeUnload");
      expect((await withCdp.state()).page.url).toBe(here);
      await withCdp.key("escape");
      const kept = await withCdp.waitFor("the page kept after Stay", s => s.sheet === null && s.page?.title === "Unload armed" && !s.page.loading, 5000);
      expect([kept.page.url, kept.address, asks() - before]).toEqual([here, address, 1]);
      expect(await page.evaluate(() => location.href)).toBe(here);

      const ran = await leaveOnce("another site", () => withCdp.open(away), s => s.page?.url === away && s.page.title === "Second" && !s.page.loading);
      expect(ran).toBe(1);
    } finally {
      page.off("dialog", hold);
    }
  });

  test("Back to another site from a page the user clicked asks once, and Leave goes back", async () => {
    const page = withCdp.page();
    const hold = () => {};
    page.on("dialog", hold);
    try {
      const back = elsewhere("/second");
      await withCdp.open(back);
      await withCdp.waitFor("the other site's page", s => s.page?.url === back && s.page.title === "Second" && !s.page.loading, 5000);
      await armedUnloadPage(fixtures.url("/beforeunload?named=createEvent"));
      await leaveOnce("Back", () => withCdp.key("[", "cmd"), s => s.page?.url === back && s.page.title === "Second" && !s.page.loading);
    } finally {
      page.off("dialog", hold);
    }
  });

  // A swipe steps through Hush's own Back, so it asks the way Cmd+[ does.
  test("a swipe back to another site from a page the user clicked asks once, Stay keeps the page and its history, and Leave goes back", async () => {
    const page = withCdp.page();
    const hold = () => {};
    page.on("dialog", hold);
    try {
      const here = fixtures.url("/beforeunload");
      const back = elsewhere("/second?swipe");
      await withCdp.open(back);
      await withCdp.waitFor("the other site's page", s => s.page?.url === back && s.page.title === "Second" && !s.page.loading, 5000);
      await armedUnloadPage();
      const swipe = async () => withCdp.swipe(...center((await withCdp.state()).sidebar.card), 300);
      const before = asks();
      await swipe();
      const asking = await withCdp.waitFor("a beforeunload sheet for the swipe", s => s.sheet !== null, 5000);
      expect([asking.sheet.kind, asking.page.url]).toEqual(["beforeUnload", here]);
      await withCdp.key("escape");
      const kept = await withCdp.waitFor("the page kept after Stay", s => s.sheet === null && s.page?.title === "Unload armed" && !s.page.loading, 5000);
      expect([kept.page.url, kept.page.canGoBack, asks() - before]).toEqual([here, true, 1]);
      expect(await page.evaluate(() => location.href)).toBe(here);

      const ran = await leaveOnce("a swipe", swipe, s => s.page?.url === back && s.page.title === "Second" && !s.page.loading);
      expect(ran).toBe(1);
    } finally {
      page.off("dialog", hold);
    }
  });

  // A swipe back must move the view with the address and the title, so each case reads the page itself too.
  test("a swipe back from a page with no handler shows the page it went back to, from another site or its own, clicked or not", async () => {
    const page = withCdp.page();
    for (const [name, back, click] of [["another site", elsewhere("/second?swipe-far"), false], ["another site after a click", elsewhere("/second?swipe-click"), true],
                                       ["its own site", fixtures.url("/second?swipe-near"), false]] as const) {
      await withCdp.open(back);
      await withCdp.waitFor(`the page to go back to from ${name}`, s => s.page?.url === back && s.page.title === "Second" && !s.page.loading, 5000);
      const here = fixtures.url(`/third?${back.split("?")[1]}`);
      await withCdp.open(here);
      await withCdp.waitFor(`the page to swipe from on ${name}`, s => s.page?.url === here && s.page.title === "Third" && !s.page.loading, 5000);
      if (click) await withCdp.click(400, 300);
      await withCdp.swipe(...center((await withCdp.state()).sidebar.card), 300);
      const landed = await withCdp.waitFor(`the address after a swipe back from ${name}`, s => s.page?.url === back && !s.page.loading, 5000);
      expect([name, landed.page.title, landed.sheet]).toEqual([name, "Second", null]);
      for (const end = Date.now() + 2000; Date.now() < end && await page.evaluate(() => location.href) !== back;) await Bun.sleep(50);
      expect([name, await page.evaluate(() => [location.href, document.title])]).toEqual([name, [back, "Second"]]);
    }
  });

  // Hush's own scripts must never count as a click in a page, or a page the user never touched would ask even on its own site.
  test("a page the user never clicked leaves for its own site or another with no ask", async () => {
    const page = withCdp.page();
    const hold = () => {};
    page.on("dialog", hold);
    try {
      const before = asks();
      for (const away of [fixtures.url("/second?unclicked"), elsewhere("/second?unclicked")]) {
        await withCdp.open(fixtures.url("/beforeunload"));
        await withCdp.waitFor("unload page", s => s.page?.url === fixtures.url("/beforeunload") && s.page.title === "Unload ready" && !s.page.loading);
        await withCdp.open(away);
        const s = await withCdp.waitFor(`the page at ${away}`, s => s.sheet !== null || (s.page?.url === away && s.page.title === "Second" && !s.page.loading), 5000);
        expect(s.sheet).toBeNull();
      }
      await loadThird();
      expect(asks() - before).toBe(0);
    } finally {
      page.off("dialog", hold);
    }
  });

  // WebKit keeps the process for a load from one file page to another, so it runs the handler again and asks itself after Hush's ask.
  test("a load from a file page the user clicked to another file page asks once", async () => {
    const page = withCdp.page();
    const hold = () => {};
    page.on("dialog", hold);
    try {
      mkdirSync(join(withCdp.dir, "files"), { recursive: true });
      // A file page's address names the folder without the /tmp link, so the check builds it the same way.
      const dir = realpathSync(join(withCdp.dir, "files"));
      const paint = `<script>new PerformanceObserver(l => { if (document.title === "Unload" && l.getEntries().some(e => e.name === "first-contentful-paint")) document.title = "Unload ready" }).observe({ type: "paint", buffered: true })</script>`;
      writeFileSync(join(dir, "unload.html"), `<title>Unload</title><script>addEventListener("beforeunload", e => { e.preventDefault(); e.returnValue = "" }); addEventListener("mousedown", () => document.title = "Unload armed")</script><p>dirty</p>${paint}`);
      writeFileSync(join(dir, "second.html"), "<title>Second</title><h1>second file</h1>");
      const away = `file://${join(dir, "second.html")}`;
      const again = () => (withCdp.log().match(/asked again for a load the user left for/g) ?? []).length;
      const before = again();
      await armedUnloadPage(`file://${join(dir, "unload.html")}`);
      await leaveOnce("another file", () => withCdp.open(away), s => s.page?.url === away && s.page.title === "Second" && !s.page.loading);
      expect(again() - before).toBe(1);
    } finally {
      page.off("dialog", hold);
    }
  });

  test("a load to another site from a page that doesn't answer lands within 2 s", async () => {
    await withCdp.open(fixtures.url("/hang?ms=15000"));
    await withCdp.waitFor("the hang page", s => s.page?.title === "Hang" && !s.page.loading, 5000);
    const started = fixtures.cacheControl("/hang-started").length;
    await withCdp.key("h");
    await waitUntil("the page busy", () => fixtures.cacheControl("/hang-started").length > started, 5000);
    const away = elsewhere("/second?busy");
    const start = Date.now();
    await withCdp.open(away);
    const s = await withCdp.waitFor("the other site's page", s => s.page?.url === away && s.page.title === "Second" && !s.page.loading, 10000);
    expect(Date.now() - start).toBeLessThan(2000);
    expect([s.sheet, s.crash]).toEqual([null, null]);
    expect(withCdp.log()).toContain("page gave no answer to its beforeunload within 1 s");
  });

  test("a pop-up window's confirm shows in Hush's dialog over its page, and a click on OK answers it", async () => {
    await withCdp.open(fixtures.url("/popup"));
    await withCdp.waitFor("the opener", s => s.page?.title === "Popup");
    const opener = await withCdp.waitForPage("the opener page", p => p.url() === fixtures.url("/popup"));
    const [popup] = await Promise.all([opener.waitForEvent("popup"), opener.click("#window")]);
    popup.on("dialog", () => {});
    await withCdp.waitFor("a popup window", s => s.popups[0]?.title === "Second");
    await popup.evaluate(() => { setTimeout(() => { document.title = "confirm " + confirm("pop?"); }, 0); });
    const s = await withCdp.waitFor("the confirm in the pop-up", s => s.popups[0]?.sheet?.message === "pop?", 5000);
    const { sheet, size, nativeSheet } = s.popups[0];
    expect(nativeSheet).toBe(false);
    expect(s.sheet).toBeNull();
    expect(sheet).toMatchObject({ kind: "confirm", buttons: ["OK", "Cancel"], keys: ["↩", "esc"] });
    expect(sheet.frame.x).toBeGreaterThanOrEqual(16);
    expect(sheet.frame.x + sheet.frame.w).toBeLessThanOrEqual(size.w - 16);
    expect(sheet.frame.y + sheet.frame.h).toBeLessThanOrEqual(size.h - 24);
    await withCdp.popup().capture("popup-confirm");
    await withCdp.popup().click(...center(sheet.buttonFrames[0]));
    await withCdp.waitFor("the pop-up answered true", s => s.popups[0]?.title === "confirm true" && s.popups[0].sheet === null, 5000);
    await Promise.all([popup.waitForEvent("close", { timeout: 5000 }), popup.evaluate(() => window.close())]);
    await withCdp.waitFor("the pop-up gone", s => s.popups.length === 0);
  });

  const openIds = (s: any) => s.tabs[s.space].open.map((t: any) => t.id);

  // A close asks only for the tab the user sees, so each round opens a tab of its own beside the others.
  async function unloadTab(query: string, click = true, path = "/beforeunload") {
    const url = fixtures.url(`${path}?${query}`);
    await withCdp.newTab(url);
    const ready = await withCdp.waitFor("the unload tab", s => s.page?.title === "Unload ready" && s.page.url === url && !s.page.loading);
    const page = await withCdp.waitForPage("the unload tab's page", p => p.url() === url);
    page.on("dialog", () => {});
    if (!click) return { url, id: ready.tabs[ready.space].active, page };
    await withCdp.key("l", "cmd");
    await withCdp.waitFor("address focus", s => s.responder.inAddress);
    await withCdp.click(400, 300);
    const armed = await withCdp.waitFor("the page saw the click", s => s.page?.title === "Unload armed");
    return { url, id: armed.tabs[armed.space].active, page };
  }

  async function closeAsks() {
    await withCdp.key("w", "cmd");
    const { sheet } = await withCdp.waitFor("a beforeunload sheet for Cmd+W", s => s.sheet !== null, 5000);
    expect(sheet.kind).toBe("beforeUnload");
  }

  test("Cmd+W on a page the user clicked asks with the tab still there, and Stay keeps the tab at its page", async () => {
    const before = asks();
    const tab = await unloadTab("stay");
    await closeAsks();
    const asking = await withCdp.state();
    expect([openIds(asking).includes(tab.id), asking.tabs[asking.space].active]).toEqual([true, tab.id]);
    await withCdp.key("escape");
    const kept = await withCdp.waitFor("the sheet gone after Stay", s => s.sheet === null, 5000);
    expect([kept.tabs[kept.space].active, kept.page?.title, kept.page?.url]).toEqual([tab.id, "Unload armed", tab.url]);
    expect(asks() - before).toBe(1);
  });

  test("Leave closes the tab it was asked for, and the engine lets its page go", async () => {
    const before = asks();
    const tab = await unloadTab("leave");
    await closeAsks();
    await withCdp.key("return");
    await withCdp.waitFor("the tab closed after Leave", s => s.sheet === null && !openIds(s).includes(tab.id), 5000);
    expect(asks() - before).toBe(1);
  });

  test("Cmd+Shift+T after a Leave brings the tab back with its history", async () => {
    const before = asks();
    const tab = await unloadTab("back");
    // A same document entry tells the restore, which keeps it, from a fresh load of the address.
    const pushed = tab.url + "&pushed";
    await tab.page.evaluate((url: string) => history.pushState(null, "", url), pushed);
    await withCdp.waitFor("the pushed address", s => s.page?.url === pushed && s.page.canGoBack);
    await closeAsks();
    await withCdp.key("return");
    await withCdp.waitFor("the tab closed after Leave", s => s.sheet === null && !openIds(s).includes(tab.id), 5000);
    await withCdp.key("t", "cmd", "shift");
    // A loaded Mac took over 5 s to end this page's close, and the restore waits for it.
    const back = await withCdp.waitFor("the tab back", s => s.page?.url === pushed && !s.page.loading, 20000);
    expect([back.sheet, back.page.canGoBack]).toEqual([null, true]);
    expect(asks() - before).toBe(1);
  });

  test("Cmd+Shift+T right after Leave waits for the engine to end the page's close and brings the tab back with its history", async () => {
    const tab = await unloadTab("leave-now", true, "/slow-bye");
    const pushed = tab.url + "&pushed";
    await tab.page.evaluate((url: string) => history.pushState(null, "", url), pushed);
    await withCdp.waitFor("the pushed address", s => s.page?.url === pushed && s.page.canGoBack);
    await closeAsks();
    // Leave takes the tab out at once, so Cmd+Shift+T reaches the tab while the engine still closes its page.
    await withCdp.key("return");
    await withCdp.key("t", "cmd", "shift");
    const back = await withCdp.waitFor("the tab back", s => s.page?.url === pushed && !s.page.loading, 20000);
    expect([back.sheet, back.page.canGoBack]).toEqual([null, true]);
  });

  test("Cmd+W on a page the user never clicked closes it with no ask", async () => {
    const before = asks();
    const tab = await unloadTab("unclicked-close", false);
    await withCdp.key("w", "cmd");
    const s = await withCdp.waitFor("the tab closed", s => s.sheet !== null || !openIds(s).includes(tab.id), 5000);
    expect(s.sheet).toBeNull();
    await withCdp.newTab(fixtures.url("/third?after-close"));
    await withCdp.waitFor("a later page", s => s.page?.title === "Third" && !s.page.loading, 5000);
    expect(asks() - before).toBe(0);
  });

  test("Cmd+W on a page that doesn't answer closes it within 2 s", async () => {
    const url = fixtures.url("/hang?ms=4000&unload");
    await withCdp.newTab(url);
    const ready = await withCdp.waitFor("the hang page", s => s.page?.title === "Hang" && s.page.url === url && !s.page.loading, 5000);
    const id = ready.tabs[ready.space].active;
    const started = fixtures.cacheControl("/hang-started").length;
    await withCdp.key("h");
    await waitUntil("the page busy", () => fixtures.cacheControl("/hang-started").length > started, 5000);
    const start = Date.now();
    await withCdp.key("w", "cmd");
    const s = await withCdp.waitFor("the busy tab closed", s => !openIds(s).includes(id), 10000);
    expect(Date.now() - start).toBeLessThan(2000);
    expect(s.sheet).toBeNull();
    expect(withCdp.log()).toContain("so it closed unasked");
  });

  // The engine closes a busy page only once its handler or its process answers, so the user's Cmd+T in that time opens the bar first.
  // WebKit runs no handler for a page the user never clicked, so its page is busy from a key instead.
  test("Cmd+T right after a Cmd+W the engine answers late keeps the command bar's keys once the tab closes", async () => {
    const url = fixtures.url("/hang?ms=1500&unload&late");
    await withCdp.newTab(url);
    const ready = await withCdp.waitFor("the slow page", s => s.page?.title === "Hang" && s.page.url === url && !s.page.loading, 5000);
    const id = ready.tabs[ready.space].active;
    (await withCdp.waitForPage("the slow page's page", p => p.url() === url)).on("dialog", () => {});
    const started = fixtures.cacheControl("/hang-started").length;
    await withCdp.key("h");
    await waitUntil("the page busy", () => fixtures.cacheControl("/hang-started").length > started, 5000);
    await withCdp.key("w", "cmd");
    await withCdp.key("t", "cmd");
    await withCdp.waitFor("the command bar", s => s.commandBar?.shown && s.commandBar.inField, 5000);
    await withCdp.waitFor("the slow tab closed", s => !openIds(s).includes(id), 20000);
    await Bun.sleep(300);
    const after = await withCdp.state();
    expect([after.sheet, after.commandBar.shown, after.commandBar.inField]).toEqual([null, true, true]);
    await withCdp.type(fixtures.url("/third?after-late-close"));
    await withCdp.key("return");
    await withCdp.waitFor("the typed page", s => s.page?.url?.endsWith("after-late-close") && !s.page.loading, 5000);
  });

  test("a busy page's load to another site leaves the pages it shares a process with alive, a Peek included, with their text", async () => {
    await withCdp.newTab(fixtures.url("/kin?a"));
    await withCdp.waitFor("the opener", s => s.page?.title === "Kin a" && !s.page.loading, 5000);
    const opener = await withCdp.waitForPage("the opener's page", p => p.url() === fixtures.url("/kin?a"));
    await opener.click("#tab");
    let s = await withCdp.waitFor("the busy page", s => s.page?.title === "Kin a-tab" && !s.page.loading, 5000);
    const busyTab = s.tabs[s.space].active;
    const busy = await withCdp.waitForPage("the busy page's page", p => p.url() === fixtures.url("/kin?a-tab"));
    await busy.click("#window");
    await withCdp.waitFor("the pop-up", s => s.popups[0]?.title === "Kin a-tab-window", 5000);
    await busy.click("#tab");
    s = await withCdp.waitFor("the child tab", s => s.page?.title === "Kin a-tab-tab" && !s.page.loading, 5000);
    await withCdp.click(...center(row(s, busyTab).frame));
    await withCdp.waitFor("the busy page shown", s => s.tabs[s.space].active === busyTab && s.page?.title === "Kin a-tab");
    const kin = { opener: "/kin?a", child: "/kin?a-tab-tab", popup: "/kin?a-tab-window" };
    for (const [name, path] of Object.entries(kin)) {
      const page = await withCdp.waitForPage(`the ${name}'s page`, p => p.url() === fixtures.url(path));
      await page.evaluate(`document.querySelector("#t").value = "kept-${name}", 1`);
    }
    // On WebKit a Peek runs in the process of the pinned tab that opened it, so the busy page gets pinned and opens one.
    await withCdp.key("d", "cmd", "shift");
    s = await withCdp.waitFor("the busy page pinned", s => s.tabs[s.space].pinned.some((t: any) => t.id === busyTab));
    await withCdp.click(s.sidebar.card.x + s.sidebar.card.w / 2, s.sidebar.card.y + s.sidebar.card.h * 0.2);
    const peekUrl = elsewhere("/kin?a-tab-peek");
    await withCdp.waitFor("the Peek", s => s.peek?.url === peekUrl && s.peek.title === "Kin a-tab-peek" && !s.peek.loading, 5000);
    const peek = await withCdp.waitForPage("the Peek's page", p => p.url() === peekUrl);
    await peek.evaluate(`document.querySelector("#t").value = "kept-peek", 1`);
    const started = fixtures.cacheControl("/hang-started").length;
    await busy.evaluate(`setTimeout(() => { navigator.sendBeacon("/hang-started"); const end = Date.now() + 3000; while (Date.now() < end) {} }, 50), 1`);
    await waitUntil("the page busy", () => fixtures.cacheControl("/hang-started").length > started, 5000);
    const away = elsewhere("/second?kin");
    await withCdp.open(away);
    await withCdp.waitFor("the other site's page", s => s.page?.url === away && s.page.title === "Second" && !s.page.loading, 10000);
    const read = async (path: string) => {
      const page = await withCdp.waitForPage(path, p => p.url() === fixtures.url(path)).catch(() => null);
      return page && await Promise.race([page.evaluate(`document.querySelector("#t").value`).catch(() => "gone"), Bun.sleep(8000).then(() => "no answer")]);
    };
    expect(await read(kin.opener)).toBe("kept-opener");
    expect(await read(kin.child)).toBe("kept-child");
    expect(await read(kin.popup)).toBe("kept-popup");
    expect((await withCdp.state()).peek).toMatchObject({ url: peekUrl, title: "Kin a-tab-peek" });
    expect(await Promise.race([peek.evaluate(`document.querySelector("#t").value`).catch(() => "gone"), Bun.sleep(8000).then(() => "no answer")])).toBe("kept-peek");
    await withCdp.key("w", "cmd");
    await withCdp.waitFor("the Peek closed", s => s.peek === null);
    const popup = await withCdp.waitForPage("the pop-up's page", p => p.url() === fixtures.url(kin.popup));
    await Promise.all([popup.waitForEvent("close", { timeout: 5000 }), popup.evaluate("window.close(), 1")]);
    await withCdp.waitFor("the pop-up gone", s => s.popups.length === 0);
  }, 60000);
});
