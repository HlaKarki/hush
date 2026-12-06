export type StreamRead = {
  hushCalls: number;
  otherCalls: string[];
  toolErrors: string[];
  model: string | null;
  mcp: string[];
  cost: number | null;
  turns: number | null;
  ended: string | null;
};

const hushPrefix = "mcp__hush__";

// An assistant message can arrive over more than one line, so each tool call counts once by its id.
export function readStream(text: string): StreamRead {
  const read: StreamRead = { hushCalls: 0, otherCalls: [], toolErrors: [], model: null, mcp: [], cost: null, turns: null, ended: null };
  const names = new Map<string, string>();
  for (const raw of text.split("\n")) {
    let line: any;
    try {
      line = JSON.parse(raw);
    } catch {
      continue;
    }
    if (line?.type === "system" && line.subtype === "init") {
      read.model = typeof line.model === "string" ? line.model : null;
      read.mcp = (line.mcp_servers ?? []).map((s: any) => `${s.name} ${s.status}`);
    }
    if ((line?.parent_tool_use_id ?? null) !== null) continue;
    const content: any[] = Array.isArray(line?.message?.content) ? line.message.content : [];
    if (line?.type === "assistant") {
      for (const block of content) {
        if (block?.type !== "tool_use" || typeof block.id !== "string" || names.has(block.id)) continue;
        names.set(block.id, block.name);
        if (String(block.name).startsWith(hushPrefix)) read.hushCalls++;
        else read.otherCalls.push(block.name);
      }
    }
    if (line?.type === "user") {
      for (const block of content) {
        if (block?.type !== "tool_result" || block.is_error !== true) continue;
        const name = String(names.get(block.tool_use_id) ?? "unknown").replace(hushPrefix, "");
        const body = typeof block.content === "string" ? block.content
          : (block.content ?? []).filter((c: any) => c?.type === "text").map((c: any) => c.text).join("\n");
        read.toolErrors.push(`${name}: ${body.split("\n")[0]}`);
      }
    }
    if (line?.type === "result") {
      read.cost = typeof line.total_cost_usd === "number" ? line.total_cost_usd : null;
      read.turns = typeof line.num_turns === "number" ? line.num_turns : null;
      read.ended = line.subtype ?? null;
    }
  }
  return read;
}
