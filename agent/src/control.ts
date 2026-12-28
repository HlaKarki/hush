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
type Reply = { id: number; ok: true; result: any } | { id: number | null; ok: false; error: Failure };

const unreadable: Failure = {
  code: "unreadable_reply",
  message: "Hush sent a reply the agent could not read, so what was asked may have run. Check before you do it again",
};

// Any call in flight can be the one Hush meant, so none of them may hear that Hush refused it.
const unpinned = ({ code, message }: Failure): Failure => ({
  code: unreadable.code,
  message: `Hush refused a request without saying which (${code}: ${message}), so what was asked may have run. Check before you do it again`,
});

// Some call still waits for the answer in a line nobody can read, so that line reads as a failure, with a null id when it names no call.
function parse(line: string): Reply | { event: Record<string, any> } {
  let value: any;
  try {
    value = JSON.parse(line);
  } catch {}
  const id: number | null = Number.isInteger(value?.id) ? value.id : null;
  if (id !== null && value.ok === true) return { id, ok: true, result: value.result };
  if (value?.id === id && value.ok === false && typeof value.error?.code === "string" && typeof value.error.message === "string") {
    return { id, ok: false, error: id === null ? unpinned(value.error) : value.error };
  }
  if (id === null && typeof value?.event === "object" && value.event !== null && !Array.isArray(value.event)) return { event: value.event };
  return { id, ok: false, error: unreadable };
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
      const nameless: { error: Failure; before: number }[] = [];
      let newline: number;
      while ((newline = this.buffer.indexOf("\n")) >= 0) {
        const line = this.buffer.slice(0, newline);
        this.buffer = this.buffer.slice(newline + 1);
        const said = parse(line);
        if ("event" in said) this.tell(said.event);
        else if (said.id !== null) {
          this.waiting.get(said.id)?.(said);
          this.waiting.delete(said.id);
        } else if (!said.ok) nameless.push({ error: said.error, before: this.nextId });
      }
      // Hush answers in any order, so a failure that names no call can belong to any call sent before it and all of those fail.
      for (const { error, before } of nameless) this.fail(error, before);
    });
    socket.on("error", () => {});
    // Hush closes the socket while quitting, so calls still waiting would otherwise hang until their timeout.
    socket.on("close", () => this.fail({ code: "closed", message: "control socket closed" }));
  }

  private tell(event: Record<string, any>) {
    for (const listener of this.eventListeners) {
      try {
        listener(event);
      } catch (error) {
        // Thrown from here it would leave the lines after this event unread, so it goes out once they are read.
        queueMicrotask(() => { throw error; });
      }
    }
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
