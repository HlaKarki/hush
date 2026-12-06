import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// A profile the size of one in daily use, which B8 and the import at scale both start from. The sizes are counts from a real profile
// on 2026-11-19, and every tab here is made up.
type Folder = { id: string; name: string; collapsed: boolean; items: (string | Folder)[] };
type ShapedSpace = {
  id: string; name: string; shared: boolean; loose: number; favorites: number; open: number; archived: number;
  // Top folders, folders in all, the deepest level, how many top folders are open, and the tabs inside folders.
  top: number; folders: number; depth: number; openTop: number; inFolders: number;
};
export const shapedSpaces: ShapedSpace[] = [
  { id: "general", name: "General", shared: true, loose: 14, favorites: 0, open: 2, archived: 7, top: 4, folders: 6, depth: 2, openTop: 0, inFolders: 34 },
  { id: "sam", name: "Sam", shared: true, loose: 5, favorites: 8, open: 10, archived: 14, top: 1, folders: 1, depth: 1, openTop: 0, inFolders: 6 },
  { id: "campus", name: "Campus", shared: false, loose: 13, favorites: 0, open: 1, archived: 0, top: 5, folders: 9, depth: 2, openTop: 0, inFolders: 30 },
  { id: "office", name: "Office", shared: false, loose: 10, favorites: 0, open: 1, archived: 0, top: 18, folders: 61, depth: 4, openTop: 9, inFolders: 337 },
  { id: "fun", name: "Entertainment", shared: true, loose: 4, favorites: 2, open: 12, archived: 22, top: 0, folders: 0, depth: 0, openTop: 0, inFolders: 0 },
  { id: "store", name: "Store", shared: true, loose: 0, favorites: 0, open: 3, archived: 0, top: 0, folders: 0, depth: 0, openTop: 0, inFolders: 0 },
];
export const shownSpace = "sam", bigSpace = "office";

// Pinned and archived tabs sit on base + arc/<n> and open tabs on base + shaped/<n>, so the caller's server answers both.
export function shapedProfile(dir: string, base: string) {
  let made = 0;
  const tab = (url: string, title: string) => ({ id: crypto.randomUUID().toUpperCase(), url, title });
  const pin = () => tab(base + `arc/${++made}`, `Pinned ${made}`);
  const spaces: Record<string, unknown> = {};
  const tiles: string[] = [];
  let pages = 0, rows = 0;
  for (const s of shapedSpaces) {
    const pinned: ReturnType<typeof tab>[] = [];
    const add = () => { const t = pin(); pinned.push(t); return t.id; };
    const favorites = Array.from({ length: s.favorites }, add);
    tiles.push(...favorites);
    const tops: Folder[] = Array.from({ length: s.top }, (_, i) => ({ id: crypto.randomUUID().toUpperCase(), name: `Folder ${i + 1}`, collapsed: i >= s.openTop, items: [] }));
    const all = [...tops];
    // One chain under the last top folder reaches the deepest level, and the other folders sit one level down.
    let chain = tops.at(-1);
    for (let i = s.top; i < s.folders; i++) {
      const folder: Folder = { id: crypto.randomUUID().toUpperCase(), name: `Folder ${i + 1}`, collapsed: true, items: [] };
      const deeper = i - s.top < s.depth - 1;
      (deeper ? chain! : tops[(i - s.top) % s.top]!).items.push(folder);
      if (deeper) chain = folder;
      all.push(folder);
    }
    // An open folder shows 3 tabs, and the rest fill the closed folders evenly.
    let left = s.inFolders;
    for (const folder of tops.slice(0, s.openTop)) for (let i = 0; i < 3; i++, left--) folder.items.unshift(add());
    const closed = all.filter(f => f.collapsed);
    for (let i = 0; left > 0; i++, left--) closed[i % closed.length]!.items.unshift(add());
    const layout = [...Array.from({ length: s.loose }, add), ...tops];
    rows += s.loose + s.top + tops.slice(0, s.openTop).reduce((sum, f) => sum + f.items.length, 0);
    const open = Array.from({ length: s.open }, () => tab(base + `shaped/${++pages}`, `Shaped ${pages}`));
    const archived = Array.from({ length: s.archived }, (_, i) => tab(base + `arc/${++made}`, `Archived ${i + 1}`));
    spaces[s.id] = { pinned, favorites, folders: layout, open, active: open[0]!.id, splits: [], archived, idle: {} };
  }
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "spaces.json"), JSON.stringify({
    version: 2, spaces: shapedSpaces.map(s => ({ id: s.id, name: s.name, sites: [], ...(s.shared ? { profile: "Default" } : {}) })),
  }));
  writeFileSync(join(dir, "tabs.json"), JSON.stringify({ version: 1, active: shownSpace, spaces, favorites: tiles }));
  return { pinned: made - shapedSpaces.reduce((sum, s) => sum + s.archived, 0), open: pages, pinnedRows: rows };
}
