export type SnapshotChange = { kind: "none" } | { kind: "diff"; text: string } | { kind: "full"; text: string };

type Op = { mark: "-" | "+"; index: number };

// Two pages with little in common would take seconds, so a stretch that needs more search steps and more line pairs than this splits at the lines it kept.
const maxWork = 500_000;

// Diffs two aria snapshots line by line. Each changed line comes after the ancestor lines not already printed above it,
// so the reader knows where on the page it is without the whole tree.
export function compareSnapshots(before: string | undefined, after: string): SnapshotChange {
  if (before === undefined) return { kind: "full", text: after };
  if (before === after) return { kind: "none" };
  const old = before.split("\n");
  const now = after.split("\n");
  const ops = editScript(old, now);
  const oldParents = parents(old);
  const nowParents = parents(now);

  const out: string[] = [];
  let path: string[] = [];
  for (const op of ops) {
    const [lines, above] = op.mark === "-" ? [old, oldParents] : [now, nowParents];
    const chain = ancestors(lines, above, op.index);
    let shared = 0;
    while (shared < chain.length && shared < path.length && identity(chain[shared]!) === path[shared]) shared++;
    for (const line of chain.slice(shared)) out.push(`  ${line}`);
    out.push(`${op.mark} ${lines[op.index]}`);
    path = [...chain, lines[op.index]!].map(identity);
  }
  const text = out.join("\n");
  return text.length >= after.length * 0.8 ? { kind: "full", text: after } : { kind: "diff", text };
}

function editScript(old: string[], now: string[]): Op[] {
  const ops: Op[] = [];
  diffRange(old, now, 0, old.length, 0, now.length, ops);
  return ops;
}

function diffRange(old: string[], now: string[], oldStart: number, oldEnd: number, nowStart: number, nowEnd: number, ops: Op[]) {
  while (oldStart < oldEnd && nowStart < nowEnd && old[oldStart] === now[nowStart]) {
    oldStart++;
    nowStart++;
  }
  while (oldEnd > oldStart && nowEnd > nowStart && old[oldEnd - 1] === now[nowEnd - 1]) {
    oldEnd--;
    nowEnd--;
  }
  if (diffSearch(old, now, oldStart, oldEnd, nowStart, nowEnd, ops)) return;
  if ((oldEnd - oldStart) * (nowEnd - nowStart) <= maxWork) return diffTable(old, now, oldStart, oldEnd, nowStart, nowEnd, ops);
  const kept = anchors(old, now, oldStart, oldEnd, nowStart, nowEnd);
  if (!kept.length) {
    for (let i = oldStart; i < oldEnd; i++) ops.push({ mark: "-", index: i });
    for (let j = nowStart; j < nowEnd; j++) ops.push({ mark: "+", index: j });
    return;
  }
  for (const [i, j] of kept) {
    diffRange(old, now, oldStart, i, nowStart, j, ops);
    oldStart = i + 1;
    nowStart = j + 1;
  }
  diffRange(old, now, oldStart, oldEnd, nowStart, nowEnd, ops);
}

// Myers' O(ND) search for a shortest edit script, so its cost grows with the lines that changed. False means it gave up.
// It runs from the end, so the walk from the start knows at each line whether a removal still leads to a shortest script.
function diffSearch(old: string[], now: string[], oldStart: number, oldEnd: number, nowStart: number, nowEnd: number, ops: Op[]): boolean {
  const n = oldEnd - oldStart;
  const m = nowEnd - nowStart;
  // reach[d][x] is how many old lines, counted from the end, d edits get through when x of them are removals.
  const reach: Int32Array[] = [];
  // The table answers in one step for each pair of lines, so a search that needs more than that is no gain.
  const most = Math.min(maxWork, n * m);
  // d edits take at least d(d + 1) / 2 steps, so a search that has to give up is known before it starts.
  const fewest = n + m - 2 * inCommon(old, now, oldStart, oldEnd, nowStart, nowEnd);
  if (fewest * (fewest + 1) / 2 > most) return false;
  let steps = 0;
  for (let d = 0, done = false; !done; d++) {
    const last = reach[d - 1];
    const row = new Int32Array(d + 1);
    for (let x = 0; x <= d && !done; x++) {
      let a = Math.max(x > 0 ? last![x - 1]! + 1 : 0, x < d ? last![x]! : 0);
      let b = a - (2 * x - d);
      const from = a;
      while (a < n && b < m && old[oldEnd - 1 - a] === now[nowEnd - 1 - b]) {
        a++;
        b++;
      }
      row[x] = a;
      steps += a - from + 1;
      if (steps > most) return false;
      done = a >= n && b >= m;
    }
    reach.push(row);
  }
  let i = 0;
  let j = 0;
  let left = reach.length - 1;
  while (i < n || j < m) {
    if (i < n && j < m && old[oldStart + i] === now[nowStart + j]) {
      i++;
      j++;
      continue;
    }
    left--;
    const a = n - i - 1;
    const removals = (a - (m - j) + left) / 2;
    if (i < n && a <= reach[left]![removals]!) ops.push({ mark: "-", index: oldStart + i++ });
    else ops.push({ mark: "+", index: nowStart + j++ });
  }
  return true;
}

// How many lines the two stretches share in any order, so no diff can keep more.
function inCommon(old: string[], now: string[], oldStart: number, oldEnd: number, nowStart: number, nowEnd: number): number {
  const spare = new Map<string, number>();
  for (let i = oldStart; i < oldEnd; i++) spare.set(old[i]!, (spare.get(old[i]!) ?? 0) + 1);
  let count = 0;
  for (let j = nowStart; j < nowEnd; j++) {
    const have = spare.get(now[j]!) ?? 0;
    if (!have) continue;
    spare.set(now[j]!, have - 1);
    count++;
  }
  return count;
}

// The longest run, in order, of lines that each stretch holds exactly once.
function anchors(old: string[], now: string[], oldStart: number, oldEnd: number, nowStart: number, nowEnd: number): [number, number][] {
  const once = (lines: string[], start: number, end: number) => {
    const at = new Map<string, number>();
    for (let k = start; k < end; k++) at.set(lines[k]!, at.has(lines[k]!) ? -1 : k);
    return at;
  };
  const inOld = once(old, oldStart, oldEnd);
  const inNow = once(now, nowStart, nowEnd);
  type Link = { i: number; j: number; before: Link | undefined };
  const tails: Link[] = [];
  for (const [line, i] of inOld) {
    const j = inNow.get(line) ?? -1;
    if (i < 0 || j < 0) continue;
    let low = 0;
    let high = tails.length;
    while (low < high) {
      const mid = (low + high) >> 1;
      if (tails[mid]!.j < j) low = mid + 1;
      else high = mid;
    }
    tails[low] = { i, j, before: tails[low - 1] };
  }
  const run: [number, number][] = [];
  for (let link = tails.at(-1); link; link = link.before) run.push([link.i, link.j]);
  return run.reverse();
}

function diffTable(old: string[], now: string[], start: number, oldEnd: number, nowStart: number, nowEnd: number, ops: Op[]) {
  const n = oldEnd - start;
  const m = nowEnd - nowStart;
  // lcs[i][j] is the longest common run of old[start+i..] and now[nowStart+j..].
  const width = m + 1;
  const lcs = new Uint32Array((n + 1) * width);
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      lcs[i * width + j] = old[start + i] === now[nowStart + j]
        ? lcs[(i + 1) * width + j + 1]! + 1
        : Math.max(lcs[(i + 1) * width + j]!, lcs[i * width + j + 1]!);
    }
  }
  let i = 0;
  let j = 0;
  while (i < n || j < m) {
    if (i < n && j < m && old[start + i] === now[nowStart + j]) {
      i++;
      j++;
    } else if (j >= m || (i < n && lcs[(i + 1) * width + j]! >= lcs[i * width + j + 1]!)) {
      ops.push({ mark: "-", index: start + i++ });
    } else {
      ops.push({ mark: "+", index: nowStart + j++ });
    }
  }
}

// A ref names the same element in both snapshots, so an ancestor whose state changed still counts as already printed.
function identity(line: string): string {
  return line.match(/\[ref=(\w+)\]/)?.[1] ?? line;
}

function indent(line: string): number {
  return line.length - line.trimStart().length;
}

function parents(lines: string[]): Int32Array {
  const above = new Int32Array(lines.length).fill(-1);
  const open: { index: number; depth: number }[] = [];
  for (let k = 0; k < lines.length; k++) {
    const depth = indent(lines[k]!);
    if (lines[k]!.trim() === "") continue;
    while (open.length && open.at(-1)!.depth >= depth) open.pop();
    above[k] = open.at(-1)?.index ?? -1;
    open.push({ index: k, depth });
  }
  return above;
}

function ancestors(lines: string[], above: Int32Array, index: number): string[] {
  const chain: string[] = [];
  for (let k = above[index]!; k >= 0; k = above[k]!) chain.unshift(lines[k]!);
  return chain;
}
