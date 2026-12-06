import { shownURL } from "./urls";

export type TabRow = { id: string; short: string | null; title: string; url: string; lent: string | null; mode: string | null };
export type TabNode = TabRow | { folder: string; id: string; short: string | null; items: TabNode[] };
type SpaceTabs = {
  id: string; name: string; current: boolean; shown: string | null;
  favorites: TabRow[]; pinned: TabNode[]; open: TabRow[]; archived: TabRow[];
};
type HistoryRow = { url: string; title: string; visits: number; last: number };

// drive is the tab of the Ask Claude chat that is asking, and taken is that tab once the user took it back.
export function lentAccess(mode: string | null | undefined): string {
  switch (mode) {
    case "actions": return "actions allowed";
    case "drive": return "yours to act in until the user takes it back";
    case "taken": return "read-only since the user took it back";
    default: return "read-only";
  }
}

type TabsAsk = { text?: string; folder?: string };

// Claude Code cuts off a tool result near 25,000 tokens, so a bigger list comes back folded.
const foldOver = 40_000;
const foldedRows = 40;
const foldedArchive = 10;

export function tabsText(reply: { spaces: SpaceTabs[] }, ask: TabsAsk = {}): string {
  if (ask.folder) {
    for (const space of reply.spaces) {
      const found = folderIn(space.pinned, ask.folder);
      if (found) return spaceText({ ...space, favorites: [], pinned: [found], open: [], archived: [] }, false);
    }
    return `no folder ${ask.folder}, and a folder's id is the one in brackets in tabs_list`;
  }
  if (ask.text) {
    const picked = reply.spaces.map(space => matching(space, ask.text!)).filter(space =>
      space.favorites.length + space.pinned.length + space.open.length + space.archived.length > 0);
    if (!picked.length) return `no tabs match "${ask.text}"`;
    return rendered(picked);
  }
  return rendered(reply.spaces);
}

function rendered(spaces: SpaceTabs[]): string {
  const full = spaces.map(space => spaceText(space, false)).join("\n\n");
  if (full.length <= foldOver) return full;
  return spaces.map(space => spaceText(space, true)).join("\n\n") +
    "\n\nThis list was too long, so folders show only their count and long sections are cut. " +
    "Pass folder to list one folder, or text to find tabs by title or URL.";
}

function folderIn(items: TabNode[], id: string): TabNode | null {
  for (const item of items) {
    if (!("folder" in item)) continue;
    if (item.id === id || item.short === id) return item;
    const inner = folderIn(item.items, id);
    if (inner) return inner;
  }
  return null;
}

function matching(space: SpaceTabs, text: string): SpaceTabs {
  const words = text.toLowerCase();
  const hit = (tab: TabRow) => `${tab.title} ${tab.url}`.toLowerCase().includes(words);
  const nodes = (items: TabNode[]): TabNode[] => items.flatMap((item): TabNode[] => {
    if (!("folder" in item)) return hit(item) ? [item] : [];
    if (item.folder.toLowerCase().includes(words)) return [item];
    const inner = nodes(item.items);
    return inner.length ? [{ ...item, items: inner }] : [];
  });
  return { ...space, favorites: space.favorites.filter(hit), pinned: nodes(space.pinned), open: space.open.filter(hit), archived: space.archived.filter(hit) };
}

function tabCount(items: TabNode[]): number {
  return items.reduce((sum, item) => sum + ("folder" in item ? tabCount(item.items) : 1), 0);
}

function spaceText(space: SpaceTabs, folded: boolean): string {
  const lines = [`${space.name}${space.current ? " (shown Space)" : ""}`];
  const row = (tab: TabRow, indent: string) => {
    const marks = [
      tab.id === space.shown ? (space.current ? "shown" : "last shown") : null,
      tab.lent ? `lent as ${tab.lent}, ${lentAccess(tab.mode)}` : null,
    ].filter(Boolean);
    lines.push(`${indent}${mark(tab.short)}${shownURL(tab.url)}${tab.title ? ` "${tab.title}"` : ""}${marks.length ? ` (${marks.join(", ")})` : ""}`);
  };
  const node = (item: TabNode, indent: string) => {
    if (!("folder" in item)) return row(item, indent);
    const count = tabCount(item.items);
    if (folded && count) return void lines.push(`${indent}folder ${mark(item.short)}${item.folder}: ${count} tab${count === 1 ? "" : "s"}`);
    lines.push(`${indent}folder ${mark(item.short)}${item.folder}:`);
    for (const inner of item.items) node(inner, indent + "  ");
  };
  const section = (label: string, items: TabNode[], most = foldedRows) => {
    if (!items.length) return;
    lines.push(`${label}:`);
    // A folder is one line when folded, so only loose tabs past the cut are left out.
    let rows = 0;
    for (const item of items) if (!folded || "folder" in item || ++rows <= most) node(item, "  ");
    if (folded && rows > most) lines.push(`  and ${rows - most} more`);
  };
  section("favorites", space.favorites);
  section("pinned", space.pinned);
  section("open", space.open);
  section("archived (newest first)", space.archived, foldedArchive);
  if (lines.length === 1) lines.push("  no tabs");
  return lines.join("\n");
}

// Archived tabs aren't in the sidebar, so they carry no id.
function mark(short: string | null): string {
  return short ? `[${short}] ` : "";
}

export function historyText(reply: { space: string; rows: HistoryRow[] }, text: string): string {
  if (!reply.rows.length) return text ? `no pages in ${reply.space}'s history match "${text}"` : `${reply.space}'s history has no pages`;
  return [`${reply.space} history, newest first:`, ...reply.rows.map(row =>
    `  ${stamp(row.last)} ${shownURL(row.url)}${row.title ? ` "${row.title}"` : ""} (${row.visits} visit${row.visits === 1 ? "" : "s"})`)].join("\n");
}

// The user reads times on this Mac's clock, so the visit time is local.
function stamp(seconds: number): string {
  const at = new Date(seconds * 1000);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${at.getFullYear()}-${pad(at.getMonth() + 1)}-${pad(at.getDate())} ${pad(at.getHours())}:${pad(at.getMinutes())}`;
}

export type Used = { site: string; here: number | null; spaces: { space: string; last: number }[] };

// The user may have used a site without signing in, so the note only says where a sign-in may be.
export function usedNote(used: Used, now: number): string {
  const ago = (last: number) => {
    const days = Math.floor(Math.max(now - last, 0) / 86400);
    return days === 0 ? "today" : days === 1 ? "yesterday" : `${days} days ago`;
  };
  const listed = (items: string[], word: string) =>
    items.length < 3 ? items.join(` ${word} `) : `${items.slice(0, -1).join(", ")} ${word} ${items.at(-1)}`;
  const where = [...(used.here === null ? [] : [`this Space (${ago(used.here)})`]),
    ...used.spaces.map(s => `the ${s.space} Space (${ago(s.last)})`)];
  return `note: the user used ${used.site} in ${listed(where, "and")}, so a sign-in it needs may be in ` +
    `${listed(used.spaces.map(s => s.space), "or")}. If a page lands signed out, start the job there rather than asking the user to sign in`;
}
