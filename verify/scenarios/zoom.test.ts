import { afterAll, beforeAll, expect, test } from "bun:test";
import type { Page } from "playwright-core";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";
import { join } from "node:path";
import { Mcp } from "../lib/mcp";
import { agentClick, lendShownToAct } from "../lib/lent";

// S20 zoom: Cmd+= and Cmd+- step the page through Chrome's zoom steps, tabs follow their site's zoom, and the address
// pill's badge shows the shown page's percent and goes back to 100% on a click.
const fixtures = serveFixtures();
let hush: Hush;
let base: number;

beforeAll(async () => {
  hush = await Hush.launch("zoom", { args: ["--hush-url", fixtures.url("/hello")] });
  await hush.waitFor("the hello page", s => s.page?.title === "Hello" && !s.page.loading);
  base = await hush.page().evaluate(() => devicePixelRatio);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const zoomed = (factor: number) => (s: any) => Math.abs(s.page?.zoom - factor) < 0.001;

// The page's own devicePixelRatio scales with the zoom, so it witnesses the zoom from inside the page.
async function pageSees(page: Page, factor: number) {
  const end = performance.now() + 5000;
  let ratio = 0;
  while (performance.now() < end) {
    ratio = await page.evaluate(() => devicePixelRatio);
    if (Math.abs(ratio - base * factor) < 0.01) return;
    await Bun.sleep(50);
  }
  throw new Error(`devicePixelRatio ${ratio}, expected ${base * factor}`);
}

test("Cmd+= steps up to 125%, Cmd+- steps back to 110%, and the badge shows it", async () => {
  await hush.key("=", "cmd");
  await hush.waitFor("110%", zoomed(1.1));
  await hush.key("=", "cmd");
  await hush.waitFor("125%", zoomed(1.25));
  await pageSees(hush.page(), 1.25);
  await hush.key("-", "cmd");
  const state = await hush.waitFor("110% with its badge", s => zoomed(1.1)(s) && s.toolbar.zoom.text === "110%");
  expect(state.toolbar.zoom.shown).toBe(true);
  expect(state.tips).toContainEqual(["110%", "Actual Size ⌘0"]);
  await hush.capture("zoom-badge");
});

test("a new tab on the same site opens at the site's zoom", async () => {
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("the second page at 110%", s => s.page?.url === fixtures.url("/second") && zoomed(1.1)(s) && s.toolbar.zoom.text === "110%");
  await pageSees(await hush.waitForPage("the second page", p => p.url() === fixtures.url("/second")), 1.1);
});

test("a tab on another site shows its own 100% without the badge, and Cmd+1 brings back the zoomed tab and its badge", async () => {
  const other = fixtures.url("/third").replace("127.0.0.1", "localhost");
  await hush.newTab(other);
  await hush.waitFor("the localhost page at 100%", s => s.page?.url === other && zoomed(1)(s) && !s.toolbar.zoom.shown);
  // New tabs land after the open ones, so the first tab is still the first.
  await hush.key("1", "cmd");
  await hush.waitFor("the hello tab at 110% with its badge", s => s.page?.url === fixtures.url("/hello") && s.toolbar.zoom.text === "110%");
});

test("Cmd+0 goes back to 100% and hides the badge", async () => {
  await hush.key("0", "cmd");
  await hush.waitFor("100% without the badge", s => zoomed(1)(s) && !s.toolbar.zoom.shown);
});

test("a click on the badge goes back to 100%", async () => {
  await hush.key("-", "cmd");
  const state = await hush.waitFor("90% with its badge", s => zoomed(0.9)(s) && s.toolbar.zoom.text === "90%");
  await hush.click(...center(state.toolbar.zoom.frame));
  await hush.waitFor("100% after the click", s => zoomed(1)(s) && !s.toolbar.zoom.shown);
});

test("Claude's click on a lent tab at a site zoom lands on the button", async () => {
  await hush.key("=", "cmd");
  await hush.waitFor("a zoomed site", s => s.page?.zoom > 1.001);
  await hush.newTab(fixtures.url("/screen"));
  await hush.waitFor("the screen page", s => s.page?.title === "Screen" && !s.page.loading && s.page.zoom > 1.001);
  const mcp = await Mcp.start(join(hush.dir, "control.sock"));
  try {
    const name = await lendShownToAct(hush);
    await agentClick(mcp, name, "#count");
    const read = await mcp.tool("execute", { task: name, code: `return await page.evaluate(() => document.getElementById("count").textContent)` });
    expect(read.text).toStartWith("value: Count 1");
  } finally {
    expect(await mcp.close()).toBe(0);
  }
});
