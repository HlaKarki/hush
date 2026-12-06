import { dirname, join } from "node:path";
import { ControlClient, defaultSocket } from "./control";

// Hush lets only the chat that lent a tab act in it and scopes lists to a run, so a call says which run it is for.
export function withRun(args: Record<string, unknown>): Record<string, unknown> {
  return "run" in args ? args : { ...args, run: process.env.HUSH_RUN ?? null };
}

// Hush hands a task to the control connection that started it, so one connection lives as long as hush-agent does.
export class HushLink {
  private client: Promise<ControlClient> | null = null;
  private lostListeners = new Set<() => void>();
  private readonly socket: string;

  constructor(fixed = process.env.HUSH_SOCKET, fallback = defaultSocket) {
    this.socket = fixed ?? fallback;
  }

  get tasksRoot(): string {
    return join(dirname(this.socket), "tasks");
  }

  control(): Promise<ControlClient> {
    this.client ??= ControlClient.connect(this.socket).then(
      client => {
        client.onClose(() => {
          this.client = null;
          for (const listener of this.lostListeners) listener();
        });
        return client;
      },
      error => {
        this.client = null;
        throw error;
      },
    );
    return this.client;
  }

  async call<T = any>(verb: string, args: Record<string, unknown> = {}, timeoutMs?: number): Promise<T> {
    return (await this.control()).call<T>(verb, withRun(args), timeoutMs);
  }

  onLost(listener: () => void) {
    this.lostListeners.add(listener);
  }

  async close() {
    const client = await this.client?.catch(() => null);
    client?.close();
  }
}
