import { Call, Cancelled } from "./call";
import { definitions, type Tools } from "./tools";

const protocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

// Answers MCP's lines, one message each.
export class Server {
  private readonly running = new Map<string | number, Call>();

  constructor(private readonly tools: Tools, private readonly print: (message: object) => void) {}

  line(text: string) {
    const line = text.trim();
    if (!line) return;
    let message: any;
    try {
      message = JSON.parse(line);
    } catch {
      return this.send({ id: null, error: { code: -32700, message: "hush-agent got a line that isn't JSON" } });
    }
    void this.handle(message);
  }

  close(): Promise<void> {
    return this.tools.close();
  }

  private send(message: object) {
    this.print({ jsonrpc: "2.0", ...message });
  }

  private async handle(message: any) {
    const { id, method, params } = message;
    if (id === undefined || id === null) {
      if (method === "notifications/cancelled") this.running.get(params?.requestId)?.abort();
      return;
    }
    try {
      switch (method) {
        case "initialize": {
          const asked = params?.protocolVersion;
          return this.send({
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
          return this.send({ id, result: {} });
        case "tools/list":
          return this.send({ id, result: { tools: definitions } });
        case "tools/call": {
          const progressToken = params?._meta?.progressToken;
          const call = new Call(progressToken === undefined ? undefined
            : progress => this.send({ method: "notifications/progress", params: { progressToken, progress } }));
          this.running.set(id, call);
          try {
            const result = await this.tools.call(params?.name, params?.arguments ?? {}, undefined, call);
            // MCP says a cancelled request gets no response, and a tool that never waits on the user finishes all the same.
            if (!call.cancelled) this.send({ id, result });
            return;
          } finally {
            this.running.delete(id);
          }
        }
        default:
          return this.send({ id, error: { code: -32601, message: `hush-agent has no method ${method}` } });
      }
    } catch (error) {
      if (error instanceof Cancelled) return;
      this.send({ id, error: { code: -32603, message: error instanceof Error ? error.message : String(error) } });
    }
  }
}
