import { afterAll, beforeAll, expect, test } from "bun:test";
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Hush, expectQuit, repo } from "../lib/hush";
import { serveFixtures } from "../lib/fixtures";
import { Mcp } from "../lib/mcp";
import { center } from "../lib/sidebar";

// S51 Claude changes the user's settings: hush-agent's tools make, change and delete Spaces and add, move and remove sidebar
// items. A remove or a delete waits for the user's OK in the permission prompt with a banner, and changes nothing without it.
// Each call that changed something or asked the user lands in tasks/edits.jsonl.
// An ask from an Ask Claude chat shows in that chat while the user can see it, and a fake claude holds that chat open.
const fixtures = serveFixtures();
const fake = join(repo, "verify/.build/fake-claude");
mkdirSync(join(repo, "verify/.build"), { recursive: true });
writeFileSync(fake, `#!/bin/sh\nexec "${process.execPath}" "${join(repo, "verify/lib/fake-claude.ts")}" "$@"\n`);
chmodSync(fake, 0o755);
let hush: Hush;
let mcp: Mcp;

beforeAll(async () => {
  hush = await Hush.launch("edits", { cdp: false, args: ["--hush-claude", fake, "--hush-url", fixtures.url("/hello")] });
  mcp = await Mcp.start(join(hush.dir, "control.sock"));
  await hush.waitFor("the hello page", s => s.page?.title === "Hello" && !s.page.loading);
});

afterAll(async () => {
  fixtures.stop();
  expect(await mcp.close()).toBe(0);
  expect(mcp.stderr).toBe("");
  const quit = await hush.quit();
  expectQuit(quit);
  hush.dropProfile();
});

const general = (s: any) => s.tabs.general;
const button = (s: any, id: string) => s.sidebar.spaces.find((b: any) => b.id === id);
const savedSpaces = () => JSON.parse(readFileSync(join(hush.dir, "spaces.json"), "utf8")).spaces;
const savedTabs = () => JSON.parse(readFileSync(join(hush.dir, "tabs.json"), "utf8")).spaces;
const moveMotion = (s: any) => s.motion.filter((m: any) => m.view.startsWith("move"));
const glided = { view: "moveShift", kind: "glide", duration: 0.2, scale: null, reduced: false };
const shortOf = (text: string) => text.match(/\[([0-9a-f]+)\]/)![1];
const fails = async (tool: string, args: object) => {
  const reply = await mcp.tool(tool, args);
  expect(reply.isError).toBe(true);
  return reply.text;
};
let pin: string;
let fav: string;
let work: string;

test("space_create makes a Space on a new profile or on another Space's without switching to it, and a bad color makes nothing", async () => {
  expect(await fails("space_create", { name: "Reading", from: "new", color: "Mauve" }))
    .toBe("bad_color: no color Mauve, the colors are Blue, Purple, Pink, Red, Orange, Yellow, Green, Teal, Gray, Black");
  expect(await fails("space_create", { name: "campus", from: "new" })).toBe("bad_name: another Space is already named Campus");
  // A Space keeps its profile for good, so Claude has to name one.
  expect(await fails("space_create", { name: "Reading" }))
    .toBe("bad_args: space_create needs from, a string: \"new\" for a profile of its own, or the id or name of the Space whose profile the new Space shares.");
  expect(await fails("space_create", { name: "Reading", from: "Nowhere" })).toBe("no_space: no Space Nowhere");
  expect(await fails("space_create", { name: "Reading", from: "new", pinned: true }))
    .toBe("bad_args: pinned copies a Space's pinned tabs, so from has to name a Space");
  expect((await hush.state()).spaces.length).toBe(4);

  const made = await mcp.tool("space_create", { name: "Reading", from: "new", color: "teal", icon: "📚", sites: ["example.org"] });
  expect(made.isError).toBe(false);
  expect(made.text).toBe("made the Space Reading (id reading, Teal, icon 📚, sites example.org)");
  const s = await hush.waitFor("the Reading button", s => button(s, "reading") !== undefined);
  expect(s.space).toBe("general");
  expect(button(s, "reading")).toMatchObject({ name: "Reading", color: "Teal", icon: "📚" });
  expect(s.spaces.find((x: any) => x.id === "reading")).toEqual({ id: "reading", loaded: false, pages: 0, sites: ["example.org"] });
  expect(savedSpaces().find((x: any) => x.id === "reading")).toMatchObject({ name: "Reading", icon: "📚", sites: ["example.org"] });

  const shared = await mcp.tool("space_create", { name: "Notes", from: "General", color: "pink" });
  expect(shared.text).toBe("made the Space Notes (id notes, Pink, shares a profile with general)");
  await hush.waitFor("the Notes button", s => button(s, "notes") !== undefined);
  const listed = JSON.parse((await mcp.tool("spaces_list", {})).text);
  const row = (id: string) => listed.find((x: any) => x.id === id);
  expect(row("notes").profile).toBe(row("general").profile);
  expect(row("general").sharesWith).toEqual(["notes"]);
  expect(row("reading").sharesWith).toEqual([]);
  expect(row("reading").profile).not.toBe(row("general").profile);
  expect((await hush.state()).space).toBe("general");
});

test("space_update renames a Space, gives it one of Hush's icons and takes a site from General", async () => {
  expect((await mcp.tool("space_update", { space: "General", sites: ["mail.example", "news.example"] })).text)
    .toBe("changed the Space General (id general, Blue, sites mail.example, news.example, shares a profile with notes)");
  expect(await fails("space_update", { space: "reading" })).toBe("nothing_to_change: pass a name, color, icon or sites to change");
  expect(await fails("space_update", { space: "reading", name: "Office" })).toBe("bad_name: another Space is already named Office");
  // A wrong icon name fails with Hush's names before anything changes, so Claude never has to guess one.
  const unknown = await fails("space_update", { space: "reading", name: "Books", icon: "books" });
  expect(unknown).toStartWith("unknown_icon: no icon books, pass one emoji or letter, or one of Hush's icons: home, work, school, book, ");
  expect(unknown).toEndWith(", leaf, flame, moon");
  expect(button(await hush.state(), "reading")).toMatchObject({ name: "Reading", icon: "📚" });

  const changed = await mcp.tool("space_update", { space: "reading", name: "Books", icon: "Book", sites: ["example.org", "news.example"] });
  expect(changed.text).toBe("changed the Space Books (id reading, Teal, icon book, sites example.org, news.example)\ntook news.example from General");
  const s = await hush.waitFor("Books in the Space bar", s => button(s, "reading")?.name === "Books");
  expect(button(s, "reading")).toMatchObject({ icon: "book", glyph: "book.fill" });
  expect(savedSpaces().find((x: any) => x.id === "reading").icon).toBe("book");
  expect(s.spaces.find((x: any) => x.id === "general").sites).toEqual(["mail.example"]);
  expect(s.spaces.find((x: any) => x.id === "reading").sites).toEqual(["example.org", "news.example"]);
  expect(s.space).toBe("general");
});

test("sidebar_add pins a tab, adds a favorite and a folder, and fills a Space the user hasn't opened without loading it", async () => {
  await hush.call("debug.motion", { clear: true });
  const pinned = await mcp.tool("sidebar_add", { space: "general", url: fixtures.url("/second"), title: "Second" });
  expect(pinned.text).toMatch(/^added \[[0-9a-f]{6}\] "Second" at pinned 0$/);
  pin = shortOf(pinned.text);
  let s = await hush.waitFor("the pinned tab", s => general(s).pinned.length === 1);
  expect(general(s).pinned[0]).toMatchObject({ url: fixtures.url("/second"), title: "Second", loaded: false });
  expect(general(s).pinned[0].id.toLowerCase().replaceAll("-", "")).toStartWith(pin);
  expect(moveMotion(s)).toContainEqual(glided);

  fav = shortOf((await mcp.tool("sidebar_add", { space: "general", url: fixtures.url("/hello?fav"), title: "Fav", where: "favorites" })).text);
  const folder = await mcp.tool("sidebar_add", { space: "General", folder_name: "Work" });
  expect(folder.text).toMatch(/^added \[[0-9a-f]{6}\] "Work" at pinned 1$/);
  work = shortOf(folder.text);
  s = await hush.waitFor("the favorite and the folder", s => general(s).favorites.length === 1 && general(s).folders.length === 1);
  expect(general(s).favorites[0]).toMatchObject({ title: "Fav", loaded: false });
  expect(general(s).folders[0]).toMatchObject({ name: "Work", parent: null, items: [] });
  expect(s.page.title).toBe("Hello");

  expect(await fails("sidebar_add", { space: "general", url: "file:///etc/hosts" })).toBe("bad_url: url must be an http or https address");
  expect(await fails("sidebar_add", { space: "general", url: fixtures.url("/x"), folder_name: "Both" }))
    .toBe("bad_args: pass a url for a tab or a folder_name for a folder, and not both");
  expect(await fails("sidebar_add", { space: "general", folder_name: "Deep", where: "open" }))
    .toBe("bad_place: a folder lives in the pinned section, so leave where out or pass pinned");

  const later = await mcp.tool("sidebar_add", { space: "Books", url: fixtures.url("/second?later"), title: "Later" });
  expect(later.text).toMatch(/^added \[[0-9a-f]{6}\] "Later" at pinned 0$/);
  s = await hush.state();
  expect(s.spaces.find((x: any) => x.id === "reading")).toMatchObject({ loaded: false, pages: 0 });
  expect(s.tabs.reading).toBeUndefined();
  expect((await mcp.tool("tabs_list", { space: "Books" })).text)
    .toBe(`Books\npinned:\n  [${shortOf(later.text)}] ${fixtures.url("/second?later")} "Later"`);
  await hush.waitFor("Later saved to tabs.json", () => JSON.stringify(savedTabs().reading ?? {}).includes("/second?later"));
});

test("sidebar_update moves the pinned tab into the folder with the menu's glide and renames it", async () => {
  await hush.call("debug.motion", { clear: true });
  const moved = await mcp.tool("sidebar_update", { space: "general", item: pin.toUpperCase(), folder: `[${work}]` });
  expect(moved.text).toBe(`changed [${pin}] "Second" at pinned in Work 0`);
  let s = await hush.waitFor("the tab in Work", s => general(s).folders[0].items.length === 1);
  expect(general(s).folders[0].items).toEqual([general(s).pinned[0].id]);
  expect(moveMotion(s)).toEqual([glided]);

  expect((await mcp.tool("sidebar_update", { space: "general", item: pin, name: "Read later" })).text)
    .toBe(`changed [${pin}] "Read later" at pinned in Work 0`);
  s = await hush.waitFor("the new name", s => general(s).pinned[0].name === "Read later");
  expect(s.sidebar.rows.find((r: any) => r.id === general(s).pinned[0].id)?.title).toBe("Read later");

  expect(await fails("sidebar_update", { space: "general", item: work, where: "favorites" }))
    .toBe("bad_place: a folder moves only within the pinned section and never into itself");
  expect(await fails("sidebar_update", { space: "general", item: "abc" }))
    .toBe("unknown_item: no tab or folder abc in the sidebar, so call tabs_list for the ids");
  expect(await fails("sidebar_update", { space: "general", item: fav, folder: pin })).toBe(`unknown_item: ${pin} is a tab, not a folder`);
  await hush.capture("updated");
});

test("sidebar_remove waits for the user, Don't Allow changes nothing, and Remove takes the tab and folder, and Cmd+Shift+T brings the tab back pinned", async () => {
  expect(await fails("sidebar_remove", { space: "general", items: [pin, "ffffff"] }))
    .toBe("unknown_item: no tab or folder ffffff in the sidebar, so call tabs_list for the ids");
  expect((await hush.state()).permission).toBeNull();

  const before = general(await hush.state());
  const lines = ["Remove the pinned tab Read later", "Remove the folder Work and keep its tabs"];
  const refused = mcp.tool("sidebar_remove", { space: "general", items: [pin, work] });
  let s = await hush.waitFor("Claude's ask", s => s.permission?.claude === true);
  expect(s.permission).toMatchObject({ claude: true, site: null, title: "Claude wants to", lines, buttons: ["Don't Allow", "Remove"] });
  expect(s.notifications).toEqual([{ edit: true, title: "Claude wants your OK", subtitle: "General", body: lines.join("\n") }]);
  expect(await hush.call("debug.notification", { edit: true })).toEqual({ clicked: "edit" });
  await hush.capture("remove-ask");
  expect(await fails("space_delete", { space: "Books" }))
    .toBe("ask_waiting: the user hasn't answered Claude's last ask yet, so wait for that one");

  await hush.click(...center(s.permission.deny));
  expect(await refused).toEqual({ text: "rejected: the user said no, so nothing changed", isError: true, images: [] });
  s = await hush.waitFor("the ask gone", s => s.permission === null);
  expect(s.notifications).toEqual([]);
  expect(general(s).pinned).toEqual(before.pinned);
  expect(general(s).folders).toEqual(before.folders);

  const removing = mcp.tool("sidebar_remove", { space: "general", items: [pin, work] });
  s = await hush.waitFor("the second ask", s => s.permission?.claude === true);
  await hush.click(...center(s.permission.allow));
  expect((await removing).text).toBe("removed 2 items, and Cmd+Shift+T brings a removed tab back");
  s = await hush.waitFor("the tab and folder gone", s => general(s).pinned.length === 0 && general(s).folders.length === 0);
  expect(s.permission).toBeNull();
  expect(s.notifications).toEqual([]);
  expect(general(s).favorites.length).toBe(1);
  expect(s.page.title).toBe("Hello");

  await hush.key("t", "cmd", "shift");
  s = await hush.waitFor("the removed tab back", s => general(s).pinned.some((t: any) => t.url === fixtures.url("/second")));
  // Its folder went with it, so it comes back pinned on its own, with its name.
  expect(general(s).pinned.map((t: any) => t.name)).toEqual(["Read later"]);
  expect(general(s).folders).toEqual([]);
  expect(general(s).open.some((t: any) => t.url === fixtures.url("/second"))).toBe(false);
});

test("space_delete returns not_answered when the user doesn't answer, Delete Space removes the Space, and General stays", async () => {
  expect(await fails("space_delete", { space: "general" })).toBe("general_stays: General holds the user's first sign-ins and Hush always keeps it");

  const started = Date.now();
  const unanswered = mcp.tool("space_delete", { space: "Books", wait_s: 1 });
  const asked = await hush.waitFor("the delete ask", s => s.permission?.claude === true);
  expect(asked.permission).toMatchObject({ lines: ["Delete the Space Books, with its tabs, sign-ins and history"], buttons: ["Don't Allow", "Delete Space"] });
  expect((await unanswered).text).toBe("not_answered: the user didn't answer in 1 s, so nothing changed");
  expect(Date.now() - started).toBeLessThan(5000);
  let s = await hush.waitFor("the ask dropped", s => s.permission === null && s.notifications.length === 0);
  expect(button(s, "reading")).toBeDefined();

  // Deleting a Space deletes its history, so the list of sites the user used in it goes too.
  const filled = () => JSON.parse(readFileSync(join(hush.dir, "sites.json"), "utf8")).filled;
  expect((await mcp.tool("history_search", { space: "Books" })).isError).toBe(false);
  await hush.waitFor("Books' sites read from its history", () => filled().includes("reading"));
  const deleting = mcp.tool("space_delete", { space: "Books" });
  s = await hush.waitFor("the delete ask again", s => s.permission?.claude === true);
  await hush.click(...center(s.permission.allow));
  expect((await deleting).text).toBe("deleted the Space Books");
  s = await hush.waitFor("Books gone", s => button(s, "reading") === undefined);
  expect(s.spaces.map((x: any) => x.id)).toEqual(["general", "campus", "office", "personal", "notes"]);
  expect(s.toast.text).toBe("Deleted Books");
  expect(s.space).toBe("general");
  expect(filled()).not.toContain("reading");

  // Notes shares General's profile, so the ask says the sign-ins stay and General keeps its pages.
  const { counts: { pages }, page: shown } = s;
  const sharing = mcp.tool("space_delete", { space: "Notes" });
  s = await hush.waitFor("the ask for Notes", s => s.permission?.claude === true);
  expect(s.permission.lines).toEqual(["Delete the Space Notes and its tabs, while its sign-ins and history stay with General"]);
  await hush.click(...center(s.permission.allow));
  expect((await sharing).text).toBe("deleted the Space Notes");
  s = await hush.waitFor("Notes gone", s => button(s, "notes") === undefined);
  expect(s.spaces.map((x: any) => x.id)).toEqual(["general", "campus", "office", "personal"]);
  expect(s.counts.pages).toBe(pages);
  expect(s.page).toMatchObject({ url: shown.url, loading: false });
});

test("edits.jsonl holds one line per change or ask, with no URL or name", async () => {
  const lines = readFileSync(join(hush.dir, "tasks", "edits.jsonl"), "utf8").trim().split("\n");
  for (const line of lines) {
    expect(line).not.toContain("127.0.0.1");
    expect(line).not.toContain("Books");
  }
  const done = (event: string, space: string, items = 1) => ({ event, space, items, outcome: "done" });
  expect(lines.map(line => {
    const { at, run, ...entry } = JSON.parse(line);
    expect(typeof at).toBe("string");
    expect(run).toBeNull();
    return entry;
  })).toEqual([
    done("space_create", "reading"), done("space_create", "notes"), done("space_update", "general"), done("space_update", "reading"),
    done("sidebar_add", "general"), done("sidebar_add", "general"), done("sidebar_add", "general"), done("sidebar_add", "reading"),
    done("sidebar_update", "general"), done("sidebar_update", "general"),
    { event: "sidebar_remove", space: "general", items: 2, outcome: "rejected" }, done("sidebar_remove", "general", 2),
    { event: "space_delete", space: "reading", items: 1, outcome: "not_answered" }, done("space_delete", "reading"),
    done("space_delete", "notes"),
  ]);
});

test("an ask from an Ask Claude chat shows in that chat, moves to the page's prompt while the chat is out of view, its banner opens the chat, and Stop drops it", async () => {
  await hush.call("debug.motion", { clear: true });
  await hush.key("e", "cmd");
  await hush.waitFor("the panel", s => s.answerCard.open && s.answerCard.inField);
  // The fake holds its answer at the marker, so the chat keeps running while a hush-agent calls the tools as that chat.
  await hush.type("say Tidy\u23F8ing up");
  await hush.key("return");
  let s = await hush.waitFor("the running chat", s => s.answerCard.run === "ask:1" && s.answerCard.status === "Running");
  expect(s.answerCard.ask).toBeNull();
  const scroll = s.answerCard.scroll.frame;
  const chat = await Mcp.start(join(hush.dir, "control.sock"), { HUSH_RUN: "ask:1" });
  const row = (s: any) => s.answerCard.historyMenu?.groups.flatMap((g: any) => g.rows).find((a: any) => a.name === "ask:1");
  const asked = { title: "Claude wants to", lines: ["Delete the Space Personal, with its tabs, sign-ins and history"],
                  buttons: ["Don't Allow", "Delete Space"], roles: ["plain", "primary"] };

  const refused = chat.tool("space_delete", { space: "Personal" });
  s = await hush.waitFor("the ask in the chat", s => s.answerCard.ask !== null);
  expect(s.answerCard.ask).toMatchObject(asked);
  expect(s.permission).toBeNull();
  expect(s.answerCard).toMatchObject({ status: "Needs you", placeholder: "Claude is waiting for you" });
  expect(s.toolbar.ask).toMatchObject({ dot: "orange" });
  expect(s.toolbar.ask.label).toContain("needs you");
  expect(s.motion.filter((m: any) => m.view === "answerCard.ask"))
    .toEqual([{ view: "answerCard.ask", kind: "enter", duration: 0.15, scale: null, reduced: false }]);
  // The card sits inside the panel between the transcript and the field, and the transcript gives up the room.
  const card = s.answerCard.ask.frame, panel = s.answerCard.frame;
  expect(card).toMatchObject({ x: panel.x + 10, w: panel.w - 20 });
  expect(card.y).toBe(s.answerCard.scroll.frame.y + s.answerCard.scroll.frame.h);
  expect(s.answerCard.scroll.frame.h).toBe(scroll.h - card.h - 10);
  expect(card.y + card.h).toBeLessThan(s.answerCard.field.y);
  for (const name of ["allow", "deny"]) {
    const button = s.answerCard.ask[name];
    expect(button.x).toBeGreaterThan(card.x);
    expect(button.x + button.w).toBeLessThan(card.x + card.w);
    expect(button.y + button.h).toBeLessThan(card.y + card.h);
  }
  await hush.capture("chat-ask");

  // The dropdown opens over the chat and leaves the ask in the chat, since the chat still shows under it.
  await hush.click(...center(s.answerCard.titleButton.frame));
  s = await hush.waitFor("the dropdown over the ask", s => s.answerCard.historyMenu != null && s.answerCard.ask !== null);
  expect(s.permission).toBeNull();
  expect(row(s)).toMatchObject({ name: "ask:1", title: "say Tidy\u23F8ing up", mark: "check" });
  await hush.key("escape");
  s = await hush.waitFor("the dropdown closed", s => s.answerCard.historyMenu === null && s.answerCard.ask !== null);
  // On a tab with no chat the panel has none of its own, so the ask waits in the page's prompt and the chat's row says Needs you.
  await hush.newTab(fixtures.url("/second"));
  s = await hush.waitFor("a tab with no chat", s => s.page?.title === "Second" && !s.answerCard.open);
  await hush.key("e", "cmd");
  s = await hush.waitFor("the empty panel on Second", s => s.answerCard.open && s.answerCard.empty != null && s.permission?.claude === true);
  s = await hush.chatList();
  expect(row(s)).toMatchObject({ name: "ask:1", mark: "needsYou", needsYou: true, spins: false });
  const origin = s.runs.find((r: any) => r.name === "ask:1").origin.tab;
  await hush.click(...center(row(s).frame));
  s = await hush.waitFor("the needs-you row brings the chat back", s => s.tabs.general.active === origin && s.answerCard.run === "ask:1"
    && s.answerCard.ask !== null);
  expect(s.permission).toBeNull();
  // With the panel closed the chat isn't in view, so the ask moves to the page's prompt.
  await hush.key("e", "cmd");
  s = await hush.waitFor("the ask in the prompt", s => !s.answerCard.open && s.permission?.claude === true);
  expect(s.answerCard.ask).toBeNull();
  expect(s.permission).toMatchObject({ title: asked.title, lines: asked.lines, buttons: asked.buttons });
  // The chat's row says it needs the user while the panel shows no chat of its own.
  await hush.key("e", "cmd");
  s = await hush.waitFor("the ask back in the chat", s => s.answerCard.open && s.answerCard.ask !== null);
  expect(s.permission).toBeNull();
  // The move back is no news, so the card fades in only once.
  expect(s.motion.filter((m: any) => m.view === "answerCard.ask")).toHaveLength(1);

  await hush.click(...center(s.answerCard.ask.deny));
  expect(await refused).toEqual({ text: "rejected: the user said no, so nothing changed", isError: true, images: [] });
  s = await hush.waitFor("the ask gone", s => s.answerCard.ask === null && s.answerCard.status === "Running");
  expect(s.permission).toBeNull();
  expect(s.notifications).toEqual([]);
  expect(s.answerCard.placeholder).toBe("Claude is working");
  expect(s.toolbar.ask.dot).toBeNull();
  expect(s.answerCard.scroll.frame).toEqual(scroll);
  expect(button(s, "personal")).toBeDefined();

  // With the panel closed the ask waits in the page's prompt, and its banner opens the chat that asked.
  await hush.key("e", "cmd");
  await hush.waitFor("the panel closed", s => !s.answerCard.open);
  const deleting = chat.tool("space_delete", { space: "Personal" });
  s = await hush.waitFor("the ask with the panel closed", s => s.permission?.claude === true);
  expect(s.answerCard.open).toBe(false);
  expect(s.notifications).toEqual([{ edit: true, title: "Claude wants your OK", subtitle: "Personal", body: asked.lines[0] }]);
  expect(await hush.call("debug.notification", { edit: true })).toEqual({ clicked: "edit" });
  s = await hush.waitFor("the chat opened by the banner", s => s.answerCard.open && s.answerCard.run === "ask:1" && s.answerCard.ask !== null);
  expect(s.permission).toBeNull();
  await hush.click(...center(s.answerCard.ask.allow));
  expect((await deleting).text).toBe("deleted the Space Personal");
  s = await hush.waitFor("Personal gone", s => button(s, "personal") === undefined);
  expect(s.answerCard.ask).toBeNull();
  expect(s.permission).toBeNull();

  // A stopped chat can't hear an answer, so its ask goes with it and nothing changes.
  const dropped = chat.tool("space_delete", { space: "Office" });
  s = await hush.waitFor("the third ask", s => s.answerCard.ask !== null && s.answerCard.send.stop);
  await hush.click(...center(s.answerCard.send.frame));
  s = await hush.waitFor("the chat stopped", s => s.answerCard.status === "Stopped" && s.answerCard.ask === null);
  expect(s.permission).toBeNull();
  expect(s.notifications).toEqual([]);
  expect((await dropped).text).toBe("not_answered: the user didn't answer in 120 s, so nothing changed");
  expect(button(s, "office")).toBeDefined();
  expect(await chat.close()).toBe(0);
  expect(chat.stderr).toBe("");

  const lines = readFileSync(join(hush.dir, "tasks", "edits.jsonl"), "utf8").trim().split("\n").slice(-3).map(line => JSON.parse(line));
  expect(lines.map(({ at, ...entry }) => entry)).toEqual([
    { event: "space_delete", space: "personal", items: 1, outcome: "rejected", run: "ask:1" },
    { event: "space_delete", space: "personal", items: 1, outcome: "done", run: "ask:1" },
    { event: "space_delete", space: "office", items: 1, outcome: "not_answered", run: "ask:1" },
  ]);
});
