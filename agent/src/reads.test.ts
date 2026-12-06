import { expect, test } from "bun:test";
import { historyText, tabsText, usedNote, type TabNode, type TabRow } from "./reads";

process.env.TZ = "America/New_York";

// Each sidebar tab's short id is its id here, and an archived tab passes null.
const tab = (id: string, url: string, title: string, lent: string | null = null, mode: string | null = null, short: string | null = id): TabRow =>
  ({ id, short, url, title, lent, mode });
const folder = (id: string, name: string, items: TabNode[]): TabNode => ({ folder: name, id, short: id, items });

test("tabs list each Space's sections with their ids, folders inside folders, the shown tab and a lend", () => {
  const text = tabsText({ spaces: [
    { id: "general", name: "General", current: true, shown: "t4",
      favorites: [tab("t1", "https://mail.example/", "Mail")],
      pinned: [tab("t2", "https://cal.example/", ""), folder("f1", "School", [
        tab("t3", "https://canvas.example/", "Canvas"), folder("f2", "Old", [])])],
      open: [tab("t4", "https://news.example/a", "A story", "lent-1", "actions"), tab("t5", "https://docs.example/", "Docs", "lent-2", "read")],
      archived: [tab("t6", "https://old.example/", "Old page", null, null, null)] },
    { id: "campus", name: "Campus", current: false, shown: "t7", favorites: [], pinned: [], open: [tab("t7", "https://campus.example/", "Campus")], archived: [] },
    { id: "personal", name: "Personal", current: false, shown: null, favorites: [], pinned: [], open: [], archived: [] },
  ] });
  expect(text).toBe([
    "General (shown Space)",
    "favorites:",
    '  [t1] https://mail.example/ "Mail"',
    "pinned:",
    "  [t2] https://cal.example/",
    "  folder [f1] School:",
    '    [t3] https://canvas.example/ "Canvas"',
    "    folder [f2] Old:",
    "open:",
    '  [t4] https://news.example/a "A story" (shown, lent as lent-1, actions allowed)',
    '  [t5] https://docs.example/ "Docs" (lent as lent-2, read-only)',
    "archived (newest first):",
    '  https://old.example/ "Old page"',
    "",
    "Campus",
    "open:",
    '  [t7] https://campus.example/ "Campus" (last shown)',
    "",
    "Personal",
    "  no tabs",
  ].join("\n"));
});

test("a list too long to fit folds its folders and cuts its sections, and text or folder reaches what it left out", () => {
  const many = (n: number, at: string) => Array.from({ length: n }, (_, i) => tab(`${at}${i}`, `https://${at}.example/${"x".repeat(80)}${i}`, `${at} page ${i}`));
  const store = { id: "store", name: "Store", current: false, shown: null, favorites: [],
    pinned: [folder("f1", "Kitchen", [...many(300, "pan"), folder("f2", "Knives", [tab("k1", "https://knife.example/", "Chef knife")])]), ...many(45, "loose")],
    open: [], archived: many(300, "old") };
  const reply = { spaces: [store] };
  const text = tabsText(reply);
  expect(text.length).toBeLessThan(40_000);
  expect(text).toContain("  folder [f1] Kitchen: 301 tabs\n  [loose0]");
  expect(text).toContain("  and 5 more\narchived (newest first):");
  expect(text).toContain("  and 290 more\n");
  expect(text).toContain("Pass folder to list one folder, or text to find tabs");
  expect(tabsText(reply, { folder: "f2" })).toBe('Store\npinned:\n  folder [f2] Knives:\n    [k1] https://knife.example/ "Chef knife"');
  expect(tabsText(reply, { folder: "f9" })).toContain("no folder f9");
  expect(tabsText(reply, { text: "CHEF" })).toBe('Store\npinned:\n  folder [f1] Kitchen:\n    folder [f2] Knives:\n      [k1] https://knife.example/ "Chef knife"');
  expect(tabsText(reply, { text: "knives" })).toContain("[k1]");
  expect(tabsText(reply, { text: "nowhere" })).toBe('no tabs match "nowhere"');
});

test("history rows show the local visit time and count, and no rows say what matched nothing", () => {
  const at = Date.UTC(2026, 10, 14, 19, 3) / 1000;
  expect(historyText({ space: "Campus", rows: [
    { url: "https://canvas.example/", title: "Canvas", visits: 3, last: at },
    { url: "https://campus.example/sso?SAMLRequest=fZJd&next=home", title: "", visits: 1, last: at - 86400 },
  ] }, "canvas")).toBe([
    "Campus history, newest first:",
    '  2026-11-14 14:03 https://canvas.example/ "Canvas" (3 visits)',
    "  2026-11-13 14:03 https://campus.example/sso?SAMLRequest=…&next=home (1 visit)",
  ].join("\n"));
  expect(historyText({ space: "Campus", rows: [] }, "canvas")).toBe('no pages in Campus\'s history match "canvas"');
  expect(historyText({ space: "Campus", rows: [] }, "")).toBe("Campus's history has no pages");
});

test("a used site names this Space first, then the others with how long ago, and where a sign-in may be", () => {
  const now = 1_800_000_000;
  const day = 86400;
  expect(usedNote({ site: "github.com", here: null, spaces: [{ space: "General", last: now - 60 }] }, now)).toBe(
    "note: the user used github.com in the General Space (today), so a sign-in it needs may be in General. " +
    "If a page lands signed out, start the job there rather than asking the user to sign in");
  expect(usedNote({ site: "*.example.edu", here: now - 12 * day, spaces: [
    { space: "Campus", last: now - day - 5 }, { space: "General", last: now - 2 * day + 5 }, { space: "Work", last: now + 30 }] }, now)).toBe(
    "note: the user used *.example.edu in this Space (12 days ago), the Campus Space (yesterday), the General Space (yesterday) and the Work Space (today), " +
    "so a sign-in it needs may be in Campus, General or Work. If a page lands signed out, start the job there rather than asking the user to sign in");
});
