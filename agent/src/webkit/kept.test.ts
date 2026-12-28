import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { HushLink } from "../link";
import { Tools } from "../tools";

const dirs: string[] = [];
const servers: { stop(closeActiveConnections?: boolean): void }[] = [];
afterEach(() => {
  for (const server of servers.splice(0)) server.stop(true);
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

// A stand-in Hush with one task page. `asked` holds the wk calls that code made by the text of its evaluate, or by their verb.
async function start() {
  const dir = mkdtempSync(join(tmpdir(), "hush-kept-"));
  dirs.push(dir);
  const path = join(dir, "control.sock");
  const asked: { what: string; script: unknown }[] = [];
  let push = (_: object) => {};
  const answers: Record<string, (args: any) => unknown> = {
    hello: () => ({ protocol: 2, version: "kept", cdp: null, pid: 1 }),
    "task.start": args => ({ task: args.name, space: args.space, resumed: false, paused: null }),
    "task.pages": () => ({ targetIDs: ["PA"] }),
    "wk.state": () => ({ url: "https://example.com/", loading: false }),
    "wk.fields": () => ({ values: [], filled: false }),
    "wk.js": args => (args.world === "page" ? 1 : args.body.includes("ariaSnapshot") ? { full: "", iframeRefs: [], iframeDepths: {} } : ""),
  };
  servers.push(Bun.listen<{ buffer: string }>({
    unix: path,
    socket: {
      open(socket) {
        socket.data = { buffer: "" };
        push = event => socket.write(JSON.stringify({ event: { task: "kept", page: "PA", ...event } }) + "\n");
      },
      data(socket, chunk) {
        socket.data.buffer += chunk.toString();
        let newline: number;
        while ((newline = socket.data.buffer.indexOf("\n")) >= 0) {
          const { id, verb, args } = JSON.parse(socket.data.buffer.slice(0, newline));
          socket.data.buffer = socket.data.buffer.slice(newline + 1);
          if (verb === "wk.js" && args.world === "page") asked.push({ what: args.body.match(/"(.*)"/)[1], script: args.script });
          if (verb === "wk.dialog") asked.push({ what: "dialog", script: args.script });
          socket.write(JSON.stringify({ id, ok: true, result: answers[verb]?.(args) ?? {} }) + "\n");
        }
      },
    },
  }));
  const tools = new Tools(new HushLink(path), { record: false });
  await tools.call("task_start", { name: "kept", space: "general", allow: ["*"] });
  return {
    asked, tools,
    push: (event: object) => push(event),
    execute: async (code: string, more: object = {}) => ((await tools.call("execute", { task: "kept", code, ...more })).content[0] as { text: string }).text,
  };
}

test("a page an earlier script kept belongs to the script that uses it, so it stops with that one", async () => {
  const { asked, tools, execute } = await start();
  for (const kept of ["page", "context.pages()[0]", "page.locator('p').page()"]) {
    await execute(`globalThis.kept = ${kept}`);
    asked.length = 0;
    expect(await execute(`for (;;) await kept.evaluate('"turn"')`, { timeout_ms: 200 })).toStartWith("timeout: ");
    const turns = asked.length;
    expect(turns).toBeGreaterThan(1);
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
  const run = execute(`await new Promise(done => { globalThis.release = done }); await page.evaluate('"mine"')`);
  push({ type: "dialog", kind: "alert", message: "Hi" });
  expect(await told(request)).toEqual([{ what: "dialog", script: undefined }, { what: "heard", script: undefined }]);
  await execute("release()");
  await run;
  expect(asked.at(-1)).toEqual({ what: "mine", script: true });
  await tools.close();
});
