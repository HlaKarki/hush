import { expect, test } from "bun:test";
import type { HushLink } from "./link";
import { replay } from "./replay";
import type { Script } from "./script";
import type { Tools, ToolResult } from "./tools";

const text = (line: string): ToolResult => ({ content: [{ type: "text", text: line }] });

test("a step saved with an argument its tool lacks or a value of the wrong type runs without it, in a leftover task's restart too", async () => {
  const script: Script = { id: "s", title: "t", space: "general", created: "2026-11-23T00:00:00Z", steps: [
    { tool: "task_start", args: { name: "mail", space: "general", allow: ["*"], take: "false", note: "x" }, refs: {}, from: null, to: null },
    { tool: "execute", args: { task: "mail", code: "return 1", description: "Read the title", timeout_ms: "60000", page: "p1" }, refs: {}, from: null, to: null },
  ] };
  const called: [string, object][] = [];
  const tools = {
    call: async (name: string, args: object) => { called.push([name, args]); return text(`${name}: fine`); },
    where: () => null,
    frame: async () => null,
  } as unknown as Tools;
  const task = "mail-replay3";
  const link = { call: async (verb: string) => verb === "task.list" ? [{ name: task, state: "running" }] : null } as unknown as HushLink;
  await replay(script, tools, link, "ask:3", async () => {});

  const start = { name: task, space: "general", allow: ["*"] };
  expect(called).toEqual([["task_start", { ...start, take: true }], ["task_end", { task }], ["task_start", start], ["snapshot", { task }],
    ["execute", { task, code: "return 1" }]]);
});

test("a task_start's url loads once in a replay, never for the leftover task it ends, and a load that lands elsewhere stops it", async () => {
  const url = "https://mail.example/inbox";
  const script: Script = { id: "s", title: "t", space: "general", created: "2026-11-23T00:00:00Z", steps: [
    { tool: "task_start", args: { name: "mail", space: "general", allow: ["*"], url }, refs: {}, from: null, to: url },
  ] };
  const task = "mail-replay3";
  const link = { call: async (verb: string) => verb === "task.list" ? [{ name: task, state: "running" }] : null } as unknown as HushLink;
  const run = async (here: string) => {
    const loads: unknown[] = [];
    const tools = {
      call: async (name: string, args: { url?: string }) => { if (name === "task_start") loads.push(args.url); return text(`${name}: fine`); },
      where: () => here,
      frame: async () => null,
    } as unknown as Tools;
    return { outcome: await replay(script, tools, link, "ask:3", async () => {}), loads };
  };
  expect(await run(url)).toEqual({ outcome: { answer: "Replayed 1 steps" }, loads: [undefined, url] });
  expect((await run("https://mail.example/login")).outcome).toMatchObject({ error: "Step 1 of 1 landed on mail.example/login instead of mail.example/inbox", at: 0 });
});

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
