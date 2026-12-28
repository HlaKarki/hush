import { expect, test } from "bun:test";
import { Server } from "./serve";
import type { Tools } from "./tools";

// A server over one tool, with the messages it printed.
function served(call: () => Promise<unknown>, print = (_message: any) => {}) {
  const printed: any[] = [];
  const server = new Server({ call, close: async () => {} } as unknown as Tools, message => {
    print(message);
    printed.push(message);
  });
  const ask = (message: object) => server.line(JSON.stringify({ jsonrpc: "2.0", ...message }));
  return { printed, ask, line: (text: string) => server.line(text) };
}

test("a call the client cancelled gets no answer, even when its tool finishes", async () => {
  const done = Promise.withResolvers<unknown>();
  const { printed, ask } = served(() => done.promise);
  ask({ id: 1, method: "tools/call", params: { name: "spaces_list" } });
  ask({ method: "notifications/cancelled", params: { requestId: 1 } });
  done.resolve({ content: [] });
  await done.promise;
  ask({ id: 2, method: "ping" });
  await Promise.resolve();
  expect(printed).toEqual([{ jsonrpc: "2.0", id: 2, result: {} }]);
});

test("an answer that can't go out is answered with the reason, so the client never waits on it", async () => {
  const { printed, ask } = served(async () => ({ content: [] }), message => {
    if (message.result) throw new Error("the answer is too long");
  });
  ask({ id: 1, method: "tools/call", params: { name: "spaces_list" } });
  await Promise.resolve();
  await Promise.resolve();
  expect(printed).toEqual([{ jsonrpc: "2.0", id: 1, error: { code: -32603, message: "the answer is too long" } }]);
});

test("a line that isn't JSON and a method nobody has each get their error", () => {
  const { printed, ask, line } = served(async () => ({}));
  line("{");
  line("  ");
  ask({ id: 3, method: "resources/list" });
  expect(printed.map(({ id, error }) => [id, error.code])).toEqual([[null, -32700], [3, -32601]]);
});
