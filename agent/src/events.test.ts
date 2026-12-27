import { expect, test } from "bun:test";
import { foldRepeats } from "./events";

test("a repeated console error, uncaught error, refusal or missed click shows once with its count, where it first showed", () => {
  const missed = { type: "missed", page: "p1", x: 20, y: 30, through: false };
  expect(foldRepeats([missed, missed, { ...missed, y: 90 }])).toEqual([{ event: missed, times: 2 }, { event: { ...missed, y: 90 }, times: 1 }]);
  const tea = { type: "console", page: "p1", text: "no tea" };
  const went = { type: "navigated", page: "p2", url: "http://a.test/" };
  const where = { type: "refused", kind: "permission", detail: "location", origin: "http://a.test" };
  const folded = foldRepeats([tea, went, tea, { type: "console", page: "p2", text: "no tea" }, { type: "pageerror", page: "p1", text: "no tea" },
    where, { ...where, detail: "camera" }, went, tea, { ...where }, { type: "pageerror", page: "p1", text: "no tea" }, { ...where, origin: "http://b.test" }]);
  expect(folded).toEqual([
    { event: tea, times: 3 }, { event: went, times: 1 }, { event: { type: "console", page: "p2", text: "no tea" }, times: 1 },
    { event: { type: "pageerror", page: "p1", text: "no tea" }, times: 2 }, { event: where, times: 2 },
    { event: { ...where, detail: "camera" }, times: 1 }, { event: went, times: 1 }, { event: { ...where, origin: "http://b.test" }, times: 1 },
  ]);
  expect(foldRepeats([])).toEqual([]);
});
