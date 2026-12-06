import { afterAll, beforeAll, expect, test } from "bun:test";
import type { Page } from "playwright";
import { Hush, expectQuit } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { center, row } from "../lib/sidebar";
import { instance, speakerPids } from "../lib/speaker";

// S28 tab audio: a tab playing sound shows a speaker in its row, a click mutes it, the row menu unmutes it, and a
// muted tab keeps its slashed speaker while silent, through a sleep. A tab playing out of sight gets media controls above
// the Space buttons. A test instance plays only media with no sound.
const fixtures = serveFixtures();
let hush: Hush;

beforeAll(async () => {
  // --hush-restored-awake keeps a relaunch's tabs from sleeping, so the sleep step runs without it.
  hush = await Hush.launch("audio", {
    cdp: false,
    args: ["--hush-url", fixtures.url("/hello"), "--hush-sleep-after", "1", "--autoplay-policy=no-user-gesture-required"],
  });
  start = (await hush.waitFor("the start tab", s => s.page?.title === "Hello")).tabs.general.active;
});

afterAll(async () => {
  fixtures.stop();
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const open = (s: any) => s.tabs.general.open as any[];
const audio = (s: any, id: string) => row(s, id) as ReturnType<typeof row> & { audio: string | null; audioButton: any };

// A test must leave Control Center and the play key to the user's player, so the instance publishes no Now Playing while its clip plays.
async function publishesNoNowPlaying() {
  const read = await hush.call("debug.nowPlaying");
  expect(read.info).toEqual({});
  expect(read.state).toBe("unknown");
  expect(Object.fromEntries(Object.entries(read.commands).map(([name, command]: [string, any]) => [name, command?.targets])))
    .toEqual({ play: false, pause: false, toggle: false, next: false, previous: false });
  expect(read.pages.filter((page: any) => page.timedOut || page.active || page.registered)).toEqual([]);
}

let start: string;
let tone: string;

test("a muted tab stays muted while silent, through a sleep, and plays muted when it wakes", async () => {
  const life = (s: any, id: string) => open(s).find(t => t.id === id)?.life;
  await hush.newTab(fixtures.url("/hello"));
  tone = (await hush.waitFor("a second tab", s => s.tabs.general.active !== start && s.page.title === "Hello")).tabs.general.active;
  const before = await hush.state();
  await hush.click(...center(row(before, start).frame));
  await hush.waitFor("the start tab awake", s => s.tabs.general.active === start && life(s, start) === "alive" && !s.page.loading);
  await hush.menu(...center(row(before, start).frame), "Mute Tab");
  const silent = await hush.waitFor("the silent tab muted", s => audio(s, start).audio === "muted");
  expect(audio(silent, start).audioButton).not.toBeNull();
  await hush.click(...center(row(silent, tone).frame));
  const asleep = await hush.waitFor("the muted tab asleep", s => s.tabs.general.active === tone && life(s, start) === "discarded");
  expect(audio(asleep, start).audio).toBe("muted");

  await hush.click(...center(row(asleep, start).frame));
  const awake = await hush.waitFor("the muted tab awake", s => s.tabs.general.active === start && s.page.title === "Hello" && !s.page.loading);
  expect(audio(awake, start).audio).toBe("muted");
  // The tone would open the Mac's speaker, so the tab unmutes silent and shows no speaker.
  await hush.click(...center(audio(awake, start).audioButton));
  await hush.waitFor("the tab unmuted", s => audio(s, start).audio === null && audio(s, start).audioButton === null);
});

test("a video with no audio track shows no media bar once its tab hides", async () => {
  await hush.newTab(fixtures.url("/video"));
  await hush.waitFor("the video", s => s.page?.title?.startsWith("Video "));
  await hush.pages().find(p => p.url().endsWith("/video"))!.evaluate(() => document.querySelector("video")!.play().then(() => { document.title = "Video playing"; }));
  const shown = await hush.waitFor("the video playing", s => s.page.title === "Video playing");
  const clip = shown.tabs.general.active;
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(row(shown, start).frame));
  const floats = hush.log().split("auto pip for").length;
  // A sleeping tab has no media, so its sleep is the moment a bar could no longer come.
  const away = await hush.waitFor("the video asleep, a media bar or the video floating", s => s.tabs.general.active === start
    && (s.sidebar.media !== null || s.pip.shown || open(s).find(t => t.id === clip)?.life === "discarded"));
  expect(away.sidebar.media).toBeNull();
  expect(away.motion.filter((m: any) => m.view === "mediaBar")).toEqual([]);
  // This launch has no --hush-silent-floats, so a video that plays no sound stays in its tab, as a muted one does.
  expect(away.pip.shown).toBe(false);
  expect(hush.log().split("auto pip for").length).toBe(floats);
});

const mse = async (name: string) => {
  await hush.newTab(fixtures.url("/mse?" + name));
  const shown = await hush.waitFor("the video fed in", s => s.page?.title === "MSE 0 0" && s.page.url.endsWith("?" + name));
  return { tab: shown.tabs.general.active as string, page: hush.pages().find(p => p.url().endsWith("?" + name))! };
};
// The bar comes with the switch and a sleeping tab has no media, so each read follows a round trip through the page while the tab is awake.
const hiddenAwake = async (tab: string, page: Page) => {
  await hush.waitFor("the start tab", s => s.tabs.general.active === start);
  await page.evaluate(() => 0);
  const s = await hush.state();
  expect(open(s).find(t => t.id === tab)?.life).toBe("alive");
  return s;
};

test("a video fed through MediaSource reads its audio track once the audio init segment is in, and shows no bar until it plays", async () => {
  const { tab, page } = await mse("unplayed");
  expect(await page.evaluate(() => document.querySelector("video")!.audioTracks.length)).toBe(0);
  await page.evaluate(() => (window as any).feedAudio());
  // The title counts the addtrack events, so this reads one audio track and one event.
  await hush.waitFor("the audio track", s => s.page?.title === "MSE 1 1");
  expect(await page.evaluate(() => document.querySelector("video")!.paused)).toBe(true);
  expect(speakerPids(hush.pid)).toEqual([]);
  await hush.click(...center(row(await hush.state(), start).frame));
  expect((await hiddenAwake(tab, page)).sidebar.media).toBeNull();
});

test("a fed video with no audio track shows no bar while it plays, and one whose audio track comes later shows the bar", async () => {
  const { tab, page } = await mse("played");
  await page.evaluate(() => document.querySelector("video")!.play());
  await hush.waitFor("the feed playing", s => s.page?.title === "MSE 0 0 playing");
  expect(speakerPids(hush.pid)).toEqual([]);
  // Every speaker check reads this list of processes, so it must hold WebKit's GPU process or each check would pass on nothing.
  const commands = Bun.spawnSync(["ps", "-o", "command=", "-p", instance(hush.pid).join(",")]).stdout.toString();
  expect(commands).toContain("com.apple.WebKit.GPU");
  await hush.click(...center(row(await hush.state(), start).frame));
  expect((await hiddenAwake(tab, page)).sidebar.media).toBeNull();

  const late = await mse("late");
  await late.page.evaluate(() => document.querySelector("video")!.play());
  await hush.waitFor("the feed playing", s => s.page?.title === "MSE 0 0 playing");
  await late.page.evaluate(() => document.querySelector("video")!.pause());
  await hush.waitFor("the feed paused", s => s.page?.title === "MSE 0 0");
  // Only the audio track's addtrack event comes after the last pause, so this bar rests on Hush hearing it.
  await late.page.evaluate(() => (window as any).feedAudio());
  await hush.waitFor("the late audio track", s => s.page?.title === "MSE 1 1");
  expect(speakerPids(hush.pid)).toEqual([]);
  await hush.click(...center(row(await hush.state(), start).frame));
  const bar = await hiddenAwake(late.tab, late.page);
  expect(bar.sidebar.media).toMatchObject({ tab: late.tab, playing: false, playLabel: "Play" });
  // The song check below counts the bar's entrance, so the fed tabs close first.
  for (const id of [tab, late.tab]) {
    await hush.click(...center(row(await hush.state(), id).frame));
    await hush.waitFor("the feed shown", s => s.tabs.general.active === id);
    await hush.key("w", "cmd");
    await hush.waitFor("the feed closed", s => !open(s).some(t => t.id === id));
  }
  await hush.waitFor("no media bar", s => s.sidebar.media === null);
});

test("a tab playing out of sight shows media controls above the Spaces that pause, play, skip and show its tab", async () => {
  await hush.newTab(fixtures.url("/song"));
  await hush.waitFor("the song", s => s.page?.title?.startsWith("Song"));
  // WebKit lets a test page play only after a gesture, which the harness's script carries.
  await hush.pages().find(p => p.url().endsWith("/song"))!.evaluate(() => document.querySelector("audio")!.play());
  const shown = await hush.waitFor("the song playing", s => s.page.title === "Song playing");
  const song = shown.tabs.general.active;
  expect(shown.sidebar.media).toBeNull();
  await publishesNoNowPlaying();

  const entrances = (s: any) => s.motion.filter((m: any) => m.view === "mediaBar");
  await hush.call("debug.motion", { clear: true });
  await hush.click(...center(row(shown, start).frame));
  // WebKit suspends a hidden page's media that plays no sound, so the song reads paused out of sight.
  const away = { title: "Song paused", playing: false, label: "Play" };
  let s = await hush.waitFor("the media bar", s => s.tabs.general.active === start && s.sidebar.media?.playing === away.playing
    && s.sidebar.media.title === away.title);
  expect(entrances(s)).toEqual([{ view: "mediaBar", kind: "enter", duration: 0.2, scale: 0.97, reduced: false }]);
  expect(s.sidebar.media).toMatchObject({ tab: song, space: shown.space, playLabel: away.label });
  expect(s.sidebar.media.previous).not.toBeNull();
  expect(s.sidebar.media.next).not.toBeNull();
  expect(s.sidebar.media.frame.y + s.sidebar.media.frame.h).toBeLessThanOrEqual(s.sidebar.spaces[0].frame.y);
  await hush.capture("media-bar");
  await hush.hover(...center(s.sidebar.media.play));
  const lit = await hush.state();
  expect(lit.lit).toEqual([away.label]);
  // A click on the bar shows its tab, so the whole bar lights under the pointer.
  expect(lit.sidebar.media.hovering).toBe(true);
  await hush.capture("media-bar-hover");
  await hush.hover(lit.sidebar.card.x + 40, lit.sidebar.card.y + 40);
  expect((await hush.state()).sidebar.media.hovering).toBe(false);
  await hush.click(...center(s.sidebar.media.next));
  s = await hush.waitFor("the next track", s => s.sidebar.media?.title === `${away.title} 1`);
  expect(entrances(s)).toHaveLength(1);
  await publishesNoNowPlaying();
  expect(speakerPids(hush.pid)).toEqual([]);

  const bar = s.sidebar.media.frame;
  await hush.click(bar.x + 20, bar.y + bar.h / 2);
  await hush.waitFor("the song tab shown", s => s.tabs.general.active === song && s.sidebar.media === null);
});

// WebKit opens the Mac's speaker for any media that plays, muted or not, so a test's pages never start media on their own the way a real site's muted video does.
test("a page's own autoplay stays paused and opens no speaker", async () => {
  await hush.newTab(fixtures.url("/autoplay"));
  const s = await hush.waitFor("both clips able to play", s => s.page?.title?.startsWith("Autoplay "));
  expect(s.page.title).toBe("Autoplay paused 0.0 paused 0.0");
  expect(speakerPids(hush.pid)).toEqual([]);
});
