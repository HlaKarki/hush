import { randomUUID } from "node:crypto";

const progressMs = Number(process.env.HUSH_AGENT_PROGRESS_MS) || 60_000;

export class Cancelled extends Error {
  constructor() {
    super("the client cancelled the call");
    this.name = "Cancelled";
  }
}

// A tool call the client can cancel, and can ask to hear from while it waits on the user.
export class Call {
  readonly id = randomUUID();
  private readonly cancel = new AbortController();
  private progress = 0;

  constructor(private readonly report?: (progress: number) => void) {}

  get cancelled() {
    return this.cancel.signal.aborted;
  }

  abort() {
    this.cancel.abort();
  }

  // Claude Code drops a stdio call that says nothing for 30 minutes, so a wait on the user reports progress.
  async wait<T>(work: Promise<T>, drop: () => void): Promise<T> {
    const report = this.report;
    const timer = report && setInterval(() => report(++this.progress), progressMs);
    let stop = () => {};
    const cancelled = new Promise<never>((_, reject) => {
      stop = () => {
        drop();
        reject(new Cancelled());
      };
      if (this.cancelled) stop();
      else this.cancel.signal.addEventListener("abort", stop, { once: true });
    });
    try {
      return await Promise.race([work, cancelled]);
    } finally {
      clearInterval(timer);
      this.cancel.signal.removeEventListener("abort", stop);
    }
  }
}
