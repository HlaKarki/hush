import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { randomBytes } from "node:crypto";
import { createServer } from "node:http";
import type { Page } from "playwright";
import { crx3, packKey, zipFolder } from "../lib/crx";
import { Hush, expectQuit, runDir } from "../lib/hush";
import { center, row } from "../lib/sidebar";

// S33's store page: on a store item page the page's own Add button reads Add to Hush and asks under itself, counts the
// download, ends on Added to Hush and says a failure under itself, while the toolbar button keeps the same states. A
// stand-in store serves the item pages and the packed files, since a test instance never reaches the Chrome Web Store.
const folder = join(import.meta.dir, "../lib/extension");
const work = join(runDir, "packed-store");
mkdirSync(work, { recursive: true });
const itemHtml = readFileSync(join(import.meta.dir, "../lib/store-item.html"), "utf8");

type Answer = { file: Buffer; mode: "fast" | "length" | "none" } | { status: number };
const answers = new Map<string, Answer>();
const gates = new Map<string, { opened: Promise<void>; open: () => void }>();
const gate = (id: string) => {
  let open!: () => void;
  const opened = new Promise<void>(done => { open = done; });
  gates.set(id, { opened, open });
  return gates.get(id)!;
};
// Bun drops a stream's content-length, so the stand-in store runs on node:http to give percent a length to count against.
const server = createServer(async (request, reply) => {
  const url = new URL(request.url ?? "/", "http://127.0.0.1");
  if (url.pathname.startsWith("/store/detail/")) {
    const [, , , name, id] = url.pathname.split("/");
    const page = name === "plain" ? itemHtml.replace("<button type=\"button\" disabled>", "<button type=\"button\">") : itemHtml;
    reply.writeHead(200, { "content-type": "text/html" });
    return void reply.end(page.replace("<title>Stand-in store item</title>", `<title>${name} ${id}</title>`).replace("Stand-in Extension", name));
  }
  if (url.pathname.startsWith("/slow/")) {
    const id = url.pathname.slice(6);
    const answer = answers.get(id);
    if (!answer || "status" in answer) return void reply.writeHead(404).end();
    const half = Math.floor(answer.file.length * 0.9);
    reply.writeHead(200, { "content-type": "application/x-chrome-extension", ...(answer.mode === "length" ? { "content-length": answer.file.length } : {}) });
    reply.write(answer.file.subarray(0, half));
    await gates.get(id)?.opened;
    return void reply.end(answer.file.subarray(half));
  }
  if (url.pathname !== "/store/crx") return void reply.writeHead(500).end("no such page");
  const id = /^id=([a-p]{32})&uc$/.exec(url.searchParams.get("x") ?? "")?.[1] ?? "";
  const answer = answers.get(id);
  if (!answer) {
    reply.writeHead(404, { "content-type": "text/html" });
    return void reply.end("<html>no such extension</html>");
  }
  if ("status" in answer) return void reply.writeHead(answer.status).end();
  reply.writeHead(302, { location: `/slow/${id}` }).end();
});
await new Promise<void>(done => server.listen(0, "127.0.0.1", done));
const port = (server.address() as { port: number }).port;
const base = `http://127.0.0.1:${port}`;
const item = (name: string, id: string) => `${base}/store/detail/${name}/${id}`;

type Made = { id: string; name: string; crx: Buffer };
const make = (name: string, change: (manifest: any) => void = () => {}, pad = false): Made => {
  const key = packKey();
  const zip = zipFolder(folder, work, name.replace(/\W/g, "-"), {
    manifest: m => { m.name = name; m.version = "1.0"; m.action.default_title = name; change(m); },
    change: pad ? copy => writeFileSync(join(copy, "pad.bin"), randomBytes(1_300_000)) : undefined,
  });
  return { id: key.id, name, crx: crx3(readFileSync(zip), key) };
};
const stock = (made: Made, mode: "fast" | "length" | "none" = "fast") => {
  answers.set(made.id, { file: made.crx, mode });
  return made;
};

let hush: Hush;
beforeAll(async () => {
  hush = await Hush.launch("storepage", { args: ["--hush-url", `${base}/store/detail/start/${"a".repeat(32)}`, "--hush-store", `${base}/store/`] });
  await hush.waitFor("the start page", s => s.page?.url?.includes("/store/detail/start/") && !s.page.loading);
});
afterAll(async () => {
  server.closeAllConnections();
  server.close();
  expectQuit(await hush.quit());
  hush.dropProfile();
});

const offer = (s: any) => s.toolbar.store;
const till = async (what: string, test: () => boolean | Promise<boolean>, rounds = 100) => {
  for (let i = 0; i < rounds; i++) {
    if (await test()) return;
    await Bun.sleep(50);
  }
  throw new Error(`timed out waiting for ${what}`);
};
const pageOf = async (id: string) => {
  await hush.waitForPage(`the item ${id}`, p => p.url().includes(id));
  return hush.pages().filter(p => p.url().includes(id)).at(-1)!;
};
const label = (page: Page) => page.evaluate(() => {
  const shown = [...document.querySelectorAll("main")].find(m => (m as HTMLElement).style.display !== "none");
  return (shown ?? document).querySelector(".head button span[jsname]")?.textContent ?? null;
});
const buttonBox = (page: Page) => page.evaluate(() => {
  const shown = [...document.querySelectorAll("main")].find(m => (m as HTMLElement).style.display !== "none");
  const at = (shown ?? document).querySelector(".head button")!.getBoundingClientRect();
  return { x: at.x, y: at.y, w: at.width, h: at.height };
});
const noteUnder = (page: Page) => page.evaluate(() => document.querySelector('[role="status"]')?.textContent ?? "");
const pressPage = async (page: Page) => {
  const [at, { sidebar: { card } }] = [await buttonBox(page), await hush.state()];
  await hush.click(card.x + at.x + at.w / 2, card.y + at.y + at.h / 2);
};
const states = (id: string) => hush.log().split(`store page state: ${id}`).length - 1;
const adds = (id: string) => hush.log().split(`store page add: ${id}`).length - 1;
const open = async (name: string, id: string) => {
  await hush.newTab(item(name, id));
  const page = await pageOf(id);
  await hush.waitFor(`${name} loaded`, s => s.page?.url?.includes(id) && !s.page.loading);
  return page;
};
const asked = (name: string) => hush.waitFor(`the ask for ${name}`, s => s.permission?.title === `Add “${name}”?`);
const here = async (id: string) => (await hush.call("debug.extensions", { space: "general" })).list.some((e: any) => e.id === id);
const widths: number[][] = [];
let alphaID = "";
const show = async (id: string, which: "first" | "last" = "last") => {
  const tabs = (await hush.state()).tabs.general.open.filter((t: any) => t.url?.includes(id));
  const tab = which === "first" ? tabs[0] : tabs.at(-1);
  await hush.click(...center(row(await hush.state(), tab.id).frame));
  await hush.waitFor("the tab in front", s => s.tabs.general.active === tab.id);
};

test("the page's button reads Add to Hush, the banner and the switch-to-Chrome bubble are gone, and the toolbar button reads the same", async () => {
  const alpha = stock(make("Hush Alpha", () => {}, true));
  alphaID = alpha.id;
  const page = await open("alpha", alpha.id);
  await till("the button's words", async () => (await label(page)) === "Add to Hush");
  const state = await hush.waitFor("the toolbar's offer", s => offer(s).shown && offer(s).enabled);
  expect(offer(state)).toMatchObject({ title: "Add to Hush", enabled: true });
  expect(await page.evaluate(() => getComputedStyle(document.querySelector(".banner")!).display)).toBe("none");
  expect(await page.evaluate(() => getComputedStyle(document.querySelector(".bubble")!).display)).toBe("none");
  expect(await page.evaluate(() => (document.querySelector(".head button") as HTMLButtonElement).disabled)).toBe(false);
  expect(states(alpha.id)).toBe(1);
  widths.push([(await buttonBox(page)).w, offer(state).frame.w]);
});

test("a click opens the ask under the button with All Spaces on, and a manifest that asks for the debugger shows its Limited sentence", async () => {
  expect((await hush.call("space.create", { name: "Apart", from: "new" })).space.id).toBe("apart");
  const beta = stock(make("Hush Beta", m => { m.permissions = [...(m.permissions ?? []), "debugger"]; }));
  const page = await open("beta", beta.id);
  await till("the button's words", async () => (await label(page)) === "Add to Hush");
  await pressPage(page);
  const ask = await asked("Hush Beta");
  expect(ask.permission.everywhere).toMatchObject({ on: true });
  expect(ask.permission.limits).toEqual(["It attaches a debugger to pages, which Hush can't do, so its page inspection won't work."]);
  expect(ask.permission.lines).toContain("It attaches a debugger to pages, which Hush can't do, so its page inspection won't work.");
  const button = await buttonBox(page), card = ask.sidebar.card, panel = ask.permission.frame;
  expect(panel.y).toBeGreaterThanOrEqual(card.y + button.y + button.h);
  expect(panel.y).toBeLessThan(card.y + button.y + button.h + 40);
  expect(panel.x + panel.w).toBeCloseTo(card.x + button.x + button.w, -1);
  await hush.capture("add-ask");
  await hush.click(...center(ask.permission.deny));
  await hush.waitFor("the ask gone", s => s.permission === null);
  expect(await here(beta.id)).toBe(false);
  expect(await label(page)).toBe("Add to Hush");
});

test("a download with a length counts percent on both buttons, and one with no length counts megabytes", async () => {
  const alpha = alphaID;
  const made = answers.get(alpha) as { file: Buffer };
  const counted = async (id: string, name: string, words: RegExp) => {
    const page = await open(name, id);
    const hold = gate(id);
    await hush.waitFor("the offer", s => s.page?.url?.includes(id) && offer(s).enabled);
    await pressPage(page);
    await till("the page counting", async () => words.test((await label(page)) ?? "")).catch(async error => {
      throw new Error(`${error.message}: label ${await label(page)}, ${hush.log().split("\n").filter(l => /store|extension/.test(l)).slice(-8).join(" | ")}`);
    });
    const mid = await hush.waitFor("the toolbar counting", s => words.test(offer(s).title));
    expect(offer(mid).enabled).toBe(false);
    widths.push([(await buttonBox(page)).w, offer(mid).frame.w]);
    await hush.capture("store-page-adding");
    hold.open();
    return { page, hold };
  };
  answers.set(alpha, { file: made.file, mode: "length" });
  const { page } = await counted(alpha, "alpha", /^Adding \d+%$/);
  const percent = Number(/\d+/.exec((await label(page)) ?? "")![0]);
  expect(percent).toBeGreaterThan(20);
  expect(percent).toBeLessThanOrEqual(100);
  const ask = await asked("Hush Alpha");
  expect(ask.permission.everywhere).toMatchObject({ on: true });
  await hush.click(...center(ask.permission.allow));
  await till("it added", async () => (await label(page)) === "Added to Hush");
  await hush.waitFor("the toolbar added", s => offer(s).title === "Added to Hush" && !offer(s).enabled);

  const gamma = stock(make("Hush Gamma", () => {}, true), "none");
  const second = await open("gamma", gamma.id);
  await till("gamma's words", async () => (await label(second)) === "Add to Hush");
  const hold = gate(gamma.id);
  await pressPage(second);
  await till("megabytes", async () => /^Adding \d\.\d MB$/.test((await label(second)) ?? ""));
  await hush.waitFor("the toolbar in megabytes", s => /^Adding \d\.\d MB$/.test(offer(s).title));
  widths.push([(await buttonBox(second)).w, offer(await hush.state()).frame.w]);
  hold.open();
  await hush.click(...center((await asked("Hush Gamma")).permission.deny));
  await hush.waitFor("the ask gone and the offer back", s => s.permission === null && offer(s).title === "Add to Hush");
  expect(await here(gamma.id)).toBe(false);
});

test("after the add both buttons read Added to Hush, the toolbar button is pinned, and a note under it shows once", async () => {
  const alpha = alphaID;
  const state = await hush.waitFor("alpha added", s => s.extensions.actions.some((a: any) => a.id === alpha));
  const action = state.extensions.actions.find((a: any) => a.id === alpha);
  expect(action.pinned).not.toBeNull();
  expect(action.shown).toBe(true);
  expect(state.extensions.note).toMatchObject({ text: "Hush Alpha is in your toolbar" });
  const note = state.extensions.note.frame;
  expect(note.y).toBeGreaterThanOrEqual(action.frame.y + action.frame.h);
  const arrow = state.extensions.note.arrow;
  expect(arrow.x + arrow.w / 2).toBeGreaterThanOrEqual(action.frame.x);
  expect(arrow.x + arrow.w / 2).toBeLessThanOrEqual(action.frame.x + action.frame.w);
  expect(arrow.x).toBeGreaterThanOrEqual(note.x);
  expect(arrow.x + arrow.w).toBeLessThanOrEqual(note.x + note.w);
  await hush.capture("note");
  const page = hush.pages().filter(p => p.url().includes("alpha")).at(-1)!;
  expect(await label(page)).toBe("Added to Hush");
  const alphaTab = (await hush.state()).tabs.general.open.filter((t: any) => t.url?.includes("alpha")).at(-1);
  await hush.click(...center(row(await hush.state(), alphaTab.id).frame));
  await hush.waitFor("alpha in front", s => s.page?.url?.includes("alpha") && s.toolbar.store.title === "Added to Hush");
  await hush.capture("store-page-added");
  await till("the note to go", async () => (await hush.state()).extensions.note === null, 160);
  await hush.key("2", "ctrl");
  await hush.waitFor("another Space shown", s => s.space !== "general");
  await hush.key("1", "ctrl");
  const back = await hush.waitFor("General shown again with alpha's button", s => s.space === "general" && s.extensions.actions.some((a: any) => a.id === alpha));
  expect(back.extensions.note).toBeNull();
  widths.push([(await buttonBox(page)).w, offer(await hush.state()).frame.w]);
});

test("a failed download says so under the page's button with Try Again in the toast, and Try Again adds it", async () => {
  const delta = make("Hush Delta");
  answers.set(delta.id, { status: 503 });
  const page = await open("delta", delta.id);
  await till("delta's words", async () => (await label(page)) === "Add to Hush");
  await pressPage(page);
  const failed = await hush.waitFor("the toast", s => s.toast.shown && s.toast.text === "The Chrome Web Store answered with error 503. Nothing was added.");
  expect(failed.toast.action).toBe("Try Again");
  await till("the line under the button", async () => (await noteUnder(page)) === "The Chrome Web Store answered with error 503");
  const line = await page.evaluate(() => document.querySelector('[role="status"]')!.getBoundingClientRect().top);
  expect(line).toBeGreaterThan((await buttonBox(page)).y + (await buttonBox(page)).h);
  expect(await label(page)).toBe("Add to Hush");
  expect(offer(await hush.state())).toMatchObject({ title: "Add to Hush", enabled: true });
  await hush.capture("store-page-failed");
  // The line belongs to the page whose add failed, so a new tab on the same item shows none and a reload of the failed tab clears it.
  const other = await open("delta", delta.id);
  await till("the new tab's words", async () => (await label(other)) === "Add to Hush");
  await Bun.sleep(300);
  expect(await noteUnder(other)).toBe("");
  expect(await noteUnder(page)).toBe("The Chrome Web Store answered with error 503");
  await page.reload();
  await till("the failed tab's line gone", async () => (await label(page)) === "Add to Hush" && (await noteUnder(page)) === "");
  stock(delta);
  await show(delta.id, "first");
  await hush.click(...center(failed.toast.button));
  await hush.click(...center((await asked("Hush Delta")).permission.allow));
  await till("it added", async () => (await label(page)) === "Added to Hush");
  expect(await noteUnder(page)).toBe("");
  expect(await here(delta.id)).toBe(true);
});

test("while one item's download waits, a second item's page button is disabled, and it acts again once the first add ends", async () => {
  const theta = stock(make("Hush Theta", () => {}, true), "none");
  const iota = stock(make("Hush Iota"));
  const dead = (page: Page) => page.evaluate(() => (document.querySelector(".head button") as HTMLButtonElement).disabled);
  const first = await open("theta", theta.id);
  await till("theta's words", async () => (await label(first)) === "Add to Hush");
  const hold = gate(theta.id);
  await pressPage(first);
  await till("megabytes", async () => /^Adding \d\.\d MB$/.test((await label(first)) ?? ""));
  const second = await open("iota", iota.id);
  await till("iota's words", async () => (await label(second)) === "Add to Hush");
  await till("iota's button dead", async () => await dead(second));
  const before = adds(iota.id);
  await pressPage(second);
  await Bun.sleep(150);
  expect(adds(iota.id)).toBe(before);
  await show(theta.id);
  hold.open();
  await hush.click(...center((await asked("Hush Theta")).permission.deny));
  await hush.waitFor("the ask gone", s => s.permission === null);
  await show(iota.id);
  await till("iota's button alive", async () => !(await dead(second)));
  await pressPage(second);
  await hush.click(...center((await asked("Hush Iota")).permission.deny));
  await hush.waitFor("the ask gone", s => s.permission === null);
});

test("a store page with no dead button stays as the fixture drew it, and the toolbar button still adds", async () => {
  const epsilon = stock(make("Hush Epsilon"));
  const page = await open("plain", epsilon.id);
  const ready = await hush.waitFor("the toolbar's offer", s => s.page?.url?.includes(epsilon.id) && offer(s).shown && offer(s).enabled);
  expect(await label(page)).toBe("Add to Chrome");
  expect(await page.evaluate(() => getComputedStyle(document.querySelector(".banner")!).display)).not.toBe("none");
  await page.evaluate(() => (document.querySelector(".head button") as HTMLButtonElement).click());
  await till("the page's own click", async () => (await page.evaluate(() => (window as any).pageClicks)) === 1);
  await Bun.sleep(500);
  expect(adds(epsilon.id)).toBe(0);
  expect((await hush.state()).permission).toBeNull();
  await hush.click(...center(offer(ready).frame));
  const ask = await asked("Hush Epsilon");
  await hush.click(...center(ask.permission.allow));
  await hush.waitFor("the toolbar added", s => offer(s).title === "Added to Hush");
  expect(await label(page)).toBe("Add to Chrome");
});

test("another item opened in the same document keeps the old button until the store swaps its view, then gets its own state, and Back shows the first item added", async () => {
  const zeta = stock(make("Hush Zeta"));
  const eta = stock(make("Hush Eta"));
  const page = await open("zeta", zeta.id);
  await till("zeta's words", async () => (await label(page)) === "Add to Hush");
  await pressPage(page);
  await hush.click(...center((await asked("Hush Zeta")).permission.allow));
  await till("zeta added", async () => (await label(page)) === "Added to Hush");

  const clicks = adds(zeta.id) + adds(eta.id);
  const seen = states(eta.id);
  await page.evaluate(([path, name]) => (window as any).openItem(path, name, true, 200), [`/store/detail/eta/${eta.id}`, "eta"]);
  await till("the address to move", async () => (await hush.state()).page?.url?.includes(eta.id) === true, 20);
  expect(await label(page)).toBe("Added to Hush");
  expect(states(eta.id)).toBe(seen);
  await pressPage(page);
  await Bun.sleep(100);
  expect((await hush.state()).permission).toBeNull();
  expect(adds(zeta.id) + adds(eta.id)).toBe(clicks);
  await till("the new item's words", async () => (await label(page)) === "Add to Hush");
  expect(states(eta.id)).toBe(seen + 1);

  await pressPage(page);
  const ask = await asked("Hush Eta");
  await hush.click(...center(ask.permission.allow));
  await till("eta added", async () => (await label(page)) === "Added to Hush");
  expect(await here(eta.id)).toBe(true);

  await page.evaluate(path => (window as any).showItem(path, 0), `/store/detail/zeta/${zeta.id}`);
  await till("zeta's words back", async () => (await label(page)) === "Added to Hush" && (await hush.state()).page?.url?.includes(zeta.id) === true);
});

test("no button changes size across the states", async () => {
  const pages = widths.map(([w]) => Math.round(w)), bars = widths.map(([, w]) => Math.round(w));
  expect(widths.length).toBeGreaterThanOrEqual(4);
  expect(new Set(pages).size).toBe(1);
  expect(new Set(bars).size).toBe(1);
});
