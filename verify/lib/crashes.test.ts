import { expect, test } from "bun:test";
import { ownCrash, reportName } from "./crashes";

const report = (pid: number, parentPid: number, responsiblePid = 7643) =>
  `{"app_name":"Hush","bug_type":"309"}\n${JSON.stringify({ pid, parentPid, procName: "Hush", parentProc: "bun", responsiblePid }, null, 2)}`;

test("a report from the instance or one of its helpers counts, and one from another Hush doesn't", () => {
  expect(ownCrash(report(4100, 77), 4100)).toBe(true);
  expect(ownCrash(report(4123, 4100), 4100)).toBe(true);
  expect(ownCrash(report(5200, 5100), 4100)).toBe(false);
});

test("a WebKit helper's report counts for the instance responsible for it, and one another instance answers for doesn't", () => {
  expect(ownCrash(report(4150, 1, 4100), 4100)).toBe(true);
  expect(ownCrash(report(5250, 1, 5100), 4100)).toBe(false);
});

test("the names cover the instance and WebKit's helpers and nothing else", () => {
  for (const name of ["Hush-2026-11-23-152924.ips", "com.apple.WebKit.WebContent-2026-11-23-160512.ips",
    "com.apple.WebKit.Networking-2026-11-23-160512.ips", "com.apple.WebKit.GPU-2026-11-23-160512.ips"]) expect(reportName.test(name)).toBe(true);
  for (const name of ["Safari-2026-11-23-160512.ips", "com.apple.Safari.SafeBrowsing.Service-2026-11-23-160512.ips"]) expect(reportName.test(name)).toBe(false);
});

test("a report cut off while macOS writes it still counts", () => {
  expect(ownCrash(report(5200, 5100).slice(0, 60), 4100)).toBe(true);
});
