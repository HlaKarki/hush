import { readFileSync } from "node:fs";
import { fitted } from "./args";
import { HushLink } from "./link";
import { replayName, samePlace, type Script, type Step } from "./script";
import type { Frame } from "./session";
import { definitions, Tools, type ToolResult } from "./tools";

// Runs a saved script again with no model. Hush reads stdout the way it reads claude's stream-json, so the replay
// shows as a chat of its own.
type Emit = (line: object) => Promise<void>;
// A step that broke names its index and the replay's task names, so Hush can hand the job to Claude from there.
type Outcome = { answer: string } | { error: string; at?: number; names?: Record<string, string>; frame?: Frame | null };

// The user's own clicks and sign-ins move the page however the site wants, so only the agent's own steps must land.
const lands = new Set(["execute", "dialog", "approve"]);

export async function replay(script: Script, tools: Tools, link: HushLink, run: string, emit: Emit): Promise<Outcome> {
  const steps = script.steps;
  const names = new Map<string, string>();
  const rename = (task: unknown) => {
    if (typeof task !== "string") return task;
    if (!names.has(task)) names.set(task, replayName(task, run));
    return names.get(task)!;
  };
  for (const step of steps) rename(step.tool === "task_start" ? step.args.name : step.args.task);
  await fresh(steps, names, tools, link);
  let answer: string | undefined;
  for (const [index, step] of steps.entries()) {
    const at = `Step ${index + 1} of ${steps.length}`;
    const key = step.tool === "task_start" ? "name" : "task";
    const args: Record<string, unknown> = { ...fit(step.tool, step.args), [key]: rename(step.args[key]) };
    // The agent's wait was its own polling choice, so a replay waits as long as Hush allows and asks again.
    if (step.tool === "handoff" || step.tool === "approve") args.wait_s = 600;
    const task = String(args[key]);
    const call = `replay_${index}`;
    await emit({ type: "assistant", message: { content: [{ type: "tool_use", id: call, name: `mcp__hush__${step.tool}`, input: args }] } });
    // A sign-in the site still remembers needs no handoff, and the page shows that by sitting somewhere else, so the call ends there.
    if (step.tool === "handoff" && !samePlace(tools.where(task), step.from)) {
      await emit({ type: "user", message: { role: "user", content: [{ tool_use_id: call, type: "tool_result", is_error: false,
        content: [{ type: "text", text: `skipped: ${place(tools.where(task))} is already past this step, so the user wasn't asked` }] }] }, parent_tool_use_id: null });
      continue;
    }
    // A ref is found again in the page as it reads now, so the step reads it first.
    if (step.tool === "execute" || step.tool === "approve") await tools.call("snapshot", { task });
    let result = await tools.call(step.tool, args, step.refs);
    while (/^(handoff|approval)_pending:/.test(head(result))) result = await tools.call(step.tool, args, step.refs);
    // Hush reads the user's answer to an ask from the call's result, the way it does for claude.
    const content = result.content.filter(block => block.type === "text");
    await emit({ type: "user", message: { role: "user", content: [{ tool_use_id: call, type: "tool_result", content, is_error: result.isError === true }] },
                 parent_tool_use_id: null });
    const first = head(result);
    const broke = async (error: string) => ({ error, at: index, names: Object.fromEntries(names), frame: await tools.frame(task) });
    if (result.isError) return broke(`${at}: ${first.replace(/^[a-z_]+: /, "")}`);
    if (/^(rejected|cancelled):/.test(first)) return { error: `${at}: the user said no, so the replay stopped there` };
    const here = tools.where(task);
    if ((lands.has(step.tool) || args.url !== undefined) && step.to && !samePlace(here, step.to)) {
      return broke(`${at} landed on ${place(here)} instead of ${place(step.to)}`);
    }
    if (step.tool === "execute") answer = value(result) ?? answer;
    await record(tools, link, run, { tool: step.tool, args, to: here }, task, index);
  }
  return { answer: answer ?? `Replayed ${steps.length} steps` };
}

// Hush keeps a frame of each step that worked, and at names the script step it shows.
async function record(tools: Tools, link: HushLink, run: string, step: Pick<Step, "tool" | "args" | "to">, task: string, at: number) {
  const frame = step.tool === "task_end" ? null : await tools.frame(task);
  await link.call("run.step", { run, at, step, title: frame?.title ?? null, shot: frame?.shot ?? null }).catch(() => {});
}

// A task left from an earlier replay would resume its old pages, so it ends first and starts on a blank page.
async function fresh(steps: Step[], names: Map<string, string>, tools: Tools, link: HushLink) {
  const listed: { name: string; state: string }[] = await link.call("task.list", { run: null });
  for (const [old, name] of names) {
    if (!listed.some(task => task.name === name && task.state !== "ended")) continue;
    const start = steps.find(step => step.tool === "task_start" && step.args.name === old);
    const { url: _, ...args } = fit("task_start", start?.args ?? {});
    await tools.call("task_start", { ...args, name, take: true });
    await tools.call("task_end", { task: name });
  }
}

// An older Hush saved steps with arguments it ignored, and no model is here to mend a refused call, so a replay drops what a live call refuses.
function fit(tool: string, args: Record<string, unknown>): Record<string, unknown> {
  const known = definitions.find(definition => definition.name === tool);
  return known ? fitted(known.inputSchema, args) : args;
}

function head(result: ToolResult): string {
  const first = result.content[0];
  return first?.type === "text" ? first.text.split("\n")[0]! : "";
}

function value(result: ToolResult): string | undefined {
  const first = result.content[0];
  if (first?.type !== "text") return undefined;
  return /^value: ([\s\S]*?)\n(?=page[ :])/.exec(first.text)?.[1];
}

function place(url: string | null): string {
  if (!url) return "no page";
  try {
    const parsed = new URL(url);
    return parsed.host ? parsed.host + parsed.pathname : url;
  } catch {
    return url;
  }
}

if (import.meta.main) {
  process.on("unhandledRejection", error => console.error("hush-replay:", error));
  process.on("uncaughtException", error => console.error("hush-replay:", error));
  const emit: Emit = line => new Promise(done => process.stdout.write(JSON.stringify(line) + "\n", () => done()));
  const started = performance.now();
  const path = process.env.HUSH_SCRIPT ?? "";
  const link = new HushLink();
  const tools = new Tools(link, { record: false });
  let outcome: Outcome;
  try {
    const script: Script = JSON.parse(readFileSync(path, "utf8"));
    outcome = await replay(script, tools, link, process.env.HUSH_RUN ?? "ask:0", emit);
  } catch (error) {
    outcome = { error: `The replay broke: ${error instanceof Error ? error.message : String(error)}` };
  }
  const failed = "error" in outcome;
  // Telling Hush must never change how the replay ends, so a refused call is dropped.
  if ("at" in outcome && outcome.at !== undefined) {
    const frame = outcome.frame;
    await link.call("run.broke", {
      step: outcome.at, names: outcome.names, error: outcome.error,
      url: frame?.url ?? null, title: frame?.title ?? null, shot: frame?.shot ?? null,
    }).catch(() => {});
  }
  await emit({ type: "result", subtype: failed ? "error_during_execution" : "success", is_error: failed,
               result: "error" in outcome ? outcome.error : outcome.answer, duration_ms: Math.round(performance.now() - started) });
  await tools.close().catch(() => {});
  process.exit(0);
}
