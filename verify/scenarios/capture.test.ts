import { afterAll, beforeAll, expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import type { Page } from "playwright-core";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, type Frame } from "../lib/sidebar";

// S44 capture: View > Capture (Shift+Cmd+2) puts the pick layer over the page. A click copies the boxed part and a drag
// copies the dragged area, each as a PNG on the clipboard, and the toast's Save writes the PNG to Downloads.
const fixtures = serveFixtures();
let hush: Hush;
// Pixels per point in the shots, which the engine takes at the page's device pixel ratio.
let k = 0;

beforeAll(async () => {
  hush = await Hush.launch("capture", { args: ["--hush-url", fixtures.url("/capture")] });
  await hush.waitFor("the capture page", s => s.page?.title === "Capture" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

async function box(page: Page, layer: Frame, selector: string): Promise<Frame> {
  const r = await page.evaluate(sel => document.querySelector(sel)!.getBoundingClientRect().toJSON(), selector);
  return { x: layer.x + r.x, y: layer.y + r.y, w: r.width, h: r.height };
}

const boxed = (want: Frame) => (s: any) => {
  const got = s.capture?.highlight;
  return !!got && (["x", "y", "w", "h"] as const).every(k => Math.abs(got[k] - want[k]) < 0.5);
};

const near = (got: number[], want: number[]) => got.every((v, i) => Math.abs(v - want[i]) <= 8);

const start = async () => {
  await hush.key("2", "cmd", "shift");
  return hush.waitFor("the capture bar", s => s.capture?.label === "Click a part or drag an area to capture" && s.capture.focused);
};

test("Shift+Cmd+2 boxes the dot, Up boxes the red box, and a click copies the red box and ends Capture", async () => {
  const page = hush.page();
  let s = await start();
  const layer: Frame = s.capture.frame;
  const dot = await box(page, layer, "#dot");
  const red = await box(page, layer, "#red");

  await hush.hover(...center(dot));
  await hush.waitFor("the dot's box", boxed(dot));
  await hush.key("up");
  await hush.waitFor("the red box's box", boxed(red));
  await hush.capture("capture-boxed");

  await hush.click(...center(dot));
  // The engine reports the page's focus a moment after Hush hands it back, so the wait covers it.
  s = await hush.waitFor("the copied toast", s =>
    s.capture === null && s.toast?.text === "Copied capture" && s.toast.action === "Save" && s.page?.focused);
  k = await page.evaluate(() => devicePixelRatio);
  expect(s.clipboardImage.width).toBe(200 * k);
  expect(s.clipboardImage.height).toBe(100 * k);
  expect(near(s.clipboardImage.center, [255, 0, 0])).toBe(true);
  expect(s.clipboardImage.tiff).toBe(true);
});

test("a drag inside the green box copies just the dragged area", async () => {
  const page = hush.page();
  let s = await start();
  // The toast sits at the top of the page and the Capture bar at the bottom, so a new Capture leaves the last one's toast up.
  expect(s.toast).toMatchObject({ shown: true, text: "Copied capture" });
  const green = await box(page, s.capture.frame, "#green");
  const from: [number, number] = [green.x + 20, green.y + 20];
  const to: [number, number] = [green.x + 120, green.y + 80];
  await hush.drag(from, to, { release: false });
  s = await hush.waitFor("the dragged area", s => s.capture?.area?.w === 100 && s.capture.area.h === 60);
  await hush.capture("capture-area");
  await hush.drag(to, to, { press: false });
  s = await hush.waitFor("the area's toast", s => s.capture === null && s.toast?.text === "Copied capture");
  expect(s.clipboardImage.width).toBe(100 * k);
  expect(s.clipboardImage.height).toBe(60 * k);
  expect(near(s.clipboardImage.center, [0, 255, 0])).toBe(true);
});

test("Save writes the capture to Downloads and Show in Finder reveals it", async () => {
  let s = await hush.state();
  expect(s.toast.action).toBe("Save");
  await hush.click(...center(s.toast.button));
  s = await hush.waitFor("the saved toast", s => s.toast?.text === "Saved to Downloads" && s.toast.action === "Show in Finder");
  const names = readdirSync(join(hush.dir, "Downloads")).filter(n => n.endsWith(".png"));
  expect(names).toHaveLength(1);
  expect(names[0]).toMatch(/^127\.0\.0\.1 capture \d{4}-\d\d-\d\d at \d\d\.\d\d\.\d\d\.png$/);
  const file = join(hush.dir, "Downloads", names[0]);
  const png = readFileSync(file);
  expect([png.readUInt32BE(16), png.readUInt32BE(20)]).toEqual([100 * k, 60 * k]);
  await hush.capture("capture-saved");
  await hush.click(...center(s.toast.button));
  await hush.waitFor("the reveal", s => s.downloads.opened.some((o: any) => o.path === file && o.how === "reveal"));
});

test("Escape, Cancel, a second Shift+Cmd+2 and Zap each end Capture", async () => {
  await start();
  await hush.key("escape");
  await hush.waitFor("ended by Escape", s => s.capture === null && s.page?.focused);

  let s = await start();
  await hush.click(...center(s.capture.cancel));
  await hush.waitFor("ended by Cancel", s => s.capture === null && s.page?.focused);

  await start();
  await hush.key("2", "cmd", "shift");
  await hush.waitFor("ended by a second press", s => s.capture === null);

  await start();
  await hush.key("z", "cmd", "opt");
  s = await hush.waitFor("Zap in its place", s => s.capture === null && s.zap?.focused);
  expect(s.zap.label).toBe("Click what to hide on 127.0.0.1");
  await hush.key("escape");
  await hush.waitFor("Zap over", s => s.zap === null);
});
