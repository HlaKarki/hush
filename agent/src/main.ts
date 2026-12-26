import { Call, Cancelled } from "./call";
import { HushLink } from "./link";
import { definitions, Tools } from "./tools";

const protocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const tools = new Tools(new HushLink());
const running = new Map<string | number, Call>();

// stdout carries the protocol, so anything else goes to stderr, and a stray rejection from page code never ends the server.
process.on("unhandledRejection", error => console.error("hush-agent:", error));
process.on("uncaughtException", error => console.error("hush-agent:", error));

function send(message: object) {
  process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n");
}

async function handle(message: any) {
  const { id, method, params } = message;
  if (id === undefined || id === null) {
    if (method === "notifications/cancelled") running.get(params?.requestId)?.abort();
    return;
  }
  try {
    switch (method) {
      case "initialize": {
        const asked = params?.protocolVersion;
        return send({
          id,
          result: {
            protocolVersion: protocols.includes(asked) ? asked : protocols[0],
            capabilities: { tools: {} },
            serverInfo: { name: "hush", version: "0.1.0" },
            instructions: "Hush is the user's browser. Start a task in a Space with task_start, then drive its pages with " +
              "execute. Read the page, URL and snapshot changes in each result before the next step.",
          },
        });
      }
      case "ping":
        return send({ id, result: {} });
      case "tools/list":
        return send({ id, result: { tools: definitions } });
      case "tools/call": {
        const progressToken = params?._meta?.progressToken;
        const call = new Call(progressToken === undefined ? undefined
          : progress => send({ method: "notifications/progress", params: { progressToken, progress } }));
        running.set(id, call);
        try {
          return send({ id, result: await tools.call(params?.name, params?.arguments ?? {}, undefined, call) });
        } finally {
          running.delete(id);
        }
      }
      default:
        return send({ id, error: { code: -32601, message: `hush-agent has no method ${method}` } });
    }
  } catch (error) {
    // MCP says a cancelled request gets no response.
    if (error instanceof Cancelled) return;
    send({ id, error: { code: -32603, message: error instanceof Error ? error.message : String(error) } });
  }
}

// Bun's readline also splits on U+2028, which can sit inside a JSON string, so lines are split on \n here.
let buffer = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk: string) => {
  buffer += chunk;
  let newline: number;
  while ((newline = buffer.indexOf("\n")) >= 0) {
    const line = buffer.slice(0, newline).trim();
    buffer = buffer.slice(newline + 1);
    if (!line) continue;
    let message: unknown;
    try {
      message = JSON.parse(line);
    } catch {
      send({ id: null, error: { code: -32700, message: "hush-agent got a line that isn't JSON" } });
      continue;
    }
    void handle(message);
  }
});
process.stdin.on("end", async () => {
  await tools.close();
  process.exit(0);
});
