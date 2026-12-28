import { clearInterval, config, setInterval, uuid } from "#edge";

export class Cancelled extends Error {
  constructor() {
    super("the client cancelled the call");
    this.name = "Cancelled";
  }
}

// A tool call the client can cancel, and can ask to hear from while it waits on the user.
export class Call {
  readonly id = uuid();
  cancelled = false;
  private readonly stops = new Set<() => void>();
  private progress = 0;

  constructor(private readonly report?: (progress: number) => void) {}

  abort() {
    if (this.cancelled) return;
    this.cancelled = true;
    for (const stop of this.stops) stop();
  }

  // Claude Code drops a stdio call that says nothing for 30 minutes, so a wait on the user reports progress.
  async wait<T>(work: Promise<T>, drop: () => void): Promise<T> {
    const report = this.report;
    const timer = report && setInterval(() => report(++this.progress), config.progressMs);
    let stop = () => {};
    const cancelled = new Promise<never>((_, reject) => {
      stop = () => {
        drop();
        reject(new Cancelled());
      };
      if (this.cancelled) stop();
      else this.stops.add(stop);
    });
    try {
      return await Promise.race([work, cancelled]);
    } finally {
      clearInterval(timer);
      this.stops.delete(stop);
    }
  }
}
