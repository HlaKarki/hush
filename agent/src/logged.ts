const cap = 200_000;

// What script code logs. A line can hold a password that only the read of the fields at a step's end finds, so it waits here until then.
export class Logged {
  private lines: string[] = [];
  private size = 0;
  private dropped = 0;

  add(line: string) {
    const kept = line.slice(0, cap - 1);
    this.lines.push(kept);
    // Empty lines take room too, so each line counts its line end.
    this.size += kept.length + 1;
    while (this.size > cap) {
      this.size -= this.lines.shift()!.length + 1;
      this.dropped++;
    }
  }

  get empty() { return !this.lines.length; }

  take(): { text: string; count: number } {
    const text = (this.dropped ? `(${this.dropped} earlier lines left out)\n` : "") + this.lines.join("\n");
    const count = this.dropped + this.lines.length;
    this.lines = [];
    this.size = this.dropped = 0;
    return { text, count };
  }
}
