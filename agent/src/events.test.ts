import { expect, test } from "bun:test";
import { foldRepeats } from "./events";

test("a repeated console or uncaught error shows once with its count, where it first showed", () => {
  const tea = { type: "console", page: "p1", text: "no tea" };
  const went = { type: "navigated", page: "p2", url: "http://a.test/" };
  const folded = foldRepeats([tea, went, tea, { type: "console", page: "p2", text: "no tea" }, { type: "pageerror", page: "p1", text: "no tea" },
    went, tea, { type: "pageerror", page: "p1", text: "no tea" }]);
  expect(folded).toEqual([
    { event: tea, times: 3 }, { event: went, times: 1 }, { event: { type: "console", page: "p2", text: "no tea" }, times: 1 },
    { event: { type: "pageerror", page: "p1", text: "no tea" }, times: 2 }, { event: went, times: 1 },
  ]);
  expect(foldRepeats([])).toEqual([]);
});
