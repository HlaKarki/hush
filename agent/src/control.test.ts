import { afterAll, expect, jest, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { HushLink } from "./link";
import { Tools } from "./tools";

const dir = mkdtempSync(join(tmpdir(), "hush-link-"));
const servers = new Map<string, { stop(closeActiveConnections?: boolean): void }>();
afterAll(() => {
  for (const server of servers.values()) server.stop(true);
  rmSync(dir, { recursive: true, force: true });
});

// A stand-in Hush that answers hello the way the real one does and the verbs a WebKit task start sends.
// A test can drop its connections while it keeps listening, or name a verb it leaves unanswered.
type Fake = { calls: string[]; mute?: string; drop(): void };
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

test("the tasks folder sits beside the socket HUSH_SOCKET names, or else beside the default one", () => {
  expect(new HushLink(undefined, join(dir, "only.sock")).tasksRoot).toBe(join(dir, "tasks"));
  expect(new HushLink("/Users/x/Library/Application Support/Hush WebKit/control.sock").tasksRoot)
    .toBe("/Users/x/Library/Application Support/Hush WebKit/tasks");
});
