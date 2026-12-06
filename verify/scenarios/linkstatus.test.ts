import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import type { Page } from "playwright-core";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S38 link status: the pointer over a link shows its address in a pill at the bottom left of the page, the way Arc
// and Chrome do. Leaving the link or showing another tab takes the pill away, and clicks go through it to the page.
const fixtures = serveFixtures();
let hush: Hush;
let page: Page;
let size: { w: number; h: number };
// Chromium shows the address without http://.
const address = fixtures.url("/second").replace("http://", "");

beforeAll(async () => {
  hush = await Hush.launch("linkstatus", { args: ["--hush-url", fixtures.url("/menu")] });
  await hush.waitFor("the menu page", s => s.page?.title === "Menu" && !s.page.loading);
  page = await hush.waitForPage("the menu page", p => p.url() === fixtures.url("/menu"));
  size = await page.evaluate(() => ({ w: innerWidth, h: innerHeight }));
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

// The fixture's link fills the top half, its field the bottom left and its plain words the bottom right.
const overLink = () => page.mouse.move(size.w / 4, size.h / 4);

test("the pointer over a link shows its address at the bottom left of the page", async () => {
  await overLink();
  const state = await hush.waitFor("the link's address", s => s.linkStatus?.text === address);
  const pane = state.panes[0].frame;
  const pill = state.linkStatus.frame;
  expect(pill.x).toBeCloseTo(pane.x + 8, 0);
  expect(pill.y + pill.h).toBeCloseTo(pane.y + pane.h - 8, 0);
  expect(pill.w).toBeGreaterThan(40);
  expect(pill.w).toBeLessThanOrEqual(pane.w / 2);
  await hush.capture("link-status");
});

test("a click on the pill reaches the field under it", async () => {
  const pill = (await hush.state()).linkStatus.frame;
  await hush.click(pill.x + pill.w / 2, pill.y + pill.h / 2);
  const end = performance.now() + 5000;
  let focused: string | undefined;
  while ((focused = await page.evaluate(() => document.activeElement?.id)) !== "field" && performance.now() < end) await Bun.sleep(50);
  expect(focused).toBe("field");
});

test("the pointer over plain text takes the pill away", async () => {
  await overLink();
  await hush.waitFor("the address again", s => s.linkStatus?.text === address);
  await page.mouse.move(size.w * 0.75, size.h * 0.75);
  await hush.waitFor("no pill", s => s.linkStatus === null);
});

// The card stacks a print preview over the pill, so a capture that drew the pill on top would show what the screen doesn't.
test("a capture draws the pill under an open print preview, where the card stacks it", async () => {
  await overLink();
  const s = await hush.waitFor("the address again", s => s.linkStatus?.text === address);
  const pill = s.linkStatus.frame;
  const points = { pill: [pill.x + 3, pill.y + pill.h / 2], card: [pill.x + 3, pill.y - 16] };
  // The card under a preview can draw blank in the pill's own fill, so the pill sample is the brightest pixel of its text.
  const fill = async (label: string) => {
    const shot = await hush.capture(label);
    const k = Math.round(readFileSync(shot).readUInt32BE(16) / s.window.frame.w);
    const px = (v: number) => String(Math.round(v * k));
    const row: number[][] = macprobe("row", shot, px(pill.y + pill.h / 2), px(pill.x + 3), px(pill.x + pill.w - 3)).rgbs;
    const text = row.reduce((a, b) => a[0] + a[1] + a[2] >= b[0] + b[1] + b[2] ? a : b);
    return { pill: text, card: macprobe("pixel", shot, px(points.card[0]), px(points.card[1])).rgb };
  };
  const bare = await fill("pill");
  await hush.key("p", "cmd");
  const up = await hush.waitFor("the preview with the pill still up", s => s.webDialog.shown !== null && s.responder.inDialog
    && s.linkStatus?.text === address && (s.webDialog.shown.preview == null || s.webDialog.shown.preview.pages > 0));
  const panel = up.webDialog.shown.frame;
  for (const [x, y] of Object.values(points)) expect(x < panel.x || x > panel.x + panel.w || y < panel.y || y > panel.y + panel.h).toBe(true);
  const under = await fill("pill-under-preview");
  expect(under.pill).not.toEqual(bare.pill);
  expect(under.pill).not.toEqual(under.card);
  await hush.key("escape");
  await hush.waitFor("the preview gone", s => s.webDialog.shown === null && s.webDialog.held.length === 0);
});

test("showing another tab takes the pill away while the pointer is still on the link", async () => {
  await overLink();
  await hush.waitFor("the address again", s => s.linkStatus?.text === address);
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("the new tab without a pill", s => s.page?.url === fixtures.url("/second") && s.linkStatus === null);
});
