import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit, macprobe } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";

// S35 accessibility: assistive apps like Homerow and VoiceOver see Hush. The sidebar's rows and Space buttons are
// buttons, and a press on one does what a click does. The page tree stays off until an app sets AXManualAccessibility
// or AXEnhancedUserInterface on Hush, since it costs memory. Then a page's links show, and a press on one follows it.
// Taking the ask back drops them.
const fixtures = serveFixtures();
// A locked screen hides every app's windows from the Accessibility API, so these checks need an unlocked session.
const locked = macprobe("trusted").locked;
if (locked) console.log("skipping S35: the screen is locked");
let hush: Hush;
let formTab: string;
let secondTab: string;

beforeAll(async () => {
  hush = await Hush.launch("ax", { args: ["--hush-url", fixtures.url("/form")] });
  await hush.waitFor("the form", s => s.page?.title === "Form" && !s.page.loading);
  formTab = (await hush.state()).tabs.general.active;
  await hush.newTab(fixtures.url("/second"));
  const s = await hush.waitFor("the second tab", s => s.page?.title === "Second" && !s.page.loading);
  secondTab = s.tabs.general.active;
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

type AXNode = { path: string; role?: string; title?: string; description?: string; children?: AXNode[] };
const nodes = (): AXNode[] => {
  const out: AXNode[] = [];
  const walk = (n: AXNode) => { out.push(n); (n.children ?? []).forEach(walk); };
  walk(macprobe("ax", String(hush.pid), "40"));
  return out;
};
const named = (n: AXNode) => n.title ?? n.description ?? "";
const buttons = () => nodes().filter(n => n.role === "AXButton").map(named);
const links = () => nodes().filter(n => n.role === "AXLink");
const press = (role: string, name: string) => {
  const hit = nodes().find(n => n.role === role && named(n) === name);
  if (!hit) throw new Error(`no ${role} named ${name}`);
  expect(macprobe("press", String(hush.pid), hit.path).ok).toBe(true);
};
async function until<T>(what: string, read: () => T, done: (value: T) => boolean): Promise<T> {
  for (let i = 0; i < 40; i++) {
    const value = read();
    if (done(value)) return value;
    await Bun.sleep(250);
  }
  throw new Error(`timed out waiting for ${what}`);
}

test.skipIf(locked)("the sidebar's rows and Space buttons are buttons, and a press does what a click does", async () => {
  const hidden = await hush.axHidden();
  if (hidden) return console.log(`skipping an S35 check: ${hidden}`);
  expect(buttons()).toEqual(expect.arrayContaining(["Form", "Second", "New Tab", "General", "Campus"]));
  press("AXButton", "Form");
  await hush.waitFor("the form tab", s => s.tabs.general.active === formTab && s.page?.title === "Form");
  press("AXButton", "Campus");
  await hush.waitFor("Campus", s => s.space === "campus");
  press("AXButton", "General");
  const s = await hush.waitFor("General", s => s.space === "general" && s.tabs.general.active === formTab);
  expect(s.tabs.general.active).not.toBe(secondTab);
});

test.skipIf(locked)("a long list's rows with no view still show as buttons, and a press on one shows its tab", async () => {
  const hidden = await hush.axHidden();
  if (hidden) return console.log(`skipping an S35 check: ${hidden}`);
  for (let i = 0; i < 60; i++) await hush.call("sidebar.add", { space: "general", url: fixtures.url(`/second?long=${i}`), title: `Long ${i}` });
  let s = await hush.waitFor("the long list", s => s.sidebar.laidOut >= 62 && s.sidebar.realized < s.sidebar.laidOut);
  const far = s.sidebar.rows.find((r: any) => r.title === "Long 59");
  expect(far.view).toBe(false);
  expect(buttons()).toEqual(expect.arrayContaining(Array.from({ length: 60 }, (_, i) => `Long ${i}`)));
  press("AXButton", "Long 59");
  s = await hush.waitFor("Long 59 shown", s => s.tabs.general.active === far.id);
  expect(s.sidebar.rows.find((r: any) => r.id === far.id).view).toBe(true);
  press("AXButton", "Form");
  await hush.waitFor("the form tab", s => s.tabs.general.active === formTab && s.page?.title === "Form");
});

// WebKit builds a page's tree for any app that reads it and gives Hush no switch, so the links show before an app asks.
test.skipIf(locked)("the page tree shows with no ask, and a press on a link follows it", async () => {
  const hidden = await hush.axHidden();
  if (hidden) return console.log(`skipping an S35 check: ${hidden}`);
  const shown = await until("the form's links", () => links().map(named), names => names.includes("Courses"));
  expect(shown).toEqual(expect.arrayContaining(["Home", "Courses", "Grades", "Calendar", "Help"]));
  press("AXLink", "Courses");
  const s = await hush.waitFor("Courses followed", s => s.page?.url === fixtures.url("/second") && !s.page.loading);
  expect(s.tabs.general.active).toBe(formTab);
});
