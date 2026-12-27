const folds = new Set(["console", "pageerror", "refused", "missed"]);

// A page can log one error in a loop or ask for one permission 20 times a second, which would bury the other events, so each shows once with its count.
export function foldRepeats<E extends { type: string }>(events: E[]): { event: E; times: number }[] {
  const folded: { event: E; times: number }[] = [];
  const seen = new Map<string, { event: E; times: number }>();
  for (const event of events) {
    const key = folds.has(event.type) ? JSON.stringify(event) : null;
    const first = key === null ? undefined : seen.get(key);
    if (first) {
      first.times++;
      continue;
    }
    const entry = { event, times: 1 };
    if (key !== null) seen.set(key, entry);
    folded.push(entry);
  }
  return folded;
}
