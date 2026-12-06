import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";

// S32 hung pages: a tab whose page stops answering asks the user to Wait or Reload at the top of its page, for the shown tab
// only. The prompt goes when the page answers, Wait starts the check again, and Reload or a cross-site
// address leaves the hung renderer. Force Reload (Shift+Cmd+R) skips the cache, on a hung page too.
const fixtures = serveFixtures();
const host = new URL(fixtures.url("/")).hostname;
const port = new URL(fixtures.url("/")).port;
let hush: Hush;

beforeAll(async () => {
  hush = await Hush.launch("hung", { cdp: false, args: ["--hush-url", fixtures.url("/hang?ms=20000")] });
  await hush.waitFor("Hang", s => s.page?.title === "Hang" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const life = (s: any, id: string) => open(s).find(t => t.id === id)?.life;

// Seconds from the last hang's key to its prompt.
let hangTook = 0;

// The page's key handler loops, so the key is never answered and the hang check fires about 16 s later.
async function hang() {
  const keyed = performance.now();
  await hush.key("h");
  const s = await hush.waitFor("the prompt", s => s.hung !== null, 25000);
  hangTook = (performance.now() - keyed) / 1000;
  return s;
}

test("a page that stops answering shows the prompt at the top of its page, and the prompt goes once the page answers", async () => {
  const url = fixtures.url("/hang?ms=20000");
  await hush.call("debug.motion", { clear: true });
  const hung = await hang();
  // The prompt shows up 16 s after the user's key, so it grows in once instead of popping, though each stage refresh shows it again.
  expect(hung.motion.filter((m: any) => m.view === "hung")).toEqual([{ view: "hung", kind: "enter", duration: 0.18, scale: 0.97, reduced: false }]);
  const id = hung.tabs.general.active;
  expect(hung.hung).toMatchObject({ title: `${host} isn't responding`, line: "Wait for it, or reload it and lose anything unsaved." });
  expect(hung.hung.buttons).toEqual([["Wait", "plain"], ["Reload", "primary"]]);
  expect(life(hung, id)).toBe("hung");
  const { frame, wait, reload } = hung.hung, card = hung.sidebar.card;
  expect(frame.x + frame.w / 2).toBeCloseTo(card.x + card.w / 2, 0);
  expect(frame.y).toBe(card.y + 10);
  for (const button of [wait, reload]) {
    expect(button.x).toBeGreaterThanOrEqual(frame.x);
    expect(button.y + button.h).toBeLessThanOrEqual(frame.y + frame.h);
  }
  expect(wait.x + wait.w).toBeLessThan(reload.x);
  // A toast shows at the top center too, so one that comes while the prompt is up starts 8 pt under it.
  await hush.key("c", "cmd", "shift");
  const noted = await hush.waitFor("the copy's toast", s => s.toast.shown && s.toast.text === "Copied URL");
  expect(noted.toast.frame.y).toBe(frame.y + frame.h + 8);
  await hush.capture("hung");
  // The pointer holds the toast until the prompt goes, and a showing toast never moves back up.
  const pill = noted.toast.frame;
  await hush.hover(pill.x + pill.w / 2, pill.y + pill.h / 2);

  const back = await hush.waitFor("the page answering", s => s.hung === null && s.page.title === "Back", 10000);
  expect(back.toast).toMatchObject({ shown: true, held: true });
  expect(back.toast.frame.y).toBe(pill.y);
  await hush.hover(pill.x + pill.w / 2, pill.y + 300);
  await hush.waitFor("the toast gone once the pointer left", s => !s.toast.shown);
  expect(life(back, id)).toBe("alive");
  expect(hush.log()).toContain(`page stopped responding at ${url}`);
  expect(hush.log()).toContain(`page responding again at ${url}`);
});

test("a page hung for good keeps its prompt with its tab, Wait hides it until Hush checks again, and Reload brings the page back", async () => {
  const url = fixtures.url("/hang");
  await hush.open(url);
  await hush.waitFor("Hang", s => s.page.url === url && s.page.title === "Hang" && !s.page.loading);
  const first = await hang();
  const id = first.tabs.general.active;
  const keyed = hangTook;

  await hush.newTab(fixtures.url("/second"));
  const away = await hush.waitFor("Second", s => s.page.title === "Second" && !s.page.loading);
  expect(away.hung).toBeNull();
  expect(life(away, id)).toBe("hung");
  await hush.click(...center(row(away, id).frame));
  const again = await hush.waitFor("the prompt with its tab", s => s.tabs.general.active === id && s.hung !== null);

  const clicked = performance.now();
  await hush.click(...center(again.hung.wait));
  const waited = await hush.waitFor("Wait", s => s.hung === null);
  expect(life(waited, id)).toBe("alive");
  const rearmed = await hush.waitFor("the prompt after Wait", s => s.hung !== null, 25000);
  const afterWait = (performance.now() - clicked) / 1000;
  // Chromium asks 16 s after the unanswered input and again 16 s after Wait, so Hush's own check holds that time.
  console.log(`hang prompt ${keyed.toFixed(2)} s after the key, ${afterWait.toFixed(2)} s after Wait`);
  for (const took of [keyed, afterWait]) {
    expect(took).toBeGreaterThanOrEqual(15.5);
    expect(took).toBeLessThanOrEqual(17.5);
  }

  await hush.click(...center(rearmed.hung.reload));
  const reloaded = await hush.waitFor("the page reloaded", s => s.hung === null && s.page.title === "Hang" && !s.page.loading && life(s, id) === "alive");
  expect(reloaded.crash).toBeNull();
  expect(hush.log()).toContain(`page reloaded after it stopped responding at ${url}`);
  expect(hush.log()).not.toContain("page crashed");
});

test("a cross-site address leaves a hung page", async () => {
  const hung = await hang();
  const id = hung.tabs.general.active;
  const away = `http://localhost:${port}/second`;
  await hush.open(away);
  const loaded = await hush.waitFor("Second", s => s.page.url === away && s.page.title === "Second" && !s.page.loading);
  expect(loaded.hung).toBeNull();
  expect(life(loaded, id)).toBe("alive");
  expect(loaded.tabs.general.active).toBe(id);
});

test("Shift+Cmd+R reloads past the cache, a hung page too, and Cmd+R doesn't", async () => {
  const url = fixtures.url("/hang");
  const sent = () => fixtures.cacheControl("/hang");
  const reloads = () => hush.log().split(`page reloaded after it stopped responding at ${url}\n`).length - 1;
  await hush.open(url);
  await hush.waitFor("Hang", s => s.page.url === url && s.page.title === "Hang" && !s.page.loading);
  const reload = async (...mods: string[]) => {
    const count = sent().length;
    await hush.key("r", ...mods);
    // A state read just before the reload started still says not loading, so the request wait comes first.
    await hush.waitFor("the reload's request", () => sent().length === count + 1);
    const done = await hush.waitFor("the reload", s => s.page.title === "Hang" && !s.page.loading && s.hung === null);
    return { header: sent().at(-1), state: done };
  };
  // WebKit sends no Cache-Control on a plain reload and repeats a forced reload's no-cache after it, so the plain one goes first.
  const plain = (await reload("cmd")).header;
  expect(plain).not.toBe("no-cache");
  expect((await reload("cmd", "shift")).header).toBe("no-cache");

  const hung = await hang();
  const id = hung.tabs.general.active;
  const before = reloads();
  const { header, state } = await reload("cmd", "shift");
  expect(header).toBe("no-cache");
  expect(life(state, id)).toBe("alive");
  expect(state.crash).toBeNull();
  expect(reloads()).toBe(before + 1);
});
