import type { Hush } from "./hush";

// A test window sits on no screen, which AppKit calls covered, so this switch gives the user's pages a real launch's
// check and the scenario says whether the window is shown or covered.
export const occlusionArgs = ["--hush-occlusion"];

export async function cover(hush: Hush, covered: boolean) {
  const { occluded } = await hush.call("debug.occlusion", { covered }) as any;
  if (occluded !== covered) throw new Error(`debug.occlusion left the window ${occluded ? "covered" : "shown"}`);
}

// WebKit tells Hush about a new selection or a focused field in the page's next frame, so a key or a click that needs it waits for two.
export const twoFrames = (page: { evaluate: Function }): Promise<void> =>
  page.evaluate(() => new Promise<void>(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));

// The wait runs in the harness, since a covered page's own timers slow down.
export async function drawn(hush: Hush, args: { tab?: string; page?: number }, ms = 400) {
  const count = async () => (await hush.call("debug.eval", { ...args, js: `
    if (window.__hushFrames === undefined) {
      window.__hushFrames = 0;
      const tick = () => { window.__hushFrames++; requestAnimationFrame(tick); };
      requestAnimationFrame(tick);
    }
    return [window.__hushFrames, document.visibilityState];` }) as any).value as [number, string];
  const [start] = await count();
  await Bun.sleep(ms);
  const [end, visibility] = await count();
  return { frames: end - start, visibility };
}

// A view's hide reaches its page a moment later, so a count of no frames waits for the page to say so first.
export async function settled(hush: Hush, args: { tab?: string; page?: number }, visibility: string, timeoutMs = 5000) {
  const end = performance.now() + timeoutMs;
  let last = "";
  while (performance.now() < end) {
    last = (await hush.call("debug.eval", { ...args, js: "return document.visibilityState" }) as any).value;
    if (last === visibility) return;
    await Bun.sleep(50);
  }
  throw new Error(`the page stayed ${last}, never ${visibility}`);
}
