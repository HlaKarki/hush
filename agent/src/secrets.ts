import { URLSearchParams } from "./url";

const hiddenPassword = "(hidden password)";
// A short value would blank ordinary words all over a result, so only values this long get hidden.
const shortestSecret = 4;
const cap = 500;

// Every password a task's field held, kept in memory only, so each result can hide them all.
export class Secrets {
  private seen = new Set<string>();
  // The tasks whose code used a page since all their fields were last read.
  readonly unread = new Set<{ readonly name: string; readonly gone: boolean }>();

  add(values: Iterable<string>) {
    for (const value of values) {
      if (value.length < shortestSecret || this.seen.has(value)) continue;
      this.seen.add(value);
      if (this.seen.size > cap) this.seen.delete(this.seen.values().next().value!);
    }
  }

  scrub(text: string): string {
    return this.seen.size ? scrub(text, this.seen) : text;
  }
}

// A string inside an object that console prints, but for its quotes.
const printed = (text: string) => text.replace(/[\0-\x1f\\\x7f-\x9f]/g, char =>
  "\b\t\n\f\r\\".includes(char) ? JSON.stringify(char).slice(1, -1) : `\\x${char.charCodeAt(0).toString(16).toUpperCase().padStart(2, "0")}`);

// A value reaches a result or a logged line raw, inside JSON or a printed object, in a URL or in a form body, so each of those spellings gets hidden.
export function scrub(text: string, secrets: Iterable<string>): string {
  const forms = new Set<string>();
  for (const secret of secrets) {
    if (secret.length < shortestSecret) continue;
    forms.add(secret);
    forms.add(JSON.stringify(secret).slice(1, -1));
    forms.add(printed(secret));
    // console escapes a single quote only when the text holds all three kinds.
    forms.add(printed(secret).replaceAll("'", "\\'"));
    forms.add(encodeURIComponent(secret));
    forms.add(new URLSearchParams({ v: secret }).toString().slice(2));
  }
  // One secret can hold another, so the longer spelling goes first.
  let out = text;
  for (const form of [...forms].sort((a, b) => b.length - a.length)) out = out.replaceAll(form, hiddenPassword);
  return out;
}
