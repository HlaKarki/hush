import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { catchLinks, frontApp, linkScheme } from "../lib/linkcatcher";
import { center } from "../lib/sidebar";

// S24 links into other apps: a link on the user's tab that a Mac app handles asks the user first, Open hands it to the app once,
// and the ask goes away when the page moves on. LinkCatcher stands in for Zoom or Teams and never takes focus.
const fixtures = serveFixtures();
const port = new URL(fixtures.url("/")).port;
let hush: Hush;
let links: ReturnType<typeof catchLinks>;

beforeAll(async () => {
  links = catchLinks();
  hush = await Hush.launch("applinks", { args: ["--hush-url", fixtures.url("/applink")] });
  await hush.waitFor("the app link page", s => s.page?.title === "App link" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  links.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const clickLink = async () => {
  const card = (await hush.state()).sidebar.card;
  await hush.click(card.x + card.w / 2, card.y + card.h / 2);
  return hush.waitFor("the app link prompt", s => s.permission !== null);
};

test("a link into an app asks first, and Cancel opens nothing", async () => {
  const shown = await clickLink();
  expect(shown.permission).toMatchObject({
    site: `127.0.0.1:${port}`, title: `127.0.0.1:${port} wants to`, lines: ["Open LinkCatcher"], buttons: ["Cancel", "Open"],
  });
  await hush.capture("app-link-prompt");
  await hush.click(...center(shown.permission.deny));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  await Bun.sleep(1000);
  expect(links.opened()).toEqual([]);
});

test("Open hands the link to the app once, without taking focus", async () => {
  const shown = await clickLink();
  await hush.click(...center(shown.permission.allow));
  await hush.waitFor("the prompt gone", s => s.permission === null);
  for (let i = 0; i < 50 && links.opened().length === 0; i++) await Bun.sleep(100);
  expect(links.opened()).toEqual([`${linkScheme}://join?n=2`]);
  expect(frontApp()).not.toContain("LinkCatcher");

  const again = await clickLink();
  expect(again.permission.lines).toEqual(["Open LinkCatcher"]);
  await hush.click(...center(again.permission.close));
  await hush.waitFor("the prompt gone", s => s.permission === null);
});

test("moving to another page or closing the tab drops the ask and opens nothing", async () => {
  await clickLink();
  await hush.open(fixtures.url("/hello"));
  const left = await hush.waitFor("the prompt gone", s => s.page.title === "Hello" && s.permission === null);
  expect(left.asks).toEqual([]);

  await hush.newTab(fixtures.url("/applink"));
  const tabs = (await hush.waitFor("the second app link tab", s => s.page?.title === "App link" && !s.page.loading)).tabs.general.open.length;
  await clickLink();
  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the tab and its ask gone", s => s.tabs.general.open.length === tabs - 1 && s.asks.length === 0);
  expect(closed.permission).toBeNull();
  await Bun.sleep(1000);
  expect(links.opened()).toEqual([`${linkScheme}://join?n=2`]);
  expect(hush.log().match(/app link ask dropped/g)).toHaveLength(2);
});
