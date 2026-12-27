import { createConnection, type Socket } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";

const PROTOCOL_VERSIONS = [2];
export const defaultSocket = join(homedir(), "Library/Application Support/Hush WebKit/control.sock");

export class ControlError extends Error {
  // message starts with the verb for hush-verify's logs, so reason keeps Hush's words alone for agents.
  constructor(readonly code: string, message: string, readonly reason = message) {
    super(message);
    this.name = "ControlError";
  }
}

type Hello = { protocol: number; version: string; cdp: null; pid: number };

type Failure = { code: string; message: string };
type Reply = { id: number | null; ok: true; result: any } | { id: number | null; ok: false; error: Failure };

const unreadable: Failure = {
  code: "unreadable_reply",
  message: "Hush sent a reply the agent could not read, so what was asked may have run. Check before you do it again",
};

// Null for a line that names no call and isn't an event either. A reply that names its call but holds no answer reads as that call's failure.
function parse(line: string): Reply | { event?: unknown } | null {
  let value: any;
  try {
    value = JSON.parse(line);
  } catch {
    return null;
  }
  if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
  if (!("id" in value)) return value;
  if (value.id !== null && !Number.isInteger(value.id)) return null;
  if (value.ok === true || (value.ok === false && typeof value.error?.code === "string" && typeof value.error.message === "string")) return value;
  return { id: value.id, ok: false, error: unreadable };
}

export class ControlClient {
  hello!: Hello;
  private buffer = "";
  private nextId = 1;
  private waiting = new Map<number, (reply: Reply) => void>();
  private eventListeners = new Set<(event: Record<string, any>) => void>();

  private constructor(private readonly socket: Socket, readonly path: string) {
    socket.setEncoding("utf8");
    socket.on("data", (chunk: string) => {
      this.buffer += chunk;
      let newline: number, lostBefore = 0;
      while ((newline = this.buffer.indexOf("\n")) >= 0) {
        const line = this.buffer.slice(0, newline);
        this.buffer = this.buffer.slice(newline + 1);
        const reply = parse(line);
        if (!reply) {
          lostBefore = this.nextId;
          continue;
        }
        // A page with no CDP reports its changes as lines with no id, which answer no call.
        if (!("id" in reply)) {
          if (reply.event && typeof reply.event === "object") for (const listener of this.eventListeners) listener(reply.event);
          continue;
        }
        if (reply.id === null) continue;
        this.waiting.get(reply.id)?.(reply);
        this.waiting.delete(reply.id);
      }
      // Hush answers in any order, so an unreadable line can belong to any call sent before it and all of those fail.
      if (lostBefore) this.fail(unreadable, lostBefore);
    });
    socket.on("error", () => {});
    // Hush closes the socket while quitting, so calls still waiting would otherwise hang until their timeout.
    socket.on("close", () => this.fail({ code: "closed", message: "control socket closed" }));
  }

  private fail(error: Failure, before = Infinity) {
    for (const [id, reply] of this.waiting) {
      if (id >= before) continue;
      this.waiting.delete(id);
      reply({ id, ok: false, error });
    }
  }

  static async connect(path = defaultSocket, helloMs = 15000): Promise<ControlClient> {
    const socket = createConnection(path);
    await new Promise<void>((resolve, reject) => {
      socket.once("connect", resolve);
      socket.once("error", (error: NodeJS.ErrnoException) => {
        // A crashed Hush leaves its socket file behind with nobody listening, so a refused connection means no Hush too.
        if (error.code === "ENOENT" || error.code === "ECONNREFUSED") {
          reject(new ControlError("hush_not_running", `no Hush is listening at ${path}, so open Hush first`));
        } else reject(error);
      });
    });
    const client = new ControlClient(socket, path);
    try {
      client.hello = await client.call("hello", { versions: PROTOCOL_VERSIONS }, helloMs);
    } catch (error) {
      client.close();
      throw error;
    }
    return client;
  }

  // A timeoutMs of 0 waits as long as Hush does.
  call<T = any>(verb: string, args: Record<string, unknown> = {}, timeoutMs = 15000): Promise<T> {
    if (this.socket.destroyed) return Promise.reject(new ControlError("closed", `${verb}: control socket closed`));
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = timeoutMs ? setTimeout(() => {
        this.waiting.delete(id);
        reject(new ControlError("timeout", `${verb} got no reply in ${timeoutMs} ms`));
      }, timeoutMs) : undefined;
      this.waiting.set(id, reply => {
        clearTimeout(timer);
        if (reply.ok) resolve(reply.result);
        else reject(new ControlError(reply.error.code, `${verb}: ${reply.error.message}`, reply.error.message));
      });
      this.socket.write(JSON.stringify({ id, verb, args }) + "\n");
    });
  }

  get closed(): boolean {
    return this.socket.destroyed;
  }

  onEvent(listener: (event: Record<string, any>) => void): () => void {
    this.eventListeners.add(listener);
    return () => this.eventListeners.delete(listener);
  }

  onClose(listener: () => void): () => void {
    this.socket.once("close", listener);
    return () => this.socket.off("close", listener);
  }

  close() {
    this.socket.destroy();
  }
}
