import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { Call } from "../call";
import { HushLink } from "../link";
import { Logged } from "../logged";
import { Tools } from "../tools";

const dirs: string[] = [];
const servers: { stop(closeActiveConnections?: boolean): void }[] = [];
afterEach(() => {
  for (const server of servers.splice(0)) server.stop(true);
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

const heldWords = "another agent session holds task kept";

// A stand-in Hush with one page for each task. `asked` holds the wk calls of code that reached a page, by the text of the evaluate or by the verb.
// While `held` is true the user has task kept's page, and Hush refuses input and the calls that say a script asks.
async function start() {
  const dir = mkdtempSync(join(tmpdir(), "hush-kept-"));
  dirs.push(dir);
  const path = join(dir, "control.sock");
  const asked: { what: string; script: unknown }[] = [];
  // `busy` is a part of each body that Hush refuses because another session holds the task.
  const user = { held: false, gave: false, blind: false, deaf: false, busy: "", refused: 0 };
  let push = (_: object) => {}, hangUp = () => {}, endWaiting = () => {}, answerSlow = () => {}, stepEnded = false;
  const answers: Record<string, (args: any) => unknown> = {
    hello: () => ({ protocol: 2, version: "kept", cdp: null, pid: 1 }),
    "task.start": args => ({ task: args.name, space: args.space, resumed: false, paused: null }),
    "task.pages": args => ({ targetIDs: [args.name === "kept" ? "PA" : "PB"] }),
    "task.act": () => ({ handed_back: user.gave && !(user.gave = false) }),
    "wk.state": () => ({ url: "https://example.com/", loading: false }),
    "wk.fields": () => ({ values: asked.some(({ what }) => what === "types") ? ["hunter22"] : [], filled: false }),
    "task.handoff": () => ({ answer: "done" }),
    "task.lent": () => ({ space: "general", mode: "act", page: "PB" }),
    "task.approve": () => ({ answer: "approved" }),
    "task.list": () => [{ name: "kept", answered: "Pay" }],
    "wk.js": args => (args.world === "page" ? 1 : args.args?.track ? { mark: args.args.mark, full: `- button [ref=${args.args.mark}e1]`, iframeRefs: [], iframeDepths: {} } : args.body.includes('return !!el && inj.elementState(el, "visible")') ? true : ""),
  };
  servers.push(Bun.listen<{ buffer: string }>({
    unix: path,
    socket: {
      open(socket) {
        socket.data = { buffer: "" };
        push = event => socket.write(JSON.stringify({ event: { task: "kept", page: "PA", ...event } }) + "\n");
        hangUp = () => socket.end();
      },
      data(socket, chunk) {
        socket.data.buffer += chunk.toString();
        let newline: number;
        while ((newline = socket.data.buffer.indexOf("\n")) >= 0) {
          const { id, verb, args } = JSON.parse(socket.data.buffer.slice(0, newline));
          socket.data.buffer = socket.data.buffer.slice(newline + 1);
          if (user.held && args.name === "kept" && (args.script === true || verb === "wk.input")) {
            socket.write(JSON.stringify({ id, ok: false, error: { code: "paused", message: "the user has this page" } }) + "\n");
            continue;
          }
          if (verb === "wk.js" && args.args?.selector === "#slow") {
            answerSlow = () => socket.write(JSON.stringify({ id, ok: true, result: true }) + "\n");
            continue;
          }
          if (user.busy && verb === "wk.js" && args.body.includes(user.busy)) {
            user.refused++;
            socket.write(JSON.stringify({ id, ok: false, error: { code: "task_held", message: heldWords } }) + "\n");
            continue;
          }
          if (user.blind && verb === "wk.fields") {
            socket.write(JSON.stringify({ id, ok: false, error: { code: "js", message: "no fields" } }) + "\n");
            continue;
          }
          if (verb === "wk.js" && args.body.includes('"waits"')) {
            endWaiting = () => socket.write(JSON.stringify({ id, ok: false, error: { code: "cancelled", message: "the step ended before this call did" } }) + "\n");
            continue;
          }
          // Hush ends the call when the step goes, so its answer comes while the agent reads the fields for the last time.
          if (verb === "task.unwait") stepEnded = true;
          if (verb === "wk.fields" && stepEnded) endWaiting();
          if (verb === "wk.js" && args.world === "page") asked.push({ what: args.body.match(/"(.*)"/)[1], script: args.script });
          if (verb === "wk.dialog" || verb === "wk.input") asked.push({ what: args.text || "dialog", script: args.script });
          socket.write(JSON.stringify({ id, ok: true, result: answers[verb]?.(args) ?? {} }) + "\n");
        }
      },
    },
  }));
  const logged = new Logged(), written: string[] = [];
  let heard = () => {};
  const tools = new Tools(new HushLink(path), { record: false, logged, write: text => {
    heard();
    if (user.deaf) throw new Error("stderr is closed");
    written.push(text);
  } });
  await tools.call("task_start", { name: "kept", space: "general", allow: ["*"] });
  return {
    asked, tools, user, path, logged, written,
    hangUp: () => hangUp(),
    nextWrite: () => new Promise<void>(done => { heard = done; }),
    push: (event: object) => push(event),
    answerSlow: () => answerSlow(),
    execute: async (code: string, more: object = {}) =>
      ((await tools.call("execute", { task: "kept", code, ...more }, undefined, new Call())).content[0] as { text: string }).text,
  };
}

// Scripts share the test's globals, so a script hands this what ends it once it runs.
const running = () => new Promise<() => void>(resolve => { (globalThis as any).ready = resolve; });
const untilReleased = "await new Promise(done => ready(done));";

test("a page an earlier script kept belongs to the script that uses it, so it stops with that one", async () => {
  const { asked, tools, execute } = await start();
  for (const kept of ["page", "context.pages()[0]", "page.locator('p').page()"]) {
    await execute(`globalThis.kept = ${kept}`);
    asked.length = 0;
    expect(await execute(`for (;;) await kept.evaluate('"turn"')`, { timeout_ms: 30 })).toStartWith("timeout: ");
    const turns = asked.length;
    expect(turns).toBeGreaterThan(0);
    expect(asked.every(({ script }) => script === true)).toBe(true);
    await execute("return 1");
    expect(asked).toHaveLength(turns);
  }
  await tools.close();
});

test("code that takes a page a stopped script kept hears how to take it again, and the stopped script never reaches it", async () => {
  const { asked, tools, execute } = await start();
  await execute(`globalThis.kept = page; await new Promise(() => {})`, { timeout_ms: 1 });
  expect(await execute(`await kept.evaluate('"dead"')`)).toStartWith(`page_stopped: code that was stopped kept this page, so take it again with use("p1")`);
  expect(await execute(`return await use("p1").evaluate('"again"')`)).toStartWith("value: 1\n");
  expect(asked).toEqual([{ what: "again", script: true }]);
  await tools.close();
});

test("a page kept from before the user had it fails and says so, and use takes it again", async () => {
  const { asked, tools, user, execute } = await start();
  const ways: Record<string, () => Promise<unknown>> = {
    takeover: () => { user.gave = true; return execute("return 1"); },
    handoff: () => tools.call("handoff", { task: "kept", message: "Sign in" }),
    approval: () => tools.call("approve", { task: "kept", summary: "Pay", ref: "e1" }),
  };
  const said: Record<string, string[]> = {};
  for (const [way, had] of Object.entries(ways)) {
    await execute("globalThis.kept = { page, context }");
    await had();
    const heard = [];
    for (const code of [`return await kept.page.evaluate('"kept"')`, "return kept.context.pages().length", `return await use("p1").evaluate('"again"')`]) heard.push((await execute(code)).split("\n")[0]!);
    said[way] = heard;
  }
  const heard = [
    `page_stopped: the user had this page since the code that kept it ran, so take it again with use("p1")`,
    "page_stopped: the user had this task's pages since the code that kept this context ran, so use this script's own",
    "value: 1",
  ];
  expect(said).toEqual({ takeover: heard, handoff: heard, approval: heard });
  expect(asked.map(({ what }) => what)).toEqual(["again", "again", "again"]);
  await tools.close();
});

test("every method of a page a stopped script kept fails with page_stopped, time after time", async () => {
  const { asked, tools, execute } = await start();
  await execute(`globalThis.kept = { page, keyboard: page.keyboard, mouse: page.mouse, locator: page.locator("p"), frame: page.frameLocator("iframe"), context };
    await new Promise(() => {})`, { timeout_ms: 1 });
  const ready = running();
  const run = execute(`${untilReleased} return 1`);
  const release = await ready;
  await Promise.all(Object.entries((globalThis as any).kept as Record<string, any>).map(async ([what, held]) => {
    const names = ["keyboard", "mouse"].includes(what) ? Object.keys(held)
      : Object.entries(Object.getOwnPropertyDescriptors(Object.getPrototypeOf(held))).filter(([name, { value }]) => name !== "constructor" && typeof value === "function").map(([name]) => name);
    expect(names.length).toBeGreaterThan(2);
    const words = what === "context" ? "code that was stopped kept this context, so use this script's own" : `code that was stopped kept this page, so take it again with use("p1")`;
    for (const _ of ["once", "again"]) {
      const said = await Promise.all(names.map(async name => [name, await (async () => held[name]("a", "a"))().then(() => "nothing", error => error.message)]));
      expect(said).toEqual(names.map(name => [name, words]));
    }
  }));
  release();
  expect(await run).toStartWith("value: 1\n");
  expect(asked).toEqual([]);
  await tools.close();
});

test("a wait a stopped script left ends quietly while another script runs", async () => {
  const { tools, execute } = await start();
  await execute(`await page.waitForResponse("**/never", { timeout: 20 })`, { timeout_ms: 1 });
  expect(await execute(`return await use("p1").waitForResponse("**/never", { timeout: 20 }).catch(error => error.message)`)).toContain("Timeout 20ms exceeded");
  await tools.close();
});

test("a loop that catches every refusal still runs out of time", async () => {
  const { tools, user, execute } = await start();
  // The loop turns on after its stop, so it holds its page or it would take the one a later test keeps.
  const loop = (page: string) => execute(`const held = ${page}; for (;;) { try { await held.locator("p").click(); } catch {} }`, { timeout_ms: 30 });
  await execute(`globalThis.kept = page; await new Promise(() => {})`, { timeout_ms: 1 });
  expect(await loop("kept")).toStartWith("timeout: ");
  user.held = true;
  expect(await loop("page")).toStartWith("timeout: ");
  await tools.close();
});

test("a takeover stops what an ended script left running, for good and beside a later script, and its listener goes on", async () => {
  for (const seen of ["the takeover", "nothing until the hand back"]) {
    const { asked, tools, user, push, execute } = await start();
    await execute(`page.on("request", () => { page.evaluate('"heard"'); page.keyboard.insertText("typed").catch(() => {}); });
      globalThis.left = () => page.evaluate('"left"').then(() => "ran", error => error.message)`);
    const left = (globalThis as any).left as () => Promise<string>;
    expect(await left()).toBe("ran");
    asked.length = 0;

    user.held = true;
    if (seen === "the takeover") expect(await left()).toBe("the user has this page");
    push({ type: "request", id: "1", url: "https://example.com/a", method: "GET" });
    expect((await tools.call("snapshot", { task: "kept" })).isError).toBeUndefined();
    user.held = false;
    user.gave = true;
    expect(await execute("return 1")).toStartWith("handed_back: ");

    const ready = running();
    const run = execute(`${untilReleased} await page.evaluate('"next"')`);
    const release = await ready;
    expect(await left()).toStartWith("the user had this page since the code that kept it ran");
    push({ type: "request", id: "2", url: "https://example.com/a", method: "GET" });
    await tools.call("snapshot", { task: "kept" });
    release();
    await run;
    const listener = (what: string) => ({ what, script: undefined });
    expect(asked).toEqual([listener("heard"), listener("heard"), listener("typed"), { what: "next", script: true }]);
    await tools.close();
  }
});

test("another task's code on a page the user has is refused, as the page's own script is", async () => {
  const { asked, tools, user, execute } = await start();
  await tools.call("task_start", { name: "other", space: "general", allow: ["*"] });
  await execute("globalThis.kept = page");
  user.held = true;
  expect(await execute(`return await kept.evaluate('"read"')`, { task: "other" })).toStartWith("paused: the user has this page");
  expect(asked).toEqual([]);
  await tools.close();
});

test("what a script logs goes to stderr with the passwords hidden, also one typed after its line, and stdout holds the protocol alone", async () => {
  const code = `const said = "hunter22";
    for (const name of ["log", "info", "debug", "warn", "error", "trace", "dir", "dirxml", "group", "groupCollapsed", "count", "time", "timeEnd", "write"]) console[name](said);
    console.table([{ said }]); console.assert(false, said); console.profile?.(said);
    await page.evaluate('"types"'); return 1`;
  const task = { name: "logs", space: "general", allow: ["*"] };
  const steps = [{ tool: "task_start", args: task, refs: {}, from: null, to: null }, { tool: "execute", args: { task: "logs", code }, refs: {}, from: null, to: null }];
  const calls = steps.map(({ tool, args }, id) => JSON.stringify({ jsonrpc: "2.0", id, method: "tools/call", params: { name: tool, arguments: args } }));
  await Promise.all(["main.ts", "replay.ts"].map(async entry => {
    const { tools, path } = await start();
    const script = join(dirname(path), "script.json");
    await Bun.write(script, JSON.stringify({ steps }));
    const ran = Bun.spawn([process.execPath, join(import.meta.dir, "..", entry)], {
      stdin: "pipe", stdout: "pipe", stderr: "pipe", env: { ...process.env, HUSH_SOCKET: path, HUSH_SCRIPT: script, HUSH_RUN: undefined },
    });
    const out = ran.stdout.getReader(), lines: string[] = [];
    let rest = "";
    const answered = async (count: number) => {
      while (lines.length < count) {
        const { value, done } = await out.read();
        if (done) return;
        const parts = (rest + new TextDecoder().decode(value)).split("\n");
        rest = parts.pop()!;
        lines.push(...parts);
      }
    };
    if (entry === "main.ts") for (const [at, call] of calls.entries()) {
      ran.stdin.write(call + "\n");
      await answered(at + 1);
    }
    ran.stdin.end();
    await answered(Infinity);
    const said = await new Response(ran.stderr).text();
    expect(lines.map(line => typeof JSON.parse(line))).toEqual(lines.map(() => "object"));
    expect(lines.join("\n")).toContain("value: 1");
    expect(said.match(/\(hidden password\)/g)!.length).toBeGreaterThanOrEqual(13);
    expect(said).not.toContain("hunter22");
    await tools.close();
  }));
});

test("what a script logs is left out, with a line that says so, when the fields that would hide its passwords can't be read", async () => {
  const start1 = { name: "kept", space: "general", allow: ["*"] };
  const ways: Record<string, (hush: Awaited<ReturnType<typeof start>>) => { fail(): unknown; mend(): unknown }> = {
    "the read fails": ({ user }) => ({ fail() { user.blind = true; }, mend() { user.blind = false; } }),
    "a dialog holds the page": ({ push }) => {
      let close = () => {};
      return {
        fail() { push({ type: "dialog", kind: "alert", message: "Hi" }); return new Promise<void>(done => { close = done; }); },
        mend() { push({ type: "dialog_closed" }); close(); },
      };
    },
    "Hush is gone": ({ hangUp, tools }) => ({ fail: hangUp, mend: () => tools.call("task_start", start1) }),
  };
  const seen: Record<string, string[]> = {};
  for (const [way, over] of Object.entries(ways)) {
    const hush = await start(), { logged, written, tools, execute } = hush, { fail, mend } = over(hush);
    Object.assign(globalThis, { logged, fail });
    const wrote = hush.nextWrite();
    await execute(`await page.evaluate('"types"'); logged.add("typed hunter22"); logged.add("two"); await fail()`);
    await wrote;
    await mend();
    await execute(`logged.add("then hunter22")`);
    await tools.close();
    seen[way] = written;
  }
  const said = ["hush-agent: left out 2 logged lines, since the fields of task kept couldn't be read to hide its passwords", "then (hidden password)"];
  expect(seen).toEqual(Object.fromEntries(Object.keys(ways).map(way => [way, said])));
});

test("a write of logged lines that fails is over with, and the next lines go out", async () => {
  const { tools, user, logged, written, nextWrite, execute } = await start();
  Object.assign(globalThis, { logged });
  user.deaf = true;
  const tried = nextWrite();
  await execute(`logged.add("one")`);
  await tried;
  user.deaf = false;
  await execute(`logged.add("two")`);
  await tools.close();
  expect(written).toEqual(["two"]);
});

test("a dialog that a listener's wait hands to the script is the script's, so it stops with that one", async () => {
  const { asked, tools, push, execute } = await start();
  const ready = running();
  // An open dialog ends the step's call before its code, so the code itself says when it accepted.
  const accepted = new Promise(done => { (globalThis as any).accepted = done; });
  const run = execute(`page.on("request", () => { globalThis.handed = page.waitForEvent("dialog"); });
    ${untilReleased} accepted(await (await handed).accept())`);
  const release = await ready;
  push({ type: "request", id: "1", url: "https://example.com/a", method: "GET" });
  push({ type: "dialog", kind: "alert", message: "Hi" });
  await tools.call("snapshot", { task: "kept" });
  release();
  await Promise.all([run, accepted]);
  expect(asked).toEqual([{ what: "dialog", script: true }]);
  await tools.close();
});

test.each([
  ["call that is under way", `globalThis.keptPage = page; globalThis.kept = page.locator("#slow").press("a"); ready()`,
    // Each title takes as long as a refusal, so the call fails before anything awaits it.
    "for (let n = 0; n < 2; n++) await keptPage.title().catch(() => {}); await kept", undefined],
  ["dialog that a wait handed over", `const dialog = page.waitForEvent("dialog"); ready(); globalThis.kept = await dialog; await kept.accept()`, "await kept.accept()", "dialog"],
])("a kept %s fails at once after the user had its page, and nothing more of it reaches the page", async (_, keep, use, type) => {
  const { asked, tools, user, push, execute, answerSlow } = await start();
  const waits = running(), kept = execute(keep);
  await waits;
  if (type) push({ type, kind: "alert", message: "Hi" });
  await kept;
  asked.length = 0;
  user.gave = true;
  expect(await execute("return 1")).toStartWith("handed_back: ");

  const ready = running();
  const run = execute(`${untilReleased} ${use}`, { timeout_ms: 300 });
  const release = await ready;
  answerSlow();
  release();
  expect(await run).toStartWith(`page_stopped: the user had this page since the code that kept it ran, so take it again with use("p1")`);
  expect(asked).toEqual([]);
  await tools.close();
});

test("a lent tab's step says how many calls were still running when its code ended, and nothing when none was or it was stopped", async () => {
  const { tools, execute } = await start();
  const left = async (code: string, more: object = { task: "lent-1" }) => (await execute(code, more)).match(/^  \d+ calls? .*/m)?.[0];
  const one = "  1 call was still running when the code ended. Nothing more is sent to the page for it, but what the page already got can still finish";
  const two = "  2 calls were still running when the code ended. Nothing more is sent to the page for them, but what the page already got can still finish";
  expect(await execute(`page.locator("#o").click(); return "sent"`, { task: "lent-1" })).toStartWith("value: sent\n");
  expect(await left(`page.locator("#o").click(); return "sent"`)).toBe(one);
  expect(await left(`await Promise.all([page.locator("#o").click(), Promise.reject(new Error("no"))])`)).toBe(one);
  expect(await left(`page.mouse.move(1, 1); page.frameLocator("iframe").locator("p").innerText(); return 1`)).toBe(two);
  expect(await left(`page.keyboard.press("a"); throw new Error("no")`)).toBe(one);
  expect(await left(`(await page.locator("a").all()).concat(page.locator("b")).at(-1).page().waitForTimeout(9000)`)).toBe(one);
  expect(await left(`await page.locator("#o").count(); await page.evaluate('"mine"'); return 1`)).toBeUndefined();
  expect(await left(`await page.evaluate('"mine"').catch(() => {}); await page.waitForTimeout(9000)`, { task: "lent-1", timeout_ms: 5 })).toBeUndefined();
  expect(await left(`page.waitForTimeout(50); return 1`, {})).toBeUndefined();
  await tools.close();
});

test("a call that ends with its step on a lent tab leaves no field unread", async () => {
  const { tools, execute } = await start();
  expect(await execute(`void page.evaluate('"waits"').catch(() => {}); await page.evaluate('"mine"'); return 1`, { task: "lent-1" })).toStartWith("value: 1\n");
  expect([...(tools as any).secrets.unread].map(({ name }) => name)).toEqual([]);
  await tools.close();
});

test.each([
  ["snapshot", "its first call", "return"],
  ["approve", "its first call", "return"],
  ["approve", "its mark", "data-hush-stage"],
])("%s on a page another session holds from %s on asks once and answers Hush's own words", async (tool, _, busy) => {
  const { tools, user } = await start();
  const call = async (name: string, args = {}) => ((await tools.call(name, { task: "kept", ...args })).content[0] as { text: string }).text;
  const ref = /ref=(\w+)/.exec(await call("snapshot"))![1];
  user.busy = busy;
  expect(await call(tool, tool === "approve" ? { summary: "Send", ref } : {})).toBe(`task_held: ${heldWords}`);
  expect(user.refused).toBe(1);
  await tools.close();
});

test("what code leaves running on a lent tab ends with its step, a page it kept too", async () => {
  const { asked, tools, push, execute } = await start();
  const lent = { task: "lent-1" };
  const ways = {
    listener: `page.on("request", () => page.evaluate('"left"'))`,
    timer: `setTimeout(() => page.evaluate('"left"').catch(() => {}), 0)`,
    promise: `void page.waitForTimeout(0).then(() => page.evaluate('"left"')).catch(() => {})`,
  };
  const reached: Record<string, string[]> = {};
  for (const [way, code] of Object.entries(ways)) {
    asked.length = 0;
    await execute(`${code}; globalThis.kept = page`, lent);
    push({ task: "lent-1", page: "PB", type: "request", id: "1", url: "https://example.com/a", method: "GET" });
    await execute(`await page.evaluate('"mine"')`, lent);
    reached[way] = asked.map(({ what }) => what);
  }
  expect(reached).toEqual({ listener: ["mine"], timer: ["mine"], promise: ["mine"] });
  expect(await execute(`await kept.evaluate('"kept"')`, lent)).toStartWith(`page_stopped: a lent tab's page works in one step only, so take it again with use("p1")`);
  expect(await execute(`return await use("p1").evaluate('"again"')`, lent)).toStartWith("value: 1\n");
  await tools.close();
});

test("a listener asks as itself, both beside a running script and after its own ended", async () => {
  const { asked, tools, push, execute } = await start();
  await execute(`page.on("dialog", dialog => dialog.accept()); page.on("request", () => page.evaluate('"heard"'))`);
  const told = async (event: object) => {
    const before = asked.length;
    push(event);
    await execute("return 1");
    return asked.slice(before);
  };
  const request = { type: "request", id: "1", url: "https://example.com/a", method: "GET" };
  expect(await told(request)).toEqual([{ what: "heard", script: undefined }]);
  const ready = running();
  const run = execute(`${untilReleased} await page.evaluate('"mine"')`);
  const release = await ready;
  push({ type: "dialog", kind: "alert", message: "Hi" });
  expect(await told(request)).toEqual([{ what: "dialog", script: undefined }, { what: "heard", script: undefined }]);
  release();
  await run;
  expect(asked.at(-1)).toEqual({ what: "mine", script: true });
  await tools.close();
});
