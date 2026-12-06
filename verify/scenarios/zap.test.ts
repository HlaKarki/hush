import { afterAll, beforeAll, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright-core";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, type Frame } from "../lib/sidebar";

// S41 zap: View > Zap Elements (Opt+Cmd+Z) puts a layer over the page. A click hides the element under the pointer for
// the site and the page never sees the click. The zaps live in zaps.json, so reloads, new tabs and relaunches keep
// them, and Cmd+Z or the bar's Undo brings them back one at a time.
const fixtures = serveFixtures();
const local = (path: string) => fixtures.url(path).replace("127.0.0.1", "localhost");
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("zap", { args: ["--hush-url", fixtures.url("/zap")] });
  await hush.waitFor("the zap page", s => s.page?.title === "Zap" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const saved = () => {
  const file = join(hush.dir, "zaps.json");
  return existsSync(file) ? JSON.parse(readFileSync(file, "utf8")).sites : null;
};

// A page between documents has nothing to evaluate in, so a read that throws counts as not there yet.
async function display(page: Page, selector: string, want: string) {
  const end = performance.now() + 5000;
  let seen = "";
  while (performance.now() < end) {
    seen = await page.evaluate(sel => getComputedStyle(document.querySelector(sel)!).display, selector).catch(e => String(e));
    if (seen === want) return;
    await Bun.sleep(50);
  }
  throw new Error(`${selector} shows display ${seen}, expected ${want}`);
}

// The page's own box for an element, moved into window points through the zap layer, which sits exactly over the page.
async function box(page: Page, layer: Frame, selector: string): Promise<Frame> {
  const r = await page.evaluate(sel => document.querySelector(sel)!.getBoundingClientRect().toJSON(), selector);
  return { x: layer.x + r.x, y: layer.y + r.y, w: r.width, h: r.height };
}

const spot = async (page: Page, layer: Frame, selector: string) => center(await box(page, layer, selector));

const boxed = (want: Frame) => (s: any) => {
  const got = s.zap?.highlight;
  return !!got && (["x", "y", "w", "h"] as const).every(k => Math.abs(got[k] - want[k]) < 0.5);
};

const site = "127.0.0.1";

test("Opt+Cmd+Z shows the bar, a hover boxes the banner, and clicks hide the banner, a paragraph and a link", async () => {
  const page = hush.page();
  await hush.key("z", "cmd", "opt");
  let s = await hush.waitFor("the zap bar", s => s.zap?.label === `Click what to hide on ${site}` && s.zap.focused);
  expect(s.zap.undo.enabled).toBe(false);
  const layer: Frame = s.zap.frame;
  expect(layer.w).toBeGreaterThan(300);

  await hush.hover(layer.x + layer.w / 2, layer.y + 50);
  s = await hush.waitFor("the banner's box", s => s.zap?.highlight?.h === 100);
  expect(s.zap.highlight).toEqual({ x: layer.x, y: layer.y, w: layer.w, h: 100 });
  await hush.capture("zap-highlight");

  await hush.click(layer.x + layer.w / 2, layer.y + 50);
  await hush.waitFor("one zap", s => s.zap?.count === 1 && s.zap.label === `1 hidden on ${site}` && s.zap.undo.enabled);
  await display(page, "#banner", "none");
  expect(saved()).toEqual({ [site]: ["#banner"] });

  await hush.click(...(await spot(page, layer, "p")));
  await hush.waitFor("two zaps", s => s.zap?.count === 2);
  await display(page, "p", "none");
  expect(saved()).toEqual({ [site]: ["#banner", "body > p:nth-of-type(1)"] });

  await hush.click(...(await spot(page, layer, "#link")));
  s = await hush.waitFor("three zaps", s => s.zap?.count === 3);
  await display(page, "#link", "none");
  expect(s.page.url).toBe(fixtures.url("/zap"));
});

test("Cmd+Z brings the link back and Escape ends Zap with the page focused", async () => {
  const page = hush.page();
  await hush.key("z", "cmd");
  await hush.waitFor("two zaps after undo", s => s.zap?.count === 2 && s.zap.label === `2 hidden on ${site}`);
  await display(page, "#link", "block");
  expect(saved()).toEqual({ [site]: ["#banner", "body > p:nth-of-type(1)"] });

  await hush.key("escape");
  const s = await hush.waitFor("Zap over", s => s.zap === null && s.page?.focused);
  expect(s.page.url).toBe(fixtures.url("/zap"));
});

test("Up and Down resize the box from the span to its section, and a click hides what the box shows", async () => {
  const page = hush.page();
  await hush.key("z", "cmd", "opt");
  let s = await hush.waitFor("the bar with two", s => s.zap?.count === 2 && s.zap.focused && s.zap.hint === "↑ ↓ to resize");
  const layer: Frame = s.zap.frame;
  const span = await box(page, layer, "#promo > span");
  const promo = await box(page, layer, "#promo");

  await hush.hover(...center(span));
  s = await hush.waitFor("the span's box", boxed(span));
  expect(s.zap.depth).toBe(0);
  expect(s.zap.chain).toEqual(["#promo > span:nth-of-type(1)", "#promo"]);
  await hush.key("up");
  s = await hush.waitFor("the section's box", boxed(promo));
  expect(s.zap.depth).toBe(1);
  await hush.key("up");
  expect((await hush.state()).zap.depth).toBe(1);
  await hush.key("down");
  await hush.waitFor("the span's box again", s => boxed(span)(s) && s.zap.depth === 0);

  // A move onto another element starts over at that element, even inside the same section.
  await hush.key("up");
  await hush.waitFor("the section's box again", boxed(promo));
  const heading = await box(page, layer, "#promo > h2");
  await hush.hover(...center(heading));
  s = await hush.waitFor("the heading's box", s => boxed(heading)(s) && s.zap.chain[0] === "#promo > h2:nth-of-type(1)");
  expect(s.zap.depth).toBe(0);

  await hush.hover(...center(span));
  await hush.waitFor("the span's box once more", boxed(span));
  await hush.key("up");
  await hush.waitFor("the section's box once more", boxed(promo));
  await hush.capture("zap-resized");
  await hush.click(...center(span));
  await hush.waitFor("three zaps", s => s.zap?.count === 3);
  await display(page, "#promo", "none");
  expect(saved()).toEqual({ [site]: ["#banner", "body > p:nth-of-type(1)", "#promo"] });

  await hush.key("z", "cmd");
  await hush.waitFor("two zaps", s => s.zap?.count === 2);
  await display(page, "#promo", "block");
  await hush.key("escape");
  await hush.waitFor("Zap over", s => s.zap === null);
});

test("a reload and a new tab keep the zaps, and the same page on localhost keeps everything", async () => {
  const first = hush.page();
  // Cmd+R returns before the reload starts, so a mark on the old document says when the new one is in.
  await first.evaluate(() => ((window as any).before = true));
  await hush.key("r", "cmd");
  const reloaded = performance.now() + 5000;
  while (performance.now() < reloaded && (await first.evaluate(() => (window as any).before === true).catch(() => true))) await Bun.sleep(50);
  await hush.waitFor("the reload", s => s.page?.title === "Zap" && !s.page.loading);
  await display(first, "#banner", "none");
  await display(first, "p", "none");
  await display(first, "#link", "block");

  await hush.newTab(fixtures.url("/zap"));
  await hush.waitFor("the bar closed", s => !s.commandBar?.shown);
  const end = performance.now() + 5000;
  let second: Page | undefined;
  while (!second && performance.now() < end) {
    second = hush.pages().find(p => p !== first && p.url() === fixtures.url("/zap"));
    if (!second) await Bun.sleep(50);
  }
  if (!second) throw new Error("no page for the new tab");
  await display(second, "#banner", "none");
  await display(second, "p", "none");

  await second.goto(local("/zap"));
  await display(second, "#banner", "block");
  await display(second, "p", "block");
  await second.goto(fixtures.url("/zap"));
  await display(second, "#banner", "none");
});

test("Undo on the bar brings each zap back until the site has none", async () => {
  const page = hush.pages().find(p => p !== hush.page() && p.url() === fixtures.url("/zap")) ?? hush.page();
  await hush.key("z", "cmd", "opt");
  let s = await hush.waitFor("the bar with two", s => s.zap?.count === 2 && s.zap.undo.enabled);
  await hush.click(...center(s.zap.undo.frame));
  s = await hush.waitFor("one left", s => s.zap?.count === 1);
  await hush.click(...center(s.zap.undo.frame));
  s = await hush.waitFor("none left", s => s.zap?.count === 0 && s.zap.label === `Click what to hide on ${site}` && !s.zap.undo.enabled);
  await display(page, "#banner", "block");
  await display(page, "p", "block");
  expect(saved()).toEqual({});

  await hush.click(...center(s.zap.done));
  await hush.waitFor("Zap over", s => s.zap === null);
});
