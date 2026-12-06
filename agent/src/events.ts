type Repeatable = { type: string; page?: string; text?: string };

// A page that logs one error in a loop would bury the other events, so each console or uncaught error shows once with its count.
export function foldRepeats<E extends Repeatable>(events: E[]): { event: E; times: number }[] {
  const folded: { event: E; times: number }[] = [];
  const seen = new Map<string, { event: E; times: number }>();
  for (const event of events) {
    const key = event.type === "console" || event.type === "pageerror" ? JSON.stringify([event.type, event.page, event.text]) : null;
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
