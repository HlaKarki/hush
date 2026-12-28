import { expect, test } from "bun:test";
import { Feed, inFlight, Page, type Wire, type WkEvent } from "./page";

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

const site = "http://127.0.0.1/";
const AsyncFunction = (async () => {}).constructor as new (...names: string[]) => (...args: unknown[]) => Promise<any>;

// A document that runs the driver's own page code. Its elements keep the ref they have, as in one that an agent from before marks read.
class Doc {
  readonly document = { defaultView: {}, body: {} };
  private readonly world = {};
  private count = 0;
  private readonly inj: any = {
    parseSelector: (selector: string) => ({ parts: [selector === "*" ? { name: "css", body: "*" } : { name: "aria-ref", body: selector.slice("aria-ref=".length) }] }),
    querySelectorAll: ({ parts: [{ name, body }] }: any) => name === "css" ? this.elements : [this.inj._lastAriaSnapshotForQuery.elements.get(body)].filter(Boolean),
    querySelector: (parsed: any) => this.inj.querySelectorAll(parsed)[0],
    elementState: () => ({ matches: true }),
    incrementalAriaSnapshot: (_: unknown, { refPrefix }: { refPrefix: string }) => {
      for (const el of this.elements) el._ariaRef ??= { ref: `${refPrefix}e${++this.count}` };
      this.inj._lastAriaSnapshotForQuery = { elements: new Map(this.elements.map(el => [el._ariaRef.ref, el])) };
      return { full: this.elements.map(el => `- ${el.contentWindow ? "iframe" : `button "${el.textContent}"`} [ref=${el._ariaRef.ref}]`).join("\n"),
        iframeDepths: Object.fromEntries(this.elements.filter(el => el.contentWindow).map(el => [el._ariaRef.ref, 0])) };
    },
  };
  readonly elements: any[] = [];
  constructor(...elements: object[]) { this.add(...elements); }
  add(...elements: object[]) { this.elements.unshift(...elements.map(el => ({ isConnected: true, ownerDocument: this.document, ...el }))); }
  run(body: string, args: object = {}) {
    const scope = { globalThis: this.world, document: this.document, window: { webkit: { createJSHandle: (view: unknown) => view } }, __hush: () => this.inj, ...args };
    return new AsyncFunction(...Object.keys(scope), body)(...Object.values(scope));
  }
}

// Hush keeps one map of frame names for a tab, whichever session named them.
function open(shown: { top: Doc }) {
  const frames = new Map<string, Doc>(), at = (name?: string) => name ? frames.get(name)! : shown.top;
  return () => new Page({ feed: new Feed(), call: async (_: string, verb: string, { body, args, frame, parent, names }: any) => {
    if (verb === "js") return at(frame).run(body, args);
    return (await at(parent).run(body, args)).map((inner: Doc) => { frames.set(names[0], inner); return { name: names[0], url: site }; });
  } } as unknown as Wire, "p1", site);
}
const refIn = (text: string, name: string) => new RegExp(`"${name}" \\[ref=(\\w+)\\]`).exec(text)![1]!;

test("a frame that an agent from before marks read gives refs that work, the same ones in each snapshot", async () => {
  const frame = new Doc({ textContent: "Pay", _ariaRef: { ref: "f1e2" } }), page = open({ top: new Doc({ contentWindow: frame }) })();
  const read = async () => {
    const ref = refIn(await page.ariaSnapshot(), "Pay");
    return [ref, await page.locator(`aria-ref=${ref}`).textContent().catch(error => error.message)];
  };
  const first = await read();
  expect(first).toEqual([expect.stringMatching(/^\w{4}e1$/), "Pay"]);
  expect(await read()).toEqual(first);
});

test("a question about a ref still finds its frame after another session read the page with a new frame in it", async () => {
  const drafts = new Doc({ textContent: "Keep draft" }), top = new Doc({ contentWindow: drafts }), session = open({ top });
  const ours = session(), keep = ours.locator(`aria-ref=${refIn(await ours.ariaSnapshot(), "Keep draft")}`);
  const asked = async () => [await keep.isVisible(), await keep.count(), await keep.evaluateAll(els => els.map(el => el.textContent))];
  const there = [true, 1, ["Keep draft"]];
  expect(await asked()).toEqual(there);
  top.add({ contentWindow: new Doc({ textContent: "Ad" }) });
  await session().ariaSnapshot();
  expect(await asked()).toEqual(there);
});

test("two sessions on one tab never give a frame the same name, for a ref, a frameLocator or a key press", async () => {
  const session = async () => {
    const sent = new Set<string>();
    const page = new Page({ feed: new Feed(), call: async (_: string, verb: string, { body, args, frame, names }: any) => {
      if (verb === "frames") { sent.add(names[0]); return [{ name: names[0], url: site, main: false }]; }
      if (args?.track) return frame ? { mark: args.mark, full: "", iframeDepths: {} } : { mark: args.mark, full: `- iframe [ref=${args.mark}e1]`, iframeDepths: { [`${args.mark}e1`]: 0 } };
      return body?.includes("inside:") ? { last: 0, inside: !frame } : 1;
    } } as unknown as Wire, "p1", site);
    await page.ariaSnapshot();
    await page.frameLocator("#pay").locator("button").count();
    await page.keyboard.press("a");
    return [...sent];
  };
  const names = [...await session(), ...await session()];
  expect(names).toHaveLength(6);
  expect(new Set(names).size).toBe(6);
});

test("code that needs the element of a ref whose page loaded again hears that the element left", async () => {
  const shown = { top: new Doc({ textContent: "Keep" }) }, page = open(shown)();
  const keep = page.locator(`aria-ref=${refIn(await page.ariaSnapshot(), "Keep")}`);
  shown.top = new Doc({ textContent: "Delete all" });
  page.heard({ type: "nav", phase: "commit", url: site, seq: 1 });
  expect(await keep.evaluateAll(els => els.length)).toBe(0);
  expect(await keep.evaluateAll(els => els[0].textContent).catch(error => error.message)).toBe("the element of this ref left the page, so take a new snapshot");
});

test("with 1,100 frames in a frame every ref of the newest 1,000 documents works, the ones around those frames too", async () => {
  const snap = (mark: string, frames: number) => {
    const refs = Array.from({ length: frames }, (_, n) => `${mark}e${n + 2}`);
    return { mark, full: [`- button [ref=${mark}e1]`, ...refs.map(ref => `- iframe [ref=${ref}]`)].join("\n"), iframeDepths: Object.fromEntries(refs.map(ref => [ref, 0])) };
  };
  const marks: Record<string, string> = {};
  let holder: string | undefined;
  // The real page finds no iframe by a ref whose mark the driver forgot.
  const answer = (verb: string, { frame, names, args }: any) => verb === "frames" ? args.known.map(() => ({ name: names[0], url: site }))
    : args.track ? snap(marks[frame] ??= args.mark, frame && frame === (holder ??= frame) ? 1100 : frame ? 0 : 1) : "read";
  const page = new Page({ feed: new Feed(), call: async (_: string, verb: string, args: any) => answer(verb, args) } as unknown as Wire, "p1", site);
  for (let round = 0; round < 2; round++) {
    const refs = (await page.ariaSnapshot()).match(/(?<=button \[ref=)\w+/g)!;
    expect(refs.length).toBe(1102);
    // The page, the frame that holds the others, then the oldest and the newest of those on each side of the bound.
    const ends = [0, 1, 2, 103, 104, 1101].map(n => page.locator(`aria-ref=${refs[n]}`).textContent().then(() => true, () => false));
    expect(await Promise.all(ends)).toEqual([true, true, false, false, true, true]);
  }
});
