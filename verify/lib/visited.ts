import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// A browsing history the size of one in daily use. The page count and the 277 bytes a page are a real profile's on 2026-12-06,
// and every address and title here is made up.
export const visitedPages = 67_376;

const words = ("amber anchor apple atlas autumn badge basin beacon birch bottle bridge butter cabin candle canyon carpet castle cedar cherry cider " +
  "cloud copper coral cotton cradle desert dinner dragon drawer engine evening fabric falcon feather fiddle forest fossil galaxy garden ginger " +
  "glacier granite guitar hammer harbor hazel helmet hollow honey island ivory jacket jungle kettle kitten ladder lantern laurel ledger lemon " +
  "linen lizard magnet maple marble meadow mirror mitten morning mountain napkin nectar needle nickel oasis ocean olive orbit orchard oyster " +
  "paddle paper parcel pebble pepper pillow planet pocket prairie pumpkin quarry quill rabbit radish ribbon river rocket saddle sailor salmon " +
  "shadow signal silver spider spring summer sunset tailor teapot thimble thunder timber tunnel umbrella valley velvet violet walnut willow " +
  "window winter yarrow zephyr").split(" ");

type Row = { url: string; title: string; visits: number; typed: number; last: number };

// The same rows every run, apart from the dates, which count back from now because the ranking weighs a page by its age.
export function madeUpHistory(now = Date.now()): Row[] {
  let seed = 7;
  const below = (n: number) => {
    seed = (Math.imul(seed, 1_103_515_245) + 12_345) & 0x7fffffff;
    return (seed >>> 8) % n;
  };
  const word = () => words[below(words.length)]!;
  const today = now / 1000 - 978_307_200;
  return Array.from({ length: visitedPages }, (_, i) => {
    const site = below(900);
    const host = `${words[site % words.length]}${site}.test`;
    const token = Array.from({ length: 24 },() => below(65_536).toString(16).padStart(4, "0")).join("");
    const often = below(20) === 0;
    return {
      url: `https://${below(3) ? "" : "www."}${host}/${word()}/${word()}-${word()}/${i}?q=${token}&view=${word()}`,
      title: `${word()} ${word()} ${word()} ${word()} ${word()} ${i} | ${words[site % words.length]}`.replace(/^./, c => c.toUpperCase()),
      visits: often ? 2 + below(60) : 1 + below(2),
      typed: often ? below(4) : 0,
      last: Math.round((today - below(700 * 86_400)) * 1000) / 1000,
    };
  });
}

// The file Hush writes for a profile, whose Swift encoder escapes each slash.
export const historyFile = (rows: Row[]) => JSON.stringify({ history: rows, searches: [], zooms: {} }).replaceAll("/", "\\/");

// One Space on one profile, so a launch with a history and one without it differ only in that file.
export function visitedProfile(dir: string, history: string) {
  const profile = join(dir, "User Data", "Default");
  mkdirSync(profile, { recursive: true });
  writeFileSync(join(dir, "spaces.json"), JSON.stringify({ version: 2, spaces: [{ id: "general", name: "General", sites: [], profile: "Default" }] }));
  writeFileSync(join(profile, "profile.json"), history);
}

// Each letter starts a word in 22,000 to 47,000 of the pages, and each long query ends in a page's own number, so it finds that page alone.
export const shortKeys = ["s", "p", "c", "m", "b", "a", "r", "l", "g"];
export const longQueries = (rows: Row[]) => Array.from({ length: 9 }, (_, i) => {
  const page = 20_011 + i * 5_003;
  const [first, second] = rows[page]!.title.toLowerCase().split(" ");
  return `${first} ${second} ${page}`;
});
