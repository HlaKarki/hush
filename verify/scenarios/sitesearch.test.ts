import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S43 site search: a Space's profile gets starter sites in its search engine list, typing the start of one
// offers "Search <site>" right under the typed row, and Tab turns the bar into a search of that site. Backspace in the
// empty field goes back, and a starter the user removes stays removed after a relaunch.
const fixtures = serveFixtures();
const args = ["--hush-url", fixtures.url("/hello")];
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("sitesearch", { args });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
});

afterAll(async () => {
  fixtures.stop();
  if (hush?.alive()) {
    const quit = await hush.quit();
    expectQuit(quit);
  }
  hush?.dropProfile();
});

const bar = (s: any) => s.commandBar;

async function openBar() {
  await hush.key("t", "cmd");
  return hush.waitFor("the command bar", s => bar(s).shown && bar(s).inField && bar(s).text === "");
}

test("the start of a starter site's name offers Search <site> right under the typed row", async () => {
  const spaces = JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8"));
  // The starters belong to the profile, so Spaces that share it get them once.
  const general = spaces.spaces.find((s: any) => s.id === "general");
  expect(spaces.profiles[general.profile].searchSeed).toBe(1);
  expect(general.searchSeed).toBeUndefined();
  expect(hush.log()).toContain("site search seeded 8 starters");

  await openBar();
  await hush.type("youtu");
  const s = await hush.waitFor("the YouTube row", s => bar(s).rows[1]?.kind === "site");
  expect(bar(s).rows[0]).toMatchObject({ kind: "search", title: "youtu" });
  expect(bar(s).rows[1]).toMatchObject({ title: "Search YouTube", detail: "", target: { site: "youtube.com" }, key: "⇥" });
  const row = bar(s).rows[1];
  const right = row.frame.x + row.frame.w - (row.keyFrame.x + row.keyFrame.w);
  expect(right).toBeGreaterThanOrEqual(0);
  expect(right).toBeLessThan(16);
  expect(row.keyFrame.y).toBeGreaterThanOrEqual(row.frame.y);
  expect(row.keyFrame.y + row.keyFrame.h).toBeLessThanOrEqual(row.frame.y + row.frame.h);
  expect(bar(s).rows.filter((r: any) => r.kind === "site")).toHaveLength(1);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});

test("Tab searches the matched site, and Return opens its results in a new tab", async () => {
  const added = await hush.call("debug.siteSearch", { add: ["Fixture", "fixture.test", fixtures.url("/lookup") + "?q=%s"] });
  expect(added.sites.map((s: any) => s.keyword)).toContain("fixture.test");
  const before = await openBar();
  const open = before.tabs.general.open.length;
  await hush.type("fixture");
  await hush.waitFor("the Fixture row", s => bar(s).rows[1]?.title === "Search Fixture");
  await hush.key("tab");
  let s = await hush.waitFor("site mode", s => bar(s).site?.name === "Fixture");
  expect(bar(s)).toMatchObject({ text: "", placeholder: "Search Fixture", inField: true, rows: [] });
  expect(bar(s).pill).not.toBeNull();
  expect(bar(s).pill.x + bar(s).pill.w).toBeLessThan(bar(s).field.x + 1);

  await hush.type("cats and dogs");
  s = await hush.waitFor("the site's typed row", s => bar(s).rows[0]?.title === "cats and dogs");
  expect(bar(s).rows[0]).toMatchObject({ kind: "search", detail: "Fixture Search" });
  expect(bar(s).rows[0].target.url).toBe(fixtures.url("/lookup") + "?q=cats+and+dogs");
  await hush.capture("site-search");
  await hush.key("return");
  s = await hush.waitFor("the results tab", s => s.page?.title === "Found cats and dogs" && !bar(s).shown);
  expect(s.tabs.general.open).toHaveLength(open + 1);
});

test("Backspace deletes text, and only in the empty field does it leave the site search", async () => {
  await openBar();
  await hush.type("fixturez");
  await hush.waitFor("the typed text", s => bar(s).text === "fixturez");
  await hush.key("delete");
  await hush.waitFor("the Fixture row", s => bar(s).text === "fixture" && bar(s).rows[1]?.title === "Search Fixture");
  await hush.key("tab");
  await hush.waitFor("site mode", s => bar(s).site?.keyword === "fixture.test" && bar(s).text === "");
  await hush.type("ca");
  await hush.key("delete");
  await hush.waitFor("one letter left", s => bar(s).text === "c" && bar(s).rows[0]?.title === "c");
  await hush.key("delete");
  let s = await hush.waitFor("an empty site search", s => bar(s).text === "" && bar(s).rows.length === 0);
  expect(bar(s).site?.name).toBe("Fixture");
  await hush.key("delete");
  s = await hush.waitFor("the plain bar again", s => bar(s).site === null && bar(s).text === "fixture" && bar(s).rows[1]?.kind === "site");
  expect(bar(s).pill).toBeNull();
  expect(bar(s).placeholder).not.toBe("Search Fixture");
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});

test("a starter the user removes stays removed after a relaunch", async () => {
  const left = await hush.call("debug.siteSearch", { remove: "youtube.com" });
  expect(left.sites.map((s: any) => s.keyword)).not.toContain("youtube.com");
  const quit = await hush.quit();
  expectQuit(quit);

  hush = await Hush.launch("sitesearch", { args, dir: hush.dir });
  await hush.waitFor("the restored results tab", s => s.page?.title === "Found cats and dogs");
  // hush.log keeps the first launch's lines, so the seed line must still be the only one.
  expect(hush.log().match(/site search seeded/g)).toHaveLength(1);
  await openBar();
  await hush.type("youtu");
  // The site row comes with the typed row, before the engine answers, so its absence here is final.
  const s = await hush.waitFor("the typed row", s => bar(s).rows[0]?.title === "youtu");
  expect(bar(s).rows.some((r: any) => r.kind === "site")).toBe(false);
  await hush.key("escape");
  await hush.waitFor("the bar gone", s => !bar(s).shown);
});
