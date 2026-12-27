import { expect, test } from "bun:test";
import { Network, urlMatches } from "./network";
import type { Page } from "./page";

function heard(lines: Record<string, any>[]) {
  const events: [string, any][] = [];
  const network = new Network({ emit: (name: string, value: any) => events.push([name, value]) } as unknown as Page);
  for (const line of lines) network.heard(line);
  return events;
}

test("a pattern matches a URL the way Playwright's own matcher does", () => {
  expect(urlMatches("http://127.0.0.1:5000", "http://127.0.0.1:5000/")).toBe(true);
  expect(urlMatches("**/s.{js,css}", "http://a/s.css")).toBe(true);
  expect(urlMatches("**/api", "http://a/api?x=1")).toBe(false);
  expect(urlMatches(/api/, "http://a/api?x=1")).toBe(true);
  expect(urlMatches(url => url.searchParams.get("x") === "1", "http://a/api?x=1")).toBe(true);
});

test("a match runs Playwright's matcher and loads none of its other code", () => {
  expect(urlMatches("**/{a,b}/*", "http://a/b/c")).toBe(true);
  expect(Object.keys(require.cache).filter(path => path.includes("playwright-core"))).toEqual([]);
});

test("a redirect ends its first hop and links the next one, which takes the response", async () => {
  const events = heard([
    { type: "request", id: "7", url: "http://a/old", method: "GET", resourceType: "document" },
    { type: "response", id: "7", url: "http://a/old", status: 302 },
    { type: "request", id: "7.1", from: "7", url: "http://a/new", method: "GET", resourceType: "document" },
    { type: "response", id: "7.1", url: "http://a/new", status: 200 },
    { type: "requestfinished", id: "7.1" },
  ]);
  expect(events.map(([name, value]) => `${name} ${value.url()}`)).toEqual([
    "request http://a/old", "response http://a/old", "requestfinished http://a/old", "request http://a/new",
    "response http://a/new", "requestfinished http://a/new",
  ]);
  const last = events[3]![1];
  expect(last.redirectedFrom().url()).toBe("http://a/old");
  expect((await last.response()).status()).toBe(200);
  expect((await last.redirectedFrom().response()).status()).toBe(302);
});

test("a load that only finished has no response, and a failed one says why", async () => {
  const events = heard([
    { type: "request", id: "3", url: "http://a/i.png", method: "GET", resourceType: "image" },
    { type: "requestfinished", id: "3" },
    { type: "request", id: "4", url: "http://a/gone", method: "POST", resourceType: "fetch", postData: "{\"a\":1}", headers: { "content-type": "application/json" } },
    { type: "requestfailed", id: "4", error: "Could not connect to the server." },
  ]);
  expect(await events[0]![1].response()).toBe(null);
  expect(events[3]![0]).toBe("requestfailed");
  expect(events[3]![1].failure()).toEqual({ errorText: "Could not connect to the server." });
  expect(events[2]![1].postDataJSON()).toEqual({ a: 1 });
});

test("a load pushed out past 2000 open ones fails with the reason, so a wait on its response or its end settles", async () => {
  const lines: Record<string, any>[] = [
    { type: "request", id: "0", url: "http://a/poll", method: "GET", resourceType: "fetch" },
    { type: "response", id: "0", url: "http://a/poll", status: 200 },
    { type: "request", id: "1", url: "http://a/slow", method: "GET", resourceType: "fetch" },
  ];
  for (let i = 2; i <= 2000; i++) lines.push({ type: "request", id: String(i), url: `http://a/${i}`, method: "GET", resourceType: "image" });
  const events = heard(lines);
  const failed = events.filter(([name]) => name === "requestfailed").map(([, value]) => value);
  expect(failed.map(r => r.url())).toEqual(["http://a/poll"]);
  const reason = { errorText: "Hush stopped tracking this load after 2000 newer ones started, so its end is unknown" };
  expect(failed[0].failure()).toEqual(reason);
  expect((await failed[0].response()).status()).toBe(200);
  expect((await (await failed[0].response()).finished())?.message).toBe(reason.errorText);
  // The next push takes the load that never answered, and its response() settles with none.
  const more = heard([...lines, { type: "request", id: "2001", url: "http://a/2001", method: "GET", resourceType: "image" }]);
  const slow = more.find(([name, value]) => name === "requestfailed" && value.url() === "http://a/slow")![1];
  expect(await slow.response()).toBe(null);
});

// WebKit 22625 hands Hush no cookie headers at all, so only a line that carries them can show headers() leaving them out.
test("headers() leaves out the cookie headers that allHeaders(), headersArray() and headerValue() keep, as Playwright's do", async () => {
  const events = heard([
    { type: "request", id: "5", url: "http://a/me", method: "GET", resourceType: "fetch", headers: { accept: "*/*", cookie: "sid=s3cret", cookie2: "$Version=1" } },
    { type: "response", id: "5", url: "http://a/me", status: 200, headers: { "content-type": "text/plain", "set-cookie": "sid=s3cret; Path=/", "set-cookie2": "old=1" } },
  ]);
  const request = events[0]![1];
  const response = events[1]![1];
  expect(request.headers()).toEqual({ accept: "*/*" });
  expect(response.headers()).toEqual({ "content-type": "text/plain" });
  expect((await request.allHeaders()).cookie).toBe("sid=s3cret");
  expect((await response.allHeaders())["set-cookie"]).toBe("sid=s3cret; Path=/");
  expect((await request.headersArray()).map((h: any) => h.name)).toEqual(["accept", "cookie", "cookie2"]);
  expect(await request.headerValue("Cookie")).toBe("sid=s3cret");
  expect(await response.headerValues("set-cookie")).toEqual(["sid=s3cret; Path=/"]);
});
