import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center } from "../lib/sidebar";

// S19 find in page: Cmd+F opens the find bar on the page card, typing counts matches without case, Return and Cmd+G
// step through them, Escape hands the keyboard back to the page, and a tab switch closes the bar.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("find", { args: ["--hush-url", fixtures.url("/find")] });
  await hush.waitFor("the find page", s => s.page?.title === "Find" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

// A count can come back before the page's marks do, so a step with matches also waits for its marks.
const label = (text: string) => (s: any) => s.find?.label === text && (s.find.matches === 0 || s.find.marked);

// Chromium paints the active match orange (#ff9632) and the others yellow, so Hush paints both the same on WebKit.
const orange = ([r, g, b]: number[]) => r > 235 && g > 120 && g < 200 && b < 110;
const yellow = ([r, g, b]: number[]) => r > 235 && g > 235 && b < 60;
const boxes = `(() => { const out = []; const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walk.nextNode()) { const n = walk.currentNode, i = n.data.toLowerCase().indexOf("apple");
    if (i < 0) continue; const r = document.createRange(); r.setStart(n, i); r.setEnd(n, i + 5); const b = r.getBoundingClientRect(); out.push([b.x, b.y, b.width, b.height]); }
  return out; })()`;

async function marks(name: string) {
  const s = await hush.state();
  // WebKit works out new marks in the page's next frame, so the picture waits for one.
  const found: number[][] = await hush.page().evaluate(`new Promise(done => requestAnimationFrame(() => done(${boxes})))`);
  const shot = await hush.capture(name);
  const k = readFileSync(shot).readUInt32BE(16) / s.window.frame.w;
  const pane = s.panes[0].frame;
  const px = (v: number) => String(Math.round(v * k));
  return found.map(([x, y, w, h]) => {
    const row: number[][] = macprobe("row", shot, px(pane.y + y + h / 2), px(pane.x + x + 1), px(pane.x + x + w - 1)).rgbs;
    return row.some(orange) ? "orange" : row.some(yellow) ? "yellow" : "none";
  });
}

// The page's selection would paint over the active match on a key window, so it stays empty while the bar marks matches.
const selected = () => hush.page().evaluate("getSelection().toString()");

test("Cmd+F focuses the find field, typing counts every match without case, and the bar's buttons light under the pointer", async () => {
  expect((await hush.state()).built).not.toContain("find");
  await hush.key("f", "cmd");
  await hush.waitFor("the find field", s => s.find?.shown && s.find.inField);
  await hush.type("apple");
  const s = await hush.waitFor("1 of 3", label("1 of 3"));
  expect(s.built).toContain("find");
  expect(s.find).toMatchObject({ text: "apple", matches: 3, active: 1 });
  expect(await marks("find-first")).toEqual(["orange", "yellow", "yellow"]);
  expect(await selected()).toBe("");
  expect(s.tips).toContainEqual(["Previous match", "Previous match ⇧⌘G"]);
  expect(s.tips).toContainEqual(["Next match", "Next match ⌘G"]);
  await hush.hover(...center(s.find.next));
  expect((await hush.state()).lit).toEqual(["Next match"]);
  await hush.hover(s.sidebar.card.x + 200, s.sidebar.card.y + 200);
  expect((await hush.state()).lit).toEqual([]);
});

test("Return, Shift+Return, Cmd+G and Cmd+Shift+G step through the matches", async () => {
  await hush.key("return");
  await hush.waitFor("2 of 3 after Return", label("2 of 3"));
  expect(await marks("find-second")).toEqual(["yellow", "orange", "yellow"]);
  await hush.key("return", "shift");
  await hush.waitFor("1 of 3 after Shift+Return", label("1 of 3"));
  await hush.key("g", "cmd");
  await hush.waitFor("2 of 3 after Cmd+G", label("2 of 3"));
  await hush.key("g", "cmd", "shift");
  await hush.waitFor("1 of 3 after Cmd+Shift+G", label("1 of 3"));
  await hush.capture("find-bar");
});

test("text that matches nothing says No matches", async () => {
  await hush.type("z");
  const state = await hush.waitFor("No matches", label("No matches"));
  expect(state.find).toMatchObject({ text: "applez", matches: 0 });
});

test("Escape gives the page the keyboard, and Cmd+F brings the text back selected", async () => {
  await hush.key("escape");
  await hush.waitFor("the bar gone and the page focused", s => !s.find.shown && s.responder.inPage);
  await hush.key("f", "cmd");
  const state = await hush.waitFor("the find field again", s => s.find.shown && s.find.inField && s.find.label === "No matches");
  expect(state.find).toMatchObject({ text: "applez", selection: [0, 6] });
});

test("Escape takes the marks off and leaves the active match selected, as in Chromium", async () => {
  await hush.type("apple");
  await hush.waitFor("1 of 3 again", label("1 of 3"));
  await hush.key("return");
  await hush.waitFor("2 of 3 again", label("2 of 3"));
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.find.shown);
  expect(await marks("find-ended")).toEqual(["none", "none", "none"]);
  expect(await selected()).toBe("Apple");
  await hush.key("f", "cmd");
  await hush.waitFor("the bar back", s => s.find.shown && s.find.inField && / of 3$/.test(s.find.label));
});

test("switching to another tab closes the bar", async () => {
  await hush.type("apple");
  await hush.waitFor("the matches counted", s => / of 3$/.test(s.find.label));
  await hush.newTab(fixtures.url("/second"));
  await hush.waitFor("the new tab without the bar", s => s.page?.url === fixtures.url("/second") && !s.find.shown);
});

// Chromium starts a new find at the page's selection, a click's caret included, and at the top with none, whatever the scroll,
// so on a page scrolled down a find with no click lands on match 1 and one after a click past paragraph 12 on match 13.
test("a find on a page scrolled down starts at the top, or at the caret a click left", async () => {
  // The bar opens with its last text and searches it at once, so the text is set first on a page with no match.
  await hush.key("f", "cmd");
  await hush.waitFor("the find field", s => s.find?.shown && s.find.inField);
  await hush.type("needle");
  await hush.waitFor("No matches on Second", label("No matches"));
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.find.shown);

  const scrolled = async () => {
    await hush.newTab(fixtures.url("/needles"));
    await hush.waitFor("the needles", s => s.page?.title === "Needles" && !s.page.loading);
    const page = await hush.waitForPage("the needles page", p => p.url() === fixtures.url("/needles") && !seen.has(p));
    seen.add(page);
    await page.evaluate("scrollTo(0, 2050)");
    return page;
  };
  const seen = new Set<unknown>();
  let page = await scrolled();
  await hush.key("f", "cmd");
  await hush.waitFor("1 of 40 with no click", label("1 of 40"));
  expect(await page.evaluate("scrollY")).toBeLessThan(200);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.find.shown);

  page = await scrolled();
  const line = await page.evaluate(() => {
    const range = document.createRange();
    range.selectNodeContents(document.querySelectorAll("p")[11].firstChild!);
    return range.getBoundingClientRect().toJSON();
  });
  const pane = (await hush.state()).panes[0].frame;
  await hush.click(pane.x + line.right + 40, pane.y + line.y + line.height / 2);
  await hush.waitFor("the page focused", s => s.responder.inPage);
  expect(await page.evaluate("getSelection().type")).toBe("Caret");
  await hush.key("f", "cmd");
  await hush.waitFor("13 of 40 after the click", label("13 of 40"));
  expect(await page.evaluate("scrollY")).toBeGreaterThan(1500);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !s.find.shown);
});
