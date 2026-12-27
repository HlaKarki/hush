import { afterEach, beforeEach, expect, jest, test } from "bun:test";
import { Clock } from "./clock";

let rings = 0;
const clock = (ms: number) => new Clock(ms, () => { rings++; });

beforeEach(() => { rings = 0; jest.useFakeTimers(); });
afterEach(() => { jest.useRealTimers(); });

test("a clock rings once its time ran, and only once", () => {
  const limit = clock(100);
  limit.run();
  jest.advanceTimersByTime(99);
  expect(rings).toBe(0);
  jest.advanceTimersByTime(1);
  expect(rings).toBe(1);
  limit.run();
  jest.advanceTimersByTime(1000);
  expect(rings).toBe(1);
});

test("held time costs nothing, and a second run or hold changes nothing", () => {
  const limit = clock(100);
  jest.advanceTimersByTime(500);
  for (let turn = 0; turn < 2; turn++) {
    limit.run();
    jest.advanceTimersByTime(30);
    limit.run();
    limit.hold();
    jest.advanceTimersByTime(5000);
    limit.hold();
  }
  expect(rings).toBe(0);
  limit.run();
  jest.advanceTimersByTime(39);
  expect(rings).toBe(0);
  jest.advanceTimersByTime(1);
  expect(rings).toBe(1);
});

test("a stopped clock never rings, even when it is run again", () => {
  const limit = clock(100);
  limit.run();
  limit.stop();
  limit.run();
  jest.advanceTimersByTime(1000);
  expect(rings).toBe(0);
});
