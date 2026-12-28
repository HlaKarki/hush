import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ControlClient } from "./control";
import * as bun from "./edge/bun";

const dir = mkdtempSync(join(tmpdir(), "hush-edge-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

test("half an emoji goes out as U+FFFD, since Hush reads no line that holds one, and every other character goes out as it is", async () => {
  const path = join(dir, "emoji.sock");
  const lines: string[] = [];
  let rest = "";
  const server = Bun.listen({
    unix: path,
    socket: {
      data(socket, chunk) {
        const read = (rest + chunk.toString()).split("\n");
        rest = read.pop()!;
        for (const line of read) {
          lines.push(line);
          socket.write(JSON.stringify({ id: JSON.parse(line).id, ok: true, result: { protocol: 2 } }) + "\n");
        }
      },
    },
  });
  const client = await ControlClient.connect(path);
  await client.call("wk.eval", { "a\ud83d": "\ude00b", list: ["😀\ud83d", "\\ud83d", "\\\ud83d", "\u2028\u0007\"é"] });
  client.close();
  server.stop(true);
  expect(lines[1]).toBe(`{"id":2,"verb":"wk.eval","args":{"a\ufffd":"\ufffdb","list":["😀\ufffd","\\\\ud83d","\\\\\ufffd","\u2028\\u0007\\"é"]}}`);
});

test("bun's edge has the shape the rest of the agent is checked against", () => {
  const edge: typeof import("./edge/edge") = bun;
  expect(Object.values(edge)).not.toContain(undefined);
});
