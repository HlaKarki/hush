import { clearTimeout, now, setTimeout, type Timer } from "#edge";

// A limit that counts only while it runs, so time spent held costs nothing of it.
export class Clock {
  private left: number;
  private since = 0;
  private timer: Timer | undefined;
  private over = false;

  constructor(ms: number, private readonly ring: () => void) {
    this.left = ms;
  }

  run() {
    if (this.over || this.timer) return;
    this.since = now();
    this.timer = setTimeout(() => {
      this.stop();
      this.ring();
    }, this.left);
  }

  hold() {
    if (!this.timer) return;
    clearTimeout(this.timer);
    this.timer = undefined;
    this.left = Math.max(0, this.left - (now() - this.since));
  }

  stop() {
    this.hold();
    this.over = true;
  }
}
