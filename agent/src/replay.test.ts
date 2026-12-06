import { expect, test } from "bun:test";
import type { HushLink } from "./link";
import { replay } from "./replay";
import type { Script } from "./script";
import type { Tools, ToolResult } from "./tools";

const text = (line: string): ToolResult => ({ content: [{ type: "text", text: line }] });

// The site still remembers the sign-in, so the page sits past the handoff's page and the user is never asked.
test("a handoff the page already sits past ends its call with a result, so Hush never shows it waiting on the user", async () => {
  const script: Script = { id: "s", title: "t", space: "general", created: "2026-11-23T00:00:00Z", steps: [
    { tool: "task_start", args: { name: "mail", space: "general" }, refs: {}, from: null, to: null },
    { tool: "handoff", args: { task: "mail", message: "Sign in." }, refs: {}, from: "https://mail.example/login", to: "https://mail.example/inbox" },
  ] };
  const called: string[] = [];
  const tools = {
    call: async (name: string) => { called.push(name); return text(`${name}: fine`); },
    where: () => "https://mail.example/inbox",
    frame: async () => null,
  } as unknown as Tools;
  const link = { call: async (verb: string) => verb === "task.list" ? [] : null } as unknown as HushLink;
  const lines: any[] = [];
  await replay(script, tools, link, "ask:3", async line => { lines.push(line); });

  expect(called).toEqual(["task_start"]);
  const asked = lines.find(line => line.message.content[0].name === "mcp__hush__handoff");
  const answered = lines.filter(line => line.type === "user").map(line => line.message.content[0]);
  expect(answered.at(-1)).toEqual({ tool_use_id: asked.message.content[0].id, type: "tool_result", is_error: false,
    content: [{ type: "text", text: "skipped: mail.example/inbox is already past this step, so the user wasn't asked" }] });
});
