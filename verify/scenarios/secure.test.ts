import { afterAll, beforeAll, expect, test } from "bun:test";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { serveTLS } from "../lib/tls";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";

// S52 Secure pages: a page whose certificate the engine trusts shows no marker in the address pill. A page with a certificate
// it doesn't trust gets the engine's warning and the Not Secure marker. Back to safety goes back in a tab with history and
// closes a tab with none, and Cmd+Shift+T brings that tab back at the address that failed. Advanced, then Proceed, loads the
// page with the marker still on. A load that fails shows Hush's page at the address that failed with the cause
// in one sentence, Back leaves it, Try Again and Cmd+R load the page once the server answers, and a stopped load shows none.
const fixtures = serveFixtures();
const safe = serveTLS("safe.test", "Safe");
const bad = serveTLS("bad.test", "Bad");
let hush: Hush;

// A server that drops each connection, holds it open or answers, since a test can't take the Mac offline.
function serveFlaky() {
  const flaky = { mode: "drop" as "drop" | "hold" | "answer", hits: 0, url: "", site: "", stop: () => {} };
  const held = new Set<Socket>();
  const body = "<!doctype html><title>Up</title><h1>Up</h1>";
  const server = createServer(socket => {
    flaky.hits += 1;
    held.add(socket);
    socket.on("close", () => held.delete(socket));
    socket.on("error", () => {});
    if (flaky.mode === "drop") return socket.destroy();
    socket.on("data", () => {
      if (flaky.mode === "answer") socket.end(`HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n${body}`);
    });
  }).listen(0, "127.0.0.1");
  const port = (server.address() as { port: number }).port;
  flaky.url = `http://127.0.0.1:${port}/`;
  flaky.site = `127.0.0.1:${port}`;
  flaky.stop = () => {
    for (const socket of held) socket.destroy();
    server.close();
  };
  return flaky;
}
const flaky = serveFlaky();

beforeAll(async () => {
  hush = await Hush.launch("secure", { args: ["--hush-url", fixtures.url("/hello"),
    "--host-resolver-rules=MAP safe.test 127.0.0.1, MAP bad.test 127.0.0.1", `--ignore-certificate-errors-spki-list=${safe.spki}`] });
  await hush.waitFor("the start tab", s => s.page?.title === "Hello");
});

afterAll(async () => {
  fixtures.stop();
  safe.stop();
  bad.stop();
  flaky.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const onSafe = (s: any) => s.page?.title === "Safe" && s.page.url === safe.url && s.page.security === "secure" && !s.toolbar.insecure.shown;
const warned = (s: any) => s.page?.title === "Privacy error" && s.page.url === bad.url && s.toolbar.insecure.shown;
// The engine draws its warning in an error document, which is the only page at this address.
// WebKit has no warning of its own, so Hush draws one with the same ids at the address that failed.
const warning = () => hush.waitForPage("the warning page", p => p.url() === bad.url, 10000);

test("a page with a certificate the engine trusts shows no marker", async () => {
  await hush.open(safe.url);
  const s = await hush.waitFor("the safe page with no marker", onSafe, 10000);
  expect(s.address).toBe(safe.site);
});

test("a certificate the engine doesn't trust gets its warning and the marker, and Back to safety goes back in a tab with history", async () => {
  const before = await hush.state();
  await hush.open(bad.url);
  await hush.waitFor("the warning with the marker", warned, 10000);
  await hush.capture("warning");
  await (await warning()).click("#primary-button");
  const s = await hush.waitFor("the safe page again", onSafe, 10000);
  expect(open(s).map(tab => tab.id)).toEqual(open(before).map(tab => tab.id));
});

test("Back to safety closes a tab with nowhere to go back to, and Cmd+Shift+T brings it back at the address that failed", async () => {
  const before = await hush.state();
  await hush.newTab(bad.url);
  await hush.waitFor("the warning in a new tab", s => warned(s) && open(s).length === open(before).length + 1, 10000);
  await (await warning()).click("#primary-button");
  const s = await hush.waitFor("the tab closed and the safe page shown", s => open(s).length === open(before).length && onSafe(s), 10000);
  expect(s.tabs.general.active).toBe(before.tabs.general.active);
  await hush.key("t", "cmd", "shift");
  await hush.waitFor("the warning back in its tab", s => warned(s) && open(s).length === open(before).length + 1, 10000);
});

test("Advanced, then Proceed, loads the page with the marker still on", async () => {
  const page = await warning();
  await page.click("#details-button");
  await page.click("#proceed-link");
  await hush.waitFor("the page past its warning", s =>
    s.page?.title === "Bad" && s.page.url === bad.url && s.page.security === "insecure" && s.toolbar.insecure.shown, 10000);
  await hush.capture("proceeded");
});

const failed = (s: any) => s.page?.url === flaky.url && s.page.title === "127.0.0.1" && !s.page.loading;
const up = (s: any) => s.page?.url === flaky.url && s.page.title === "Up" && !s.page.loading;
const failedPage = () => hush.waitForPage("Hush's page for the failed load", p => p.url() === flaky.url, 10000);
const text = async () => (await failedPage()).evaluate(() =>
  [document.querySelector("h1")?.textContent, document.getElementById("cause")?.textContent, (document.body as HTMLElement).innerText]);
const entries = async () => (await failedPage()).evaluate(() => history.length);

test("a load the server drops shows Hush's page at the address that failed, and Back leaves it", async () => {
  await hush.open(safe.url);
  await hush.waitFor("the safe page", onSafe, 10000);
  await hush.open(flaky.url);
  const s = await hush.waitFor("the page for the failed load", failed, 10000);
  expect(s.address).toBe(flaky.site);
  expect(s.page.security).toBe("none");
  expect(s.toolbar.insecure.shown).toBe(false);
  const [title, cause, all] = await text();
  expect(title).toBe("This page didn't load");
  expect(cause).toBe("The site refused the connection or dropped it before it answered.");
  expect(all).toContain("127.0.0.1");
  expect(all).toContain("Try Again");
  expect(all).not.toMatch(/NSURL|Domain|-1\d\d\d|—|–|--|·/);
  await hush.capture("failed");
  const count = await entries();
  await hush.key("[", "cmd");
  await hush.waitFor("the page before the failed one", onSafe, 10000);
  await hush.key("]", "cmd");
  const again = await hush.waitFor("the failed page again", s => failed(s) && s.page.canGoBack && !s.page.canGoForward, 10000);
  expect(again.address).toBe(flaky.site);
  expect(await entries()).toBe(count);
});

test("Cmd+R and Try Again load the page once the server answers, and a failed try keeps the page", async () => {
  const [before, count] = [flaky.hits, await entries()];
  await hush.key("r", "cmd");
  await hush.waitFor("another try that failed", s => flaky.hits > before && failed(s), 10000);
  expect((await text())[1]).toBe("The site refused the connection or dropped it before it answered.");
  flaky.mode = "answer";
  await hush.key("r", "cmd");
  await hush.waitFor("the page loaded by Cmd+R", up, 10000);
  flaky.mode = "drop";
  await hush.key("r", "cmd");
  await hush.waitFor("the failed page in place of the loaded one", failed, 10000);
  flaky.mode = "answer";
  await (await failedPage()).click("#reload-button");
  const s = await hush.waitFor("the page loaded by Try Again", up, 10000);
  expect(s.page.canGoForward).toBe(false);
  // Each try takes the failed page's own entry, so one step back leaves the address.
  expect(await entries()).toBe(count);
  await hush.key("[", "cmd");
  await hush.waitFor("one step back to the page before", onSafe, 10000);
  await hush.key("]", "cmd");
  await hush.waitFor("the loaded page again", up, 10000);
});

test("a load the user stops shows no page", async () => {
  flaky.mode = "hold";
  const before = flaky.hits;
  await hush.open(`${flaky.url}held`);
  await hush.waitFor("the held load", s => flaky.hits > before && s.page?.loading, 10000);
  await hush.key(".", "cmd");
  await hush.waitFor("the page as it was", up, 10000);
  // Hush would load its page right after the stop, so a round trip to the page comes before the second look.
  expect(await (await failedPage()).evaluate(() => document.querySelector("h1")?.textContent)).toBe("Up");
  const s = await hush.state();
  expect(up(s)).toBe(true);
  expect(s.page.canGoForward).toBe(false);
});

test("an address Hush serves no page for shows Hush's page naming the pages it has", async () => {
  for (const address of ["chrome://settings", "hush://nothing"]) {
    await hush.open(address);
    const s = await hush.waitFor(`Hush's page at ${address}`, s => s.page?.url === address && s.page.title === address && !s.page.loading, 10000);
    expect(s.address).toBe(address);
    const page = await hush.waitForPage(address, p => p.url() === address, 10000);
    const [title, cause, all] = await page.evaluate(() =>
      [document.querySelector("h1")?.textContent, document.getElementById("cause")?.textContent, (document.body as HTMLElement).innerText]);
    expect(title).toBe("Hush has no page at this address");
    expect(cause).toBe("Hush's own pages are hush://extensions and hush://history.");
    expect(all).not.toContain("Try Again");
    expect(all).not.toMatch(/NSURL|Domain|-1\d\d\d|—|–|--|·/);
  }
  expect(hush.log()).toContain("load error page shown, noPage");
  await hush.capture("no-page");
});

const center = (f: any) => [f.x + f.w / 2, f.y + f.h / 2] as [number, number];
const shows = (url: string, title: string) => (s: any) => s.page?.url === url && s.page.title === title && !s.page.loading;
// The shown tab and its row keep what the page says. The row gets a title a main queue turn after the page, so this waits for it.
async function kept(url: string, title: string) {
  await hush.waitFor(`the row of ${url} to read ${title}`, s => {
    const tab = open(s).find(t => t.id === s.tabs.general.active);
    return tab?.url === url && tab.title === title && s.sidebar.rows.find((r: any) => r.id === tab.id)?.title === title;
  });
}

// Chromium commits its error page at the address it was sent to, so a load that fails before its commit keeps that address in Hush too.
test("a first load that fails keeps its address as the page's url, title and row: a refused port, and an extension's page after the uninstall", async () => {
  // Chromium refuses some ports as unsafe, so the refused one is a port a server just let go.
  const closed = Bun.listen({ hostname: "127.0.0.1", port: 0, socket: { data() {} } });
  const refused = `http://127.0.0.1:${closed.port}/refused?x=1`;
  closed.stop(true);
  await hush.newTab(refused);
  let s = await hush.waitFor("the refused load", shows(refused, "127.0.0.1"), 10000);
  expect(s.address).toBe(`127.0.0.1:${new URL(refused).port}`);
  await kept(refused, "127.0.0.1");

  const { id } = await hush.call("debug.extension", { path: join(import.meta.dir, "../lib/extension") });
  const popup = `chrome-extension://${id}/popup.html`, page = `chrome-extension://${id}/page.html`;
  await hush.newTab(popup);
  await hush.waitFor("the extension's page", s => s.page?.url === popup && !s.page.loading, 10000);
  await hush.key("w", "cmd");
  await hush.waitFor("the extension's tab closed", s => !open(s).some(t => t.url === popup));
  await hush.newTab("hush://extensions");
  const manager = await hush.waitForPage("the extension list", p => p.url().includes("://extensions"), 8000);
  manager.evaluate(id => (globalThis as any).webkit.messageHandlers.hushExtensions.postMessage({ verb: "remove", id }), id).catch(() => {});
  const asked = await hush.waitFor("the remove prompt", s => s.permission?.title === "Remove “Hush Verify”?", 8000);
  await hush.click(...center(asked.permission.allow));
  await hush.waitFor("the extension removed", s => s.permission === null && hush.log().includes("extension removed: Hush Verify"), 8000);

  // A new tab on the gone extension's address is a first load with no history, as a pinned tab's is once its page closed.
  await hush.newTab(page);
  s = await hush.waitFor("a new tab on the gone extension's page", shows(page, page), 10000);
  expect(s.address).toBe(page);
  await kept(page, page);
  // A commit drops the failed load's address, and a page with no title of its own shows its address the way Chromium titles it.
  const untitled = fixtures.url("/untitled"), named = untitled.replace("http://", "");
  await hush.open(untitled);
  s = await hush.waitFor("a page with no title in the failed load's tab", shows(untitled, named), 10000);
  await kept(untitled, named);
  // The closed tab comes back with its history and its old title, which the failed load replaces.
  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the extension's tab back after the uninstall", shows(popup, popup), 10000);
  await kept(popup, popup);
  expect(hush.log().match(/navigation failed: other error, NSURLErrorDomain -1102/g)?.length).toBeGreaterThanOrEqual(2);
});
