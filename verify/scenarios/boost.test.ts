import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright-core";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S45 boosts: View > Boost This Site (Opt+Cmd+B) opens a drawer at the right of the card where the user types CSS and
// JavaScript for the site. Every open tab of the site wears the CSS as the user types, each page of the site runs the script
// once when it loads, other sites get neither, the On switch turns both off and on, blank editors drop the Boost, and
// boosts.json brings it back after a relaunch, past the page's CSP.
const fixtures = serveFixtures();
const boostURL = fixtures.url("/boost");
const sameSite = fixtures.url("/third");
const otherSite = sameSite.replace("127.0.0.1", "localhost");
const args = ["--hush-url", sameSite];
const green = "rgb(0, 128, 0)";
const black = "rgb(0, 0, 0)";
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("boost", { args });
  await hush.waitFor("the start tab", s => s.page?.title === "Third" && !s.page.loading);
  await hush.newTab(otherSite);
  await hush.newTab(boostURL);
  await hush.waitFor("the boost tab", s => s.page?.title === "Boost" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) {
    const quit = await hush.quit();
    expectQuit(quit);
  }
  hush?.dropProfile();
});

const pageAt = (url: string): Page => {
  const found = hush.pages().find(p => p.url() === url);
  if (!found) throw new Error(`no page at ${url}`);
  return found;
};

const color = (url: string) => pageAt(url).evaluate(() => getComputedStyle(document.querySelector("h1")!).color);

async function colorIs(url: string, want: string) {
  for (let i = 0; i < 50; i++) {
    if ((await color(url)) === want) return;
    await Bun.sleep(100);
  }
  expect(await color(url)).toBe(want);
}

const saved = () => {
  const file = join(hush.dir, "boosts.json");
  return existsSync(file) ? JSON.parse(readFileSync(file, "utf8")).sites : {};
};

const script = `document.title += " boosted"`;
const titles = () => hush.pages().map(p => p.title());

const open = async () => {
  await hush.key("b", "cmd", "opt");
  return hush.waitFor("the boost drawer", s => s.boost?.site === "127.0.0.1" && s.boost.focused);
};

test("Opt+Cmd+B opens an empty drawer for the site with the editor focused", async () => {
  const s = await open();
  expect(s.boost).toMatchObject({ title: "Boost 127.0.0.1", css: "", on: true, placeholder: true });
  const card = s.sidebar.card;
  expect(s.boost.frame).toEqual({ x: card.x + card.w - 350, y: card.y + 10, w: 340, h: card.h - 20 });
  await hush.capture("boost-open");
});

test("typing restyles every tab of the site and leaves other sites alone, past a strict CSP", async () => {
  await hush.type("h1 { color: rgb(0, 128, 0) }");
  const s = await hush.waitFor("the typed CSS", s => s.boost?.css === "h1 { color: rgb(0, 128, 0) }");
  expect(s.boost.placeholder).toBe(false);
  await colorIs(boostURL, green);
  await colorIs(sameSite, green);
  expect(await color(otherSite)).toBe(black);
  expect(saved()).toEqual({ "127.0.0.1": { css: "h1 { color: rgb(0, 128, 0) }", on: true } });
  await hush.capture("boost-typed");
});

test("the On switch turns the Boost off and back on without losing it", async () => {
  let s = await hush.state();
  await hush.click(...center(s.boost.toggle));
  s = await hush.waitFor("the Boost off", s => s.boost?.on === false);
  await colorIs(boostURL, black);
  await colorIs(sameSite, black);
  expect(saved()["127.0.0.1"]).toEqual({ css: "h1 { color: rgb(0, 128, 0) }", on: false });
  await hush.click(...center(s.boost.toggle));
  await hush.waitFor("the Boost on", s => s.boost?.on === true);
  await colorIs(boostURL, green);
});

test("the JavaScript side runs once in each page of the site when it loads, and only while the Boost is on", async () => {
  let s = await hush.state();
  await hush.click(...center(s.boost.modes[1]));
  s = await hush.waitFor("the script editor", s => s.boost?.mode === "js" && s.boost.focused);
  expect(s.boost).toMatchObject({ css: "h1 { color: rgb(0, 128, 0) }", js: "", placeholder: true,
    note: "Runs when a page of the site loads, so reload to try a change." });
  expect(s.boost.hint).toStartWith("JavaScript for the site's pages, like");
  await hush.capture("boost-script");
  await hush.type(script);
  await hush.waitFor("the typed script", s => s.boost?.js === script && !s.boost.placeholder);
  expect(saved()).toEqual({ "127.0.0.1": { css: "h1 { color: rgb(0, 128, 0) }", js: script, on: true } });
  expect(await Promise.all(titles())).toEqual(["Third", "Third", "Boost"]);

  await hush.key("r", "cmd");
  await hush.waitFor("the reloaded tab", s => s.page?.title === "Boost boosted" && !s.page.loading);
  const boosted = pageAt(boostURL);
  await boosted.goto(fixtures.url("/second"));
  await hush.waitFor("the second page", s => s.page?.title === "Second boosted" && !s.page.loading);
  await hush.key("[", "cmd");
  await hush.waitFor("back on the boost page", s => s.page?.url === boostURL && !s.page.loading);
  await Bun.sleep(500);
  expect(await boosted.title()).toBe("Boost boosted");
  const other = pageAt(otherSite);
  await other.reload();
  expect(await other.title()).toBe("Third");

  s = await hush.state();
  await hush.click(...center(s.boost.toggle));
  await hush.waitFor("the Boost off", s => s.boost?.on === false);
  await hush.key("r", "cmd");
  await hush.waitFor("the plain reload", s => s.page?.title === "Boost" && !s.page.loading);
  await Bun.sleep(500);
  expect(await boosted.title()).toBe("Boost");
  s = await hush.state();
  await hush.click(...center(s.boost.toggle));
  await hush.waitFor("the Boost on", s => s.boost?.on === true);
});

test("Escape, Done and a second Opt+Cmd+B close the drawer and give the page focus back", async () => {
  await hush.key("escape");
  await hush.waitFor("closed by Escape", s => s.boost === null && s.page?.focused);

  let s = await open();
  expect(s.boost).toMatchObject({ css: "h1 { color: rgb(0, 128, 0) }", js: script, mode: "css", note: null });
  await hush.click(...center(s.boost.done));
  await hush.waitFor("closed by Done", s => s.boost === null && s.page?.focused);

  await open();
  await hush.key("b", "cmd", "opt");
  await hush.waitFor("closed by a second press", s => s.boost === null);
});

test("a relaunch keeps the Boost, and a new tab of the site wears it", async () => {
  const quit = await hush.quit();
  expectQuit(quit);
  hush = await Hush.launch("boost", { args, dir: hush.dir });
  await hush.waitFor("the restored boost tab", s => s.page?.title === "Boost boosted" && !s.page.loading);
  await colorIs(boostURL, green);
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("the second tab", s => s.page?.title === "Second boosted" && !s.page.loading);
  await colorIs(fixtures.url("/second"), green);
});

test("blank editors drop the site's Boost", async () => {
  await open();
  await hush.key("a", "cmd");
  await hush.key("delete");
  let s = await hush.waitFor("the blank CSS", s => s.boost?.css === "" && s.boost.placeholder);
  await colorIs(fixtures.url("/second"), black);
  expect(saved()).toEqual({ "127.0.0.1": { css: "", js: script, on: true } });
  await hush.click(...center(s.boost.modes[1]));
  await hush.waitFor("the script editor", s => s.boost?.mode === "js" && s.boost.focused);
  await hush.key("a", "cmd");
  await hush.key("delete");
  await hush.waitFor("the blank script", s => s.boost?.js === "" && s.boost.placeholder);
  expect(saved()).toEqual({});
  await hush.key("escape");
  await hush.waitFor("closed", s => s.boost === null);
});
