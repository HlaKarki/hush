import { expect, test } from "bun:test";
import { failedLine, failedLoads, type FailedLoad } from "./loads";

const page = "http://127.0.0.1:4000/dashboard";
const load = (url: string, more: Partial<FailedLoad> = {}): FailedLoad => ({ method: "GET", url, status: 503, kind: "fetch", count: 1, ago: 4, ...more });

test("an empty record prints no line", () => {
  expect(failedLine([], page)).toBeNull();
});

test("one failed load prints its method, path, status and age, then the so", () => {
  expect(failedLine([load("http://127.0.0.1:4000/api/due")], page))
    .toBe("failed loads: GET /api/due 503 (4 s ago), so what the page shows may be missing data");
});

test("a load that failed again prints its count with its newest age", () => {
  expect(failedLine([load("http://127.0.0.1:4000/api/due"), load("http://127.0.0.1:4000/api/bookmarks?page=4", { status: 500, count: 3, ago: 1 })], page))
    .toBe("failed loads: GET /api/due 503 (4 s ago), GET /api/bookmarks?page=4 500 (3 times, 1 s ago), so what the page shows may be missing data");
});

test("past 3 loads the line counts the rest", () => {
  const five = [1, 2, 3, 4, 5].map(n => load(`http://127.0.0.1:4000/api/${n}`, { ago: n }));
  expect(failedLine(five, page)).toBe("failed loads: GET /api/1 503 (1 s ago), GET /api/2 503 (2 s ago), GET /api/3 503 (3 s ago), " +
    "and 2 more, so what the page shows may be missing data");
});

test("a same-origin load prints its path and query, another origin's its host and path", () => {
  expect(failedLine([load("https://api.studydesk.test:8443/v1/due?week=49", { method: "POST" })], page))
    .toBe("failed loads: POST api.studydesk.test:8443/v1/due 503 (4 s ago), so what the page shows may be missing data");
  expect(failedLine([load("http://localhost:4000/api/due")], page))
    .toBe("failed loads: GET localhost:4000/api/due 503 (4 s ago), so what the page shows may be missing data");
});

test("a secret in the query prints as … the way the url line does", () => {
  expect(failedLine([load("http://127.0.0.1:4000/api/due?token=abc123&week=49")], page))
    .toBe("failed loads: GET /api/due?token=…&week=49 503 (4 s ago), so what the page shows may be missing data");
});

test("a load that never answered prints its error in quotes without the stop", () => {
  expect(failedLine([load("http://127.0.0.1:9/", { status: undefined, error: "Could not connect to the server." })], page))
    .toBe(`failed loads: GET 127.0.0.1:9/ "Could not connect to the server" (4 s ago), so what the page shows may be missing data`);
});

test("a reply from an older Hush or a broken row reads as no failed loads", () => {
  expect(failedLoads(undefined)).toEqual([]);
  expect(failedLoads({ url: "x" })).toEqual([]);
  const good = { method: "GET", url: "http://a.test/x", status: 500, kind: "xhr", count: 2, ago: 1 };
  expect(failedLoads([good, { method: "GET", url: 5 }, { ...good, status: undefined }, null])).toEqual([good]);
});
