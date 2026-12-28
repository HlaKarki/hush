import { afterAll, beforeAll, expect, test } from "bun:test";
import type { Page } from "playwright";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { instance, speakerPids } from "../lib/speaker";
import { cover, drawn, occlusionArgs, settled } from "../lib/frames";

// S34 Picture in Picture: a page's request floats its video in a panel that never takes focus and sits above every
// app and desktop. Its buttons pause, play, close and go back to the tab. Leaving a tab or Space that plays a video with
// sound floats the video, and coming back ends that. Skip buttons, a seek bar with the time, and Mute work the video. A muted tab stays put, an agent page is turned down and closing
// the tab ends it, and a tab in PiP never sleeps. The video renders in the GPU process, so captures show the panel and its controls over black.
const fixtures = serveFixtures();

async function waitUntil(what: string, test: () => boolean, ms: number) {
  const end = performance.now() + ms;
  while (!test()) {
    if (performance.now() > end) throw new Error(`timed out waiting for ${what}`);
    await Bun.sleep(25);
  }
}

const autoplay = "--autoplay-policy=no-user-gesture-required";
// A WebKit test page plays only the silent clip, so this switch lets it float on leave the way a video with sound does.
const silentFloats = ["--hush-silent-floats"];
let hush: Hush;
let page: Page;
let videoTab: string;
let helloTab: string;

// WebKit lets a test page play only after a gesture, which the harness's script carries.
async function playing(p: Page) {
  await p.waitForFunction(() => document.title.startsWith("Video "));
  await p.evaluate(() => document.querySelector("video")!.play().then(() => { document.title = "Video playing"; }));
  await p.waitForFunction(() => document.title === "Video playing");
}

beforeAll(async () => {
  hush = await Hush.launch("pip", { args: ["--hush-url", fixtures.url("/video"), "--hush-sleep-after", "1", autoplay, ...silentFloats, ...occlusionArgs] });
  await cover(hush, false);
  await hush.waitFor("the video", s => s.page?.title?.startsWith("Video "));
  page = hush.page();
  await playing(page);
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const video = (p: Page) => p.evaluate(() => {
  const v = document.querySelector("video")!;
  return { paused: v.paused, inPiP: document.pictureInPictureElement === v };
});
const time = (p: Page) => p.evaluate(() => document.querySelector("video")!.currentTime);
const request = (p: Page) => p.evaluate(() => document.querySelector("video")!.requestPictureInPicture().then(w => w.width > 0, () => false));
const audio = (s: any, id: string) => (row(s, id) as any).audio as string | null;

test("a page's request floats its video in a panel that never takes focus, with Close, Play and Back to Tab", async () => {
  videoTab = (await hush.state()).tabs.general.active;
  expect(await request(page)).toBe(true);
  const shown = await hush.waitFor("the panel", s => s.pip.shown);
  expect(shown.pip).toMatchObject({ tab: videoTab, space: "general", byHush: false, playing: true, size: [160, 90], hasVideo: true,
    floating: true, allSpaces: true, hidesOnDeactivate: false, key: false, playLabel: "Pause" });
  expect(shown.pip.frame.x).toBeLessThanOrEqual(-10000);
  expect(shown.pip.frame.w).toBe(360);
  expect(Math.abs(shown.pip.frame.w / shown.pip.frame.h - 16 / 9)).toBeLessThan(0.02);
  for (const button of [shown.pip.close, shown.pip.play, shown.pip.back, shown.pip.skipBack, shown.pip.skipForward, shown.pip.mute, shown.pip.seek]) {
    expect(button.x).toBeGreaterThanOrEqual(0);
    expect(button.x + button.w).toBeLessThanOrEqual(shown.pip.frame.w);
  }
  expect(await video(page)).toEqual({ paused: false, inPiP: true });
  // Every speaker check reads this list of processes, so it must hold the engine's helpers or each check would pass on nothing.
  const commands = Bun.spawnSync(["ps", "-o", "command=", "-p", instance(hush.pid).join(",")]).stdout.toString();
  for (const helper of ["com.apple.WebKit.GPU", "com.apple.WebKit.WebContent"]) expect(commands).toContain(helper);
  expect(speakerPids(hush.pid)).toEqual([]);
  await hush.pip().capture("pip");
});

test("Pause and Play in the panel pause and play the page's video", async () => {
  const { pip } = await hush.state();
  await hush.pip().click(...center(pip.play));
  const paused = await hush.waitFor("paused", s => s.pip.playing === false && s.pip.playLabel === "Play");
  expect(await video(page)).toEqual({ paused: true, inPiP: true });
  await hush.pip().click(...center(paused.pip.play));
  await hush.waitFor("playing", s => s.pip.playing === true && s.pip.playLabel === "Pause");
  expect(await video(page)).toEqual({ paused: false, inPiP: true });
});

test("a floating video plays on while the window is covered, and the panel's Pause still reaches it", async () => {
  // The user watches PiP while working in another app, which covers the window that holds the video's page.
  await cover(hush, true);
  try {
    await settled(hush, { tab: videoTab }, "hidden");
    expect(await drawn(hush, { tab: videoTab })).toEqual({ frames: 0, visibility: "hidden" });
    const start = await time(page);
    await Bun.sleep(3000);
    expect(await time(page) - start).toBeGreaterThan(2);
    const { pip } = await hush.state();
    await hush.pip().click(...center(pip.play));
    await hush.waitFor("paused", s => s.pip.playing === false && s.pip.playLabel === "Play");
    expect(await video(page)).toEqual({ paused: true, inPiP: true });
    await hush.pip().click(...center(pip.play));
    await hush.waitFor("playing", s => s.pip.playing === true && s.pip.playLabel === "Pause");
    expect(await video(page)).toEqual({ paused: false, inPiP: true });
  } finally {
    await cover(hush, false);
  }
});

test("the skip buttons and seek bar move the video, the time follows, and Mute mutes the tab", async () => {
  let s = await hush.waitFor("the seek row", s => s.pip.seekable && s.pip.time.endsWith(" / 0:30"));
  const start = await time(page);
  await hush.pip().click(...center(s.pip.skipForward));
  await page.waitForFunction(t => document.querySelector("video")!.currentTime >= t + 9, start, { timeout: 3000 });
  const ahead = await time(page);
  await hush.pip().click(...center(s.pip.skipBack));
  await page.waitForFunction(t => document.querySelector("video")!.currentTime <= t - 9, ahead, { timeout: 3000 });
  await hush.pip().click(...center(s.pip.seek));
  await page.waitForFunction(() => Math.abs(document.querySelector("video")!.currentTime - 15) < 2, null, { timeout: 3000 });
  s = await hush.waitFor("the time at the middle", s => /^0:1[4-7] \/ 0:30$/.test(s.pip.time));
  await hush.pip().capture("pip-controls");
  await hush.pip().click(...center(s.pip.mute));
  s = await hush.waitFor("the tab muted", s => audio(s, videoTab) === "muted" && s.pip.muteLabel === "Unmute");
  await hush.pip().click(...center(s.pip.mute));
  await hush.waitFor("the tab unmuted", s => audio(s, videoTab) !== "muted" && s.pip.muteLabel === "Mute");
});

test("Close ends PiP and pauses the video", async () => {
  await hush.pip().click(...center((await hush.state()).pip.close));
  const closed = await hush.waitFor("the panel gone", s => !s.pip.shown);
  expect(closed.pip.tab).toBeNull();
  // The renderer hears about the exit after the browser does.
  await page.waitForFunction(() => document.pictureInPictureElement === null, null, { timeout: 3000 });
  expect(await video(page)).toEqual({ paused: true, inPiP: false });
  expect(hush.log()).toContain("pip over for 127.0.0.1");
});

test("Close ends the panel within a second even while the page can't answer", async () => {
  await page.evaluate(() => document.querySelector("video")!.play());
  expect(await request(page)).toBe(true);
  const shown = await hush.waitFor("the panel", s => s.pip.shown);
  const missed = () => hush.log().split("pip exit missed 127.0.0.1").length;
  const before = missed();
  // Hush's exit script runs on the page's own thread, so it waits behind the busy loop.
  // A click that beat the loop to the page would exit cleanly, so the click waits for the loop's beacon.
  const started = fixtures.cacheControl("/hang-started").length;
  await page.evaluate(() => { setTimeout(() => { navigator.sendBeacon("/hang-started"); const end = performance.now() + 3000; while (performance.now() < end); (window as any).freed = Date.now(); }, 50); });
  await waitUntil("the page busy", () => fixtures.cacheControl("/hang-started").length > started, 5000);
  await hush.pip().click(...center(shown.pip.close));
  await hush.waitFor("the panel gone", s => !s.pip.shown, 2500);
  const gone = Date.now();
  expect(missed()).toBe(before + 1);
  expect(gone).toBeLessThan(await page.evaluate(() => (window as any).freed as number));
  await page.waitForFunction(() => document.pictureInPictureElement === null, null, { timeout: 3000 });
  // The engine must let go of the video too, or the next float fails.
  expect(await request(page)).toBe(true);
  await hush.pip().click(...center((await hush.waitFor("the panel again", s => s.pip.shown)).pip.close));
  await hush.waitFor("the panel gone again", s => !s.pip.shown);
  await page.waitForFunction(() => document.pictureInPictureElement === null, null, { timeout: 3000 });
});

test("leaving a tab that plays a video with sound floats it, and showing the tab again ends that", async () => {
  await page.evaluate(() => document.querySelector("video")!.play());
  await page.waitForFunction(() => !document.querySelector("video")!.paused);
  await hush.newTab(fixtures.url("/hello"));
  const away = await hush.waitFor("the video floating", s => s.page?.title === "Hello" && s.pip.shown);
  helloTab = away.tabs.general.active;
  expect(away.pip).toMatchObject({ tab: videoTab, byHush: true, playing: true, hasVideo: true });
  expect(await video(page)).toEqual({ paused: false, inPiP: true });
  expect(hush.log()).toContain("pip from 127.0.0.1, started by Hush");

  await hush.click(...center(row(away, videoTab).frame));
  await hush.waitFor("the video back in its tab", s => s.tabs.general.active === videoTab && !s.pip.shown);
  expect(await video(page)).toEqual({ paused: false, inPiP: false });
});

test("leaving the Space floats the video, and Back to Tab returns to its Space and tab", async () => {
  await hush.key("2", "ctrl");
  const away = await hush.waitFor("Campus with the video floating", s => s.space === "campus" && s.pip.shown);
  expect(away.pip).toMatchObject({ tab: videoTab, space: "general", byHush: true });
  await hush.pip().click(...center(away.pip.back));
  await hush.waitFor("the video's tab", s => s.space === "general" && s.tabs.general.active === videoTab && !s.pip.shown);
  expect(await video(page)).toEqual({ paused: false, inPiP: false });
});

test("a muted tab doesn't float its video", async () => {
  const shown = await hush.state();
  // A WebKit test page plays no sound, so its row has no speaker and the row menu mutes it.
  await hush.menu(...center(row(shown, videoTab).frame), "Mute Tab");
  await hush.waitFor("the tab muted", s => audio(s, videoTab) === "muted");
  const tries = hush.log().split("auto pip for").length;
  await hush.click(...center(row(shown, helloTab).frame));
  const away = await hush.waitFor("the hello tab", s => s.tabs.general.active === helloTab);
  expect(away.pip.shown).toBe(false);
  expect(hush.log().split("auto pip for").length).toBe(tries);
  await hush.menu(...center(row(away, videoTab).frame), "Unmute Tab");
  await hush.waitFor("the tab unmuted", s => audio(s, videoTab) !== "muted");
});

test("an agent page's request is turned down", async () => {
  const started = await hush.call("task.start", { name: "watcher", space: "general", allow: ["*"] });
  const agent = await hush.pageFor(started.targetIDs[0]);
  await agent.goto(fixtures.url("/video"));
  await playing(agent);
  await request(agent);
  await agent.waitForFunction(() => document.pictureInPictureElement === null);
  expect(hush.log()).toContain("pip from 127.0.0.1 turned down: not the user's tab");
  expect((await hush.state()).pip.shown).toBe(false);
  await hush.call("task.end", { name: "watcher" });
});

test("a hidden tab in PiP stays awake, and closing it takes the panel down", async () => {
  await hush.click(...center(row(await hush.state(), videoTab).frame));
  await hush.waitFor("the video tab", s => s.tabs.general.active === videoTab);
  expect(await request(page)).toBe(true);
  await hush.waitFor("the panel", s => s.pip.shown && s.pip.tab === videoTab);
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("another tab", s => s.tabs.general.active !== videoTab && s.page?.title === "Hello");
  // The launch sleeps a tab hidden for a second, so twice that shows the video's tab kept awake.
  await Bun.sleep(2000);
  const hidden = await hush.state();
  expect(hidden.pip).toMatchObject({ shown: true, tab: videoTab });
  expect(hidden.tabs.general.open.find((t: any) => t.id === videoTab).life).toBe("alive");
  await hush.click(...center(row(hidden, videoTab).frame));
  await hush.waitFor("the video tab again", s => s.tabs.general.active === videoTab && s.pip.shown);
  await hush.key("w", "cmd");
  const closed = await hush.waitFor("the panel gone", s => !s.pip.shown && !s.tabs.general.open.some((t: any) => t.id === videoTab));
  expect(closed.pip.tab).toBeNull();
});

test("a video in another site's frame floats, and the panel's Pause, Play, skip and Close reach it", async () => {
  await hush.newTab(fixtures.url("/video-framed"));
  await hush.waitFor("the frame's video", s => s.page?.title === "Framed out paused");
  const framed = hush.pages().find(p => p.url().endsWith("/video-framed"))!;
  await framed.click("iframe");
  let s = await hush.waitFor("the frame's video floating", s => s.pip.shown && s.page?.title === "Framed pip playing");
  expect(s.pip.tab).toBe(s.tabs.general.active);
  s = await hush.waitFor("the frame's time", s => s.pip.seekable && s.pip.time.endsWith(" / 0:30"));
  await hush.pip().click(...center(s.pip.play));
  s = await hush.waitFor("paused", s => s.page?.title === "Framed pip paused" && s.pip.playLabel === "Play");
  await hush.pip().click(...center(s.pip.play));
  s = await hush.waitFor("playing", s => s.page?.title === "Framed pip playing" && s.pip.playLabel === "Pause");
  const start = await framed.evaluate(() => (window as any).framed.time);
  await hush.pip().click(...center(s.pip.skipForward));
  await framed.waitForFunction(t => (window as any).framed.time >= t + 9, start, { timeout: 3000 });
  const missed = hush.log().split("pip exit missed").length;
  await hush.pip().click(...center(s.pip.close));
  await hush.waitFor("the frame's video back in its page", s => !s.pip.shown && s.page?.title === "Framed out paused");
  expect(hush.log().split("pip exit missed").length).toBe(missed);
});

test("a frame that went away leaves the next tab leave to float the top frame's video", async () => {
  await hush.newTab(fixtures.url("/video-framed?top"));
  const own = await hush.waitFor("the frame's video", s => s.page?.title === "Framed out paused");
  const tab = own.tabs.general.active;
  const framed = hush.pages().find(p => p.url().endsWith("/video-framed?top"))!;
  await framed.evaluate(() => document.querySelector("video")!.play());
  // The frame's video plays last, so the frame is the newest one that could float.
  await framed.click("iframe");
  await hush.waitFor("the frame's video playing", s => s.page?.title === "Framed out playing");
  // A frame that rewrites itself drops Hush's listeners with its own, so its removal posts nothing and its old report stays.
  await framed.evaluate(() => document.querySelector("iframe")!.contentWindow!.postMessage("rewrite", "*"));
  await hush.waitFor("the frame rewritten", s => s.page?.title === "Framed rewritten");
  await framed.evaluate(() => document.querySelector("iframe")!.remove());
  const failed = hush.log().split("auto pip failed").length;
  await hush.newTab(fixtures.url("/hello"));
  await hush.waitFor("the top frame's video floating", s => s.page?.title === "Hello" && s.pip.shown && s.pip.tab === tab);
  expect(await framed.evaluate(() => document.pictureInPictureElement === document.querySelector("video"))).toBe(true);
  expect(hush.log().split("auto pip failed").length).toBe(failed);
  await hush.click(...center(row(await hush.state(), tab).frame));
  await hush.waitFor("the video back in its page", s => s.tabs.general.active === tab && !s.pip.shown);
});

test("a frame that leaves while Hush asks it to float hands the float to the next newest frame", async () => {
  // The last test's page still plays, so it pauses first or the leave to the next tab would float it.
  await hush.pages().find(p => p.url().endsWith("/video-framed?top"))!.evaluate(() => document.querySelector("video")!.pause());
  await hush.newTab(fixtures.url("/video-framed?top&same"));
  const own = await hush.waitFor("the frame's video", s => s.page?.title === "Framed out paused" && s.page.url.endsWith("?top&same"));
  const tab = own.tabs.general.active;
  const framed = hush.pages().find(p => p.url().endsWith("?top&same"))!;
  await framed.evaluate(() => document.querySelector("video")!.play());
  await framed.click("iframe");
  await hush.waitFor("the frame's video playing", s => s.page?.title === "Framed out playing");
  const hello = center(row(await hush.state(), helloTab).frame);
  const failed = hush.log().split("auto pip failed").length;
  // A sync request holds the page's thread with its frame's, so Hush's ask to the frame runs only once the page dropped the frame.
  const freed = framed.evaluate(() => {
    const held = new XMLHttpRequest();
    held.open("GET", "/held", false);
    held.send();
    document.querySelector("iframe")!.remove();
  });
  const end = performance.now() + 5000;
  while (fixtures.held() === 0 && performance.now() < end) await Bun.sleep(10);
  expect(fixtures.held()).toBe(1);
  await hush.click(...hello);
  fixtures.release();
  await freed;
  await hush.waitFor("the top frame's video floating", s => s.tabs.general.active === helloTab && s.pip.shown && s.pip.tab === tab);
  expect(await framed.evaluate(() => document.pictureInPictureElement === document.querySelector("video"))).toBe(true);
  expect(hush.log().split("auto pip failed").length).toBe(failed);
  await hush.click(...center(row(await hush.state(), tab).frame));
  await hush.waitFor("the video back in its page", s => s.tabs.general.active === tab && !s.pip.shown);
});

// WebKit leaves the document's element empty when an older video leaves after a newer one came, so a video's own mode counts there too.
const floatingVideos = (p: Page) => p.evaluate(() => [...document.querySelectorAll("video")]
  .filter(v => v === document.pictureInPictureElement || (v as any).webkitPresentationMode === "picture-in-picture").map(v => v.id));

async function videosTab(query: string) {
  // The tab before can still play a video, and leaving it would float that one.
  const before = (await hush.state()).page?.url;
  await hush.pages().find(p => p.url() === before)?.evaluate(() => document.querySelectorAll("video").forEach(v => v.pause()));
  await hush.newTab(fixtures.url("/videos" + query));
  await hush.waitFor("the videos", s => s.page?.title === "Videos" && s.page.url.endsWith("/videos" + query));
  const two = await hush.waitForPage("the videos", p => p.url().endsWith("/videos" + query));
  // WebKit's gesture from the harness lasts only until the script's first await, so both start in one go.
  await two.evaluate(() => Promise.all([...document.querySelectorAll("video")].map(v => v.play())));
  return two;
}

async function closeVideos(two: Page) {
  const s = await hush.state();
  const missed = hush.log().split("pip exit missed").length;
  await hush.pip().click(...center(s.pip.close));
  await hush.waitFor("the panel gone", s => !s.pip.shown);
  await two.waitForFunction(() => ![...document.querySelectorAll("video")].some(v => v === document.pictureInPictureElement || (v as any).webkitPresentationMode === "picture-in-picture"), null, { timeout: 3000 });
  expect(hush.log().split("pip exit missed").length).toBe(missed);
  await two.evaluate(() => document.querySelectorAll("video").forEach(v => v.pause()));
  await hush.key("w", "cmd");
  // The next test pauses the shown tab's videos by its address, which this closing page can still share.
  await hush.waitFor("the videos tab closed", () => !hush.pages().includes(two));
}

test("a page that floats a second video moves the panel to it, and the first video's leave never ends that", async () => {
  const two = await videosTab("");
  await two.evaluate(() => document.querySelector<HTMLVideoElement>("#a")!.requestPictureInPicture());
  await hush.waitFor("the first video floating", s => s.pip.shown);
  await two.evaluate(() => document.querySelector<HTMLVideoElement>("#b")!.requestPictureInPicture());
  await two.waitForFunction(() => document.querySelector("#a") !== document.pictureInPictureElement && (document.querySelector("#a") as any).webkitPresentationMode !== "picture-in-picture", null, { timeout: 3000 });
  expect(await floatingVideos(two)).toEqual(["b"]);
  expect((await hush.state()).pip.shown).toBe(true);
  // A video that loses its source leaves PiP, so the first one's leave comes again here.
  await two.evaluate(() => { const a = document.querySelector<HTMLVideoElement>("#a")!; a.removeAttribute("src"); a.load(); });
  await two.waitForFunction(() => document.querySelector<HTMLVideoElement>("#a")!.networkState === HTMLMediaElement.NETWORK_EMPTY);
  let s = await hush.waitFor("the second video's time", s => s.pip.shown && s.pip.time.endsWith(" / 0:30"));
  expect(await floatingVideos(two)).toEqual(["b"]);
  await hush.pip().click(...center(s.pip.play));
  await two.waitForFunction(() => document.querySelector<HTMLVideoElement>("#b")!.paused, null, { timeout: 3000 });
  s = await hush.waitFor("paused", s => s.pip.playLabel === "Play");
  await closeVideos(two);
});

test("a float Hush takes while a turned-down float's exit is on its way keeps its panel past that exit's second", async () => {
  const two = await videosTab("?down");
  await hush.call("debug.pipTurnDown", { count: 1 });
  const missed = hush.log().split("pip exit missed").length;
  await two.evaluate(() => { for (const v of document.querySelectorAll("video")) v.requestPictureInPicture().catch(() => {}); });
  await hush.waitFor("the second video's panel", s => s.pip.shown && hush.log().includes("pip from 127.0.0.1 turned down: a test asked"));
  // The turned-down float's exit gives up after a second, so the panel must outlast that.
  await Bun.sleep(1500);
  expect((await hush.state()).pip.shown).toBe(true);
  expect(await floatingVideos(two)).toEqual(["b"]);
  expect(hush.log().split("pip exit missed").length).toBe(missed);
  await closeVideos(two);
});
