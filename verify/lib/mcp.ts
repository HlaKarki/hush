import type { Subprocess } from "bun";
import { appendFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { repo } from "./hush";

export type ToolReply = { text: string; isError: boolean; images: string[] };

// Drives hush-agent the way Claude Code does: a child process speaking MCP over stdio.
export class Mcp {
  private buffer = "";
  private nextId = 1;
  private waiting = new Map<number, (message: any) => void>();
  private errors = "";
  // What hush-agent sends without being asked, like the progress of a waiting call.
  readonly notifications: { method: string; params: any }[] = [];
  // Every request that got any response, errors too.
  readonly answered = new Set<number>();

  private constructor(private readonly proc: Subprocess<"pipe", "pipe", "pipe">) {}

  static async start(socket: string, env: Record<string, string> = {}): Promise<Mcp> {
    const proc = Bun.spawn(["bun", join(repo, "agent/src/main.ts")], {
      stdin: "pipe", stdout: "pipe", stderr: "pipe", env: { ...process.env, ...env, HUSH_SOCKET: socket },
    });
    const mcp = new Mcp(proc);
    void mcp.read();
    // A run that fails often fails inside hush-agent, so its stderr stays beside hush.log.
    const log = join(dirname(socket), "hush-agent.log");
    void (async () => {
      for await (const chunk of proc.stderr) {
        const text = new TextDecoder().decode(chunk);
        mcp.errors += text;
        appendFileSync(log, text);
      }
    })();
    await mcp.request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "hush-verify", version: "1" } });
    proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n");
    proc.stdin.flush();
    return mcp;
  }

  get stderr(): string {
    return this.errors;
  }

  get pid(): number {
    return this.proc.pid;
  }

  request(method: string, params: object = {}, timeoutMs = 60000): Promise<any> {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`hush-agent gave no reply to ${method} in ${timeoutMs} ms`)), timeoutMs);
      this.waiting.set(id, message => {
        clearTimeout(timer);
        if (message.error) reject(new Error(`${method}: ${message.error.message}`));
        else resolve(message.result);
      });
      this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
      this.proc.stdin.flush();
    });
  }

  async tool(name: string, args: object = {}): Promise<ToolReply> {
    return this.begin(name, args).reply;
  }

  // A tool call with its request id, so a test can cancel it.
  begin(name: string, args: object = {}, meta?: object): { id: number; reply: Promise<ToolReply> } {
    const id = this.nextId;
    return { id, reply: this.request("tools/call", { name, arguments: args, ...(meta ? { _meta: meta } : {}) }).then(Mcp.shape) };
  }

  notify(method: string, params: object = {}) {
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method, params }) + "\n");
    this.proc.stdin.flush();
  }

  private static shape(result: any): ToolReply {
    return {
      text: result.content.filter((c: any) => c.type === "text").map((c: any) => c.text).join("\n"),
      isError: result.isError === true,
      images: result.content.filter((c: any) => c.type === "image").map((c: any) => c.data),
    };
  }

  async close(): Promise<number> {
    this.proc.stdin.end();
    return this.proc.exited;
  }

  kill() {
    this.proc.kill(9);
  }

  private async read() {
    const decoder = new TextDecoder();
    for await (const chunk of this.proc.stdout) {
      this.buffer += decoder.decode(chunk, { stream: true });
      let newline: number;
      while ((newline = this.buffer.indexOf("\n")) >= 0) {
        const message = JSON.parse(this.buffer.slice(0, newline));
        this.buffer = this.buffer.slice(newline + 1);
        if (message.id === undefined) this.notifications.push(message);
        else this.answered.add(message.id);
        this.waiting.get(message.id)?.(message);
        this.waiting.delete(message.id);
      }
    }
  }
}
