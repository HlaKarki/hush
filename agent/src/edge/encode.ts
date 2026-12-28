// Text cut in the middle of an emoji keeps half of it, and Hush's reader refuses the whole line for that, so a half goes out as U+FFFD.
export function encode(value: unknown): string {
  const text = JSON.stringify(value);
  // JSON escapes a half and leaves a whole emoji as it is, so only a line with an escape like \ud83d can hold one.
  if (!text.includes("\\ud")) return text;
  return text.replace(/\\(?:ud[89a-f][\da-f]{2}|.)/g, escape => (escape.startsWith("\\ud") ? "\ufffd" : escape));
}
