import { afterAll, expect, jest, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ControlClient, type ControlError } from "./control";
import { HushLink } from "./link";
import { Tools } from "./tools";

const dir = mkdtempSync(join(tmpdir(), "hush-link-"));
const servers = new Map<string, { stop(closeActiveConnections?: boolean): void }>();
afterAll(() => {
  for (const server of servers.values()) server.stop(true);
  rmSync(dir, { recursive: true, force: true });
});

// A stand-in Hush that answers hello the way the real one does and the verbs a WebKit task start sends.
// A test can drop its connections while it keeps listening, name a verb it leaves unanswered, or write a request's answer itself.
type Request = { id: number; verb: string; args: any };
type Fake = { calls: string[]; mute?: string; say?: (request: Request) => string | undefined; drop(): void };
const fakes = new Map<string, Fake>();
function fakeHush(name: string): string {
  const path = join(dir, `${name}.sock`);
  const open = new Set<{ end(): void }>();
  const fake: Fake = { calls: [], drop: () => { for (const socket of open) socket.end(); } };
  fakes.set(path, fake);
  const answers: Record<string, (args: any) => unknown> = {
    hello: () => ({ protocol: 2, version: name, cdp: null, pid: 1 }),
    "wk.prepare": () => ({}),
    "task.start": args => ({ task: args.name, space: args.space, resumed: fake.calls.filter(verb => verb === "task.start").length > 1, paused: null }),
    "task.pages": () => ({ targetIDs: [] }),
  };
  servers.set(path, Bun.listen<{ buffer: string }>({
    unix: path,
    socket: {
      open(socket) {
        socket.data = { buffer: "" };
        open.add(socket);
      },
      close(socket) {
        open.delete(socket);
      },
      data(socket, chunk) {
        socket.data.buffer += chunk.toString();
        let newline: number;
        while ((newline = socket.data.buffer.indexOf("\n")) >= 0) {
          const { id, verb, args } = JSON.parse(socket.data.buffer.slice(0, newline));
          socket.data.buffer = socket.data.buffer.slice(newline + 1);
          if (verb !== "hello") fake.calls.push(verb);
          if (verb === fake.mute) continue;
          const said = verb === "hello" ? undefined : fake.say?.({ id, verb, args });
          if (said !== undefined) {
            socket.write(said);
            continue;
          }
          socket.write(JSON.stringify({ id, ok: true, result: answers[verb]?.(args) ?? {} }) + "\n");
        }
      },
    },
  }));
  return path;
}

async function lose(link: HushLink, cut: () => void) {
  const lost = new Promise<void>(resolve => link.onLost(resolve));
  cut();
  await lost;
}

test("after a loss, the link connects again to the same app once it answers", async () => {
  const path = fakeHush("again");
  const link = new HushLink(path);
  expect((await link.control()).path).toBe(path);
  await lose(link, () => fakes.get(path)!.drop());
  expect((await link.control()).path).toBe(path);
  await link.close();
});

test("with nobody listening, the link says no Hush is running and tries again on the next call", async () => {
  const nobody = join(dir, "nobody.sock");
  const link = new HushLink(nobody);
  await expect(link.control()).rejects.toMatchObject({ code: "hush_not_running" });
  await expect(link.control()).rejects.toThrow(`no Hush is listening at ${nobody}, so open Hush first`);
});

test("a task_start on a task the lost connection held reaches Hush again, though starting drops the gone session first", async () => {
  const path = fakeHush("resume");
  const link = new HushLink(path);
  const tools = new Tools(link, { record: false });
  const first = await tools.call("task_start", { name: "pay", space: "general", allow: ["127.0.0.1"] });
  expect(JSON.stringify(first.content[0])).toContain("task pay in general, started\\n");
  await lose(link, () => fakes.get(path)!.drop());
  const again = await tools.call("task_start", { name: "pay", space: "general", allow: ["127.0.0.1"] });
  expect(JSON.stringify(again.content[0])).toContain("task pay in general, resumed\\n");
  expect(fakes.get(path)!.calls.filter(verb => verb === "task.start").length).toBe(2);
  await tools.close();
});

test("a task_start waits a minute for a Space's profile to open, then says to call it again", async () => {
  const path = fakeHush("slow");
  const fake = fakes.get(path)!;
  fake.mute = "task.start";
  const tools = new Tools(new HushLink(path), { record: false });
  const turn = () => new Promise(done => setImmediate(done));
  jest.useFakeTimers();
  try {
    let said: string | undefined;
    const started = tools.call("task_start", { name: "pay", space: "work", allow: ["127.0.0.1"] }).then(result => { said = JSON.stringify(result.content[0]); });
    while (!fake.calls.includes("task.start")) await turn();
    jest.advanceTimersByTime(59_000);
    await turn();
    expect(said).toBeUndefined();
    jest.advanceTimersByTime(1_000);
    await started;
    expect(said).toContain("still_opening: Hush hasn't opened the work Space's profile in 60 s");
    expect(said).toContain("call task_start again with the same name");
  } finally {
    jest.useRealTimers();
    await tools.close();
  }
});

const good = (id: number, result: unknown) => JSON.stringify({ id, ok: true, result }) + "\n";
// Long enough for a loaded Mac, and under the 5 s Bun gives a test so a call nobody answers still fails with its own error.
const patience = 4000;
const unreadable = {
  "an empty line": () => "",
  "a cut line": (id: number) => `{"id":${id},"ok":true,"resu`,
  "a number": () => "7",
  "null": () => "null",
  "an array": () => "[]",
  "an id that is text": (id: number) => `{"id":"${id}","ok":true,"result":1}`,
  "no answer beside the id": (id: number) => `{"id":${id}}`,
  "a failure with no code": (id: number) => `{"id":${id},"ok":false,"error":null}`,
  "an empty object": () => "{}",
  "an answer with no id": () => `{"ok":true,"result":1}`,
  "a failure with no id": () => `{"ok":false,"error":{"code":"bad_request","message":"expected"}}`,
  "an answer whose id is null": () => `{"id":null,"ok":true,"result":1}`,
  "a null id and no answer": () => `{"id":null}`,
  "an event that is a number": () => `{"event":5}`,
  "an event that is a list": () => `{"event":[]}`,
};

test.each(Object.entries(unreadable))("a reply the client can't read (%s) fails its call at once, and the next call gets its answer", async (name, line) => {
  const path = fakeHush(`bad ${name}`);
  fakes.get(path)!.say = ({ id, verb }) => verb === "lost" ? line(id) + "\n" : undefined;
  const control = await ControlClient.connect(path);
  try {
    const failed: ControlError = await control.call("lost", {}, patience).catch(error => error);
    expect(failed).toMatchObject({ code: "unreadable_reply" });
    expect(failed.reason).toContain("Hush sent a reply the agent could not read");
    expect(await control.call("next", {}, patience)).toEqual({});
  } finally {
    control.close();
  }
});

test("an unreadable reply fails every call still waiting, after the answers that came with it, and a reply cut in two chunks still arrives", async () => {
  const path = fakeHush("several");
  const ids: Record<string, number> = {};
  fakes.get(path)!.say = ({ id, verb }) => {
    ids[verb] = id;
    if (verb === "lost") return "\n" + good(ids.answered!, "here") + `{"event":{"type":"half"}}\n{"id":${id + 1},"ok":true,`;
    if (verb === "later") return `"result":"whole"}\n`;
    return "";
  };
  const control = await ControlClient.connect(path);
  try {
    const later = new Promise(resolve => control.onEvent(() => resolve(control.call("later", {}, patience))));
    const calls = await Promise.allSettled(["answered", "waiting", "lost"].map(verb => control.call(verb, {}, patience)));
    expect(calls[0]).toEqual({ status: "fulfilled", value: "here" });
    for (const call of calls.slice(1)) expect(call).toMatchObject({ status: "rejected", reason: { code: "unreadable_reply" } });
    expect(await later).toBe("whole");
  } finally {
    control.close();
  }
});

test("a failure that names no call fails every call sent before it with Hush's words, and says it may have run", async () => {
  const path = fakeHush("nameless");
  fakes.get(path)!.say = ({ verb }) => {
    if (verb === "waiting") return "";
    return verb === "lost" ? `{"id":null,"ok":false,"error":{"code":"too_large","message":"a request line passed 1 MB"}}\n` : undefined;
  };
  const control = await ControlClient.connect(path);
  try {
    const calls = await Promise.allSettled(["waiting", "lost"].map(verb => control.call(verb, {}, patience)));
    for (const call of calls) expect(call).toMatchObject({ status: "rejected", reason: { code: "unreadable_reply", reason: expect.stringContaining("(too_large: a request line passed 1 MB), so what was asked may have run") } });
    expect(await control.call("next", {}, patience)).toEqual({});
  } finally {
    control.close();
  }
});

test("an event listener that throws is reported, and the lines after its event are still read", async () => {
  const path = fakeHush("thrower");
  fakes.get(path)!.say = ({ id, verb }) => {
    if (verb === "waiting") return "";
    return verb === "asked" ? `\n{"event":{"type":"nav"}}\n${good(id, "here")}` : undefined;
  };
  // Bun fails a test on any uncaught error, so the client runs in a process of its own.
  const client = join(dir, "thrower.ts");
  await Bun.write(client, `
    import { ControlClient } from ${JSON.stringify(join(import.meta.dir, "control.ts"))};
    process.on("uncaughtException", error => console.log("uncaught " + error.message));
    const control = await ControlClient.connect(${JSON.stringify(path)});
    control.onEvent(() => { throw new Error("the listener broke"); });
    control.onEvent(event => console.log("heard " + event.type));
    const said = ["waiting", "asked"].map(verb => control.call(verb, {}, ${patience}).then(value => value, error => error.code));
    console.log((await Promise.all(said)).join(" "));
    control.close();
  `);
  const ran = Bun.spawn([process.execPath, client], { stdout: "pipe" });
  expect((await new Response(ran.stdout).text()).trim().split("\n")).toEqual(["heard nav", "uncaught the listener broke", "unreadable_reply here"]);
});

test("a line with an id fails only the call it names when the rest of it can't be read", async () => {
  const path = fakeHush("named");
  let waiting = 0;
  fakes.get(path)!.say = ({ id, verb }) => {
    if (verb === "waiting") {
      waiting = id;
      return "";
    }
    if (verb === "lost") return `{"id":${id},"ok":"yes"}\n`;
    return good(waiting, "here") + good(id, "done");
  };
  const control = await ControlClient.connect(path);
  try {
    const kept = control.call("waiting", {}, patience);
    kept.catch(() => {});
    await expect(control.call("lost", {}, patience)).rejects.toMatchObject({ code: "unreadable_reply" });
    expect(await control.call("end", {}, patience)).toBe("done");
    expect(await kept).toBe("here");
  } finally {
    control.close();
  }
});

// Runs code against a stand-in page and answers what Claude gets.
async function execute(name: string, code: string, say: (request: Request) => string | undefined): Promise<string> {
  const path = fakeHush(name);
  fakes.get(path)!.say = request => {
    if (request.verb === "task.pages") return good(request.id, { targetIDs: ["t1"] });
    if (request.verb === "wk.fields") return good(request.id, { values: [], filled: false });
    return say(request);
  };
  const tools = new Tools(new HushLink(path), { record: false });
  try {
    await tools.call("task_start", { name: "step", space: "general", allow: ["127.0.0.1"] });
    return ((await tools.call("execute", { task: "step", code })).content[0] as { text: string }).text;
  } finally {
    await tools.close();
  }
}

test("a mouse button whose press got an unreadable reply counts as down", async () => {
  const said = await execute("press", "await page.mouse.down()", ({ verb }) => verb === "wk.input" ? "\n" : undefined);
  expect(said).toStartWith("code_failed: unreadable_reply: Hush sent a reply the agent could not read");
  expect(said).toContain("still has the left mouse button down");
});

// What a page's snapshot call answers, with the mark the driver offered.
const shown = (id: number, mark: string, full: string) => good(id, { mark, full, iframeDepths: Object.fromEntries([...full.matchAll(/iframe \[ref=(\w+)\]/g)].map(found => [found[1]!, 0])) });

// One task asks the user while another task on the same connection gets a line nobody can read. Gives the ask's result, its call and what Hush heard after it.
async function askThenLose(name: string, tool: "handoff" | "approve", listed: { approval?: string } = {}) {
  const path = fakeHush(name);
  const heard: Request[] = [];
  let ask: Request | undefined, landed = () => {}, ref = "";
  const asked = new Promise<void>(resolve => { landed = resolve; });
  fakes.get(path)!.say = request => {
    const { id, verb, args } = request;
    if (ask) heard.push(request);
    if (verb === "task.pages") return good(id, { targetIDs: [args.name] });
    if (verb === "wk.fields") return good(id, { values: [], filled: false });
    if (verb === "wk.stage") return good(id, { armed: true });
    if (verb === "task.list") return good(id, [{ name: "pay", ...(ask ? listed : {}) }]);
    if (verb === "wk.input") return "\n";
    if (args.args?.track) return shown(id, args.args.mark, `- button "Pay" [ref=${ref = `${args.args.mark}e1`}]`);
    if (verb !== `task.${tool}`) return undefined;
    ask = request;
    landed();
    return "";
  };
  const tools = new Tools(new HushLink(path), { record: false });
  const text = async (call: ReturnType<Tools["call"]>) => ((await call).content[0] as { text: string }).text;
  try {
    for (const task of ["pay", "other"]) await tools.call("task_start", { name: task, space: "general", allow: ["127.0.0.1"] });
    await tools.call("snapshot", { task: "pay" });
    const said = text(tools.call(tool, { task: "pay", ...(tool === "approve" ? { summary: "Pay", ref } : { message: "Sign in" }) }));
    await Promise.race([asked, said.then(early => { throw new Error(`the ask ended before it reached Hush: ${early}`); })]);
    await tools.call("execute", { task: "other", code: "await page.mouse.down()" });
    const result = await said;
    // Hush reads its requests in order, so an answer to this one means it heard everything before it.
    await tools.call("events", { task: "pay" });
    return { said: result, call: ask!.args.call as string, heard };
  } finally {
    await tools.close();
  }
}

test.each(["handoff", "approve"] as const)("a waiting %s that an unreadable line ends tells Hush its call stopped waiting", async tool => {
  const { said, call, heard } = await askThenLose(`lost ${tool}`, tool, { approval: "Pay" });
  expect(said).toStartWith("unreadable_reply: ");
  expect(heard.filter(({ verb, args }) => verb === "task.unwait" && args.call === call).length).toBe(1);
});

test("an approve that ends without an answer keeps its outline while Hush still asks, and takes it off once Hush doesn't", async () => {
  const offs = ({ heard }: { heard: Request[] }) => heard.filter(({ verb, args }) => verb === "wk.stage" && args.off).length;
  expect(offs(await askThenLose("still asks", "approve", { approval: "Pay" }))).toBe(0);
  expect(offs(await askThenLose("newer ask", "approve", { approval: "Pay twice" }))).toBe(0);
  expect(offs(await askThenLose("asks nothing", "approve"))).toBe(1);
});

async function read(name: string, answers: Record<string, unknown>[], selector = "main", from = "page") {
  let asked = 0;
  const said = await execute(name, `page.setDefaultTimeout(${patience}); return await ${from}.locator("${selector}").textContent()`, ({ id, verb, args }) => {
    if (verb === "wk.frames") return good(id, [{ name: args.names[0], url: "http://127.0.0.1/" }]);
    if (verb !== "wk.js" || args.args?.selector !== selector) return undefined;
    const answer = answers[Math.min(asked++, answers.length - 1)]!;
    return "code" in answer ? JSON.stringify({ id, ok: false, error: answer }) + "\n" : good(id, answer.value ?? answer);
  });
  return { said, asked };
}

test.each(["too_large", "too_deep", "bad_reply", "no_page", "a_code_from_a_newer_hush"])("a locator fails at once on %s, with Hush's words", async code => {
  const { said, asked } = await read(code, [{ code, message: "return less" }]);
  expect(said).toStartWith(`code_failed: locator.textContent: ${code}: return less`);
  expect(asked).toBe(1);
});

test("a locator asks again while its element is missing, its document goes or its page is busy", async () => {
  const { said, asked } = await read("not ready", [
    { wait: "no element matches" },
    { code: "js", message: "the frame went with its page, which loaded another document" },
    { code: "timeout", message: "the page took over 10 s to take hush-agent's script" },
    { value: "ready" },
  ]);
  expect(said).toStartWith("value: ready\n");
  expect(asked).toBe(4);
});

const noFrame = { code: "no_frame", message: "no frame f1 on t1" };

test("a locator in a frameLocator asks again after its frame went, since each try looks the frame up", async () => {
  const { said, asked } = await read("frame back", [noFrame, { value: "ready" }], "main", `page.frameLocator("iframe")`);
  expect(said).toStartWith("value: ready\n");
  expect(asked).toBe(2);
});

// WebKit's words for a call in a frame that left. Hush says no_frame when it forgot the frame's name.
const noDocument = { code: "js", message: "JavaScript execution targeted an invalid frame" };
const strictly = { code: "js", message: "Error: strict mode violation" };

async function readInFrame(name: string, answers: Record<string, unknown>[]) {
  const asked: (string | undefined)[] = [], marks: Record<string, string> = {};
  let ref = "", framed = "";
  const said = await execute(name, `page.setDefaultTimeout(${patience}); return await ref((await snapshot()).match(/button \\[ref=(\\w+)/)[1]).textContent()`, ({ id, verb, args }) => {
    if (verb === "wk.frames") return good(id, [{ name: args.names[0], url: "http://127.0.0.1/" }]);
    // A document keeps the first mark it was offered.
    const mark = args.args?.track && (marks[args.frame ?? "main"] ??= args.args.mark);
    if (mark && args.frame) framed = args.frame;
    if (mark) return shown(id, mark, `- ${args.frame ? "button" : "iframe"} [ref=${ref = `${mark}e3`}]`);
    if (!args.args?.selector) return undefined;
    asked.push(args.frame);
    const answer = answers[Math.min(asked.length, answers.length) - 1]!;
    return "code" in answer ? JSON.stringify({ id, ok: false, error: answer }) + "\n" : good(id, answer.value ?? answer);
  });
  return { said, asked, ref, framed };
}

test.each([["Hush forgot", noFrame], ["left the page", noDocument]] as const)("a ref goes to the frame whose snapshot gave it, and fails at once when Hush says that frame %s", async (what, error) => {
  const { said, asked, ref, framed } = await readInFrame(what, [error]);
  expect(said).toStartWith(`code_failed: locator.textContent: the ref ${ref} isn't from a current snapshot of this page, so take a new snapshot`);
  expect(asked).toEqual([framed, framed]);
});

test("a ref in a frame that is still there fails with the page's own words", async () => {
  const { said, asked, framed } = await readInFrame("still there", [strictly, { value: null }]);
  expect(said).toStartWith("code_failed: locator.textContent: Error: strict mode violation");
  expect(asked).toEqual([framed, framed]);
});

test.each(["e12", "f1e3", "k7q2e12"])("the ref %s that no snapshot of this page gave fails before Hush is asked", async ref => {
  const { said, asked } = await read(`stray ${ref}`, [{ value: "read" }], `aria-ref=${ref}`);
  expect(said).toStartWith(`code_failed: locator.textContent: the ref ${ref} isn't from a current snapshot of this page, so take a new snapshot`);
  expect(asked).toBe(0);
});

test("a locator fails at once on what this WebKit can't do", async () => {
  const { said, asked } = await read("missing", [{ code: "not_on_webkit", message: "this WebKit lacks it" }]);
  expect(said).toStartWith("not_on_webkit: this WebKit lacks it");
  expect(asked).toBe(1);
});

test("the tasks folder sits beside the socket HUSH_SOCKET names, or else beside the default one", () => {
  expect(new HushLink(undefined, join(dir, "only.sock")).tasksRoot).toBe(join(dir, "tasks"));
  expect(new HushLink("/Users/x/Library/Application Support/Hush WebKit/control.sock").tasksRoot)
    .toBe("/Users/x/Library/Application Support/Hush WebKit/tasks");
});
