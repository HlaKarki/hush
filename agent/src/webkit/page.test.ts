import { expect, test } from "bun:test";
import { inFlight, type WkEvent } from "./page";

const nav = (...phases: string[]): WkEvent[] => phases.map((phase, seq) => ({ type: "nav", seq, phase }));

test("a load is in flight while more loads started than ended since the last finish", () => {
  expect(inFlight(nav("start", "start", "fail"))).toBe(true);
  expect(inFlight(nav("start", "fail"))).toBe(false);
  expect(inFlight(nav("start", "start", "fail", "fail"))).toBe(false);
  expect(inFlight(nav("start", "fail", "start"))).toBe(true);
  // A start whose end never came before a finished load isn't still loading.
  expect(inFlight(nav("start", "start", "commit", "finish", "start", "fail"))).toBe(false);
  // The goto's own start can come before the end of the load it replaces.
  expect(inFlight(nav("finish", "start", "start", "fail"))).toBe(true);
  expect(inFlight(nav("start", "commit", "start", "commit", "fail"))).toBe(false);
  expect(inFlight(nav("start", "commit", "start", "fail"))).toBe(true);
  expect(inFlight(nav("fail", "start", "fail"))).toBe(false);
});
