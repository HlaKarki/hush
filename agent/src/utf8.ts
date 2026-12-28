export function toUtf8(text: string): number[] {
  const bytes: number[] = [];
  for (const char of text.toWellFormed()) {
    const code = char.codePointAt(0)!;
    if (code < 0x80) bytes.push(code);
    else if (code < 0x800) bytes.push(0xc0 | code >> 6, 0x80 | code & 63);
    else if (code < 0x10000) bytes.push(0xe0 | code >> 12, 0x80 | code >> 6 & 63, 0x80 | code & 63);
    else bytes.push(0xf0 | code >> 18, 0x80 | code >> 12 & 63, 0x80 | code >> 6 & 63, 0x80 | code & 63);
  }
  return bytes;
}

// Bytes that are no UTF-8 read as U+FFFD, one for each longest part a valid sequence could begin with, as every engine's decoder has it.
export function fromUtf8(bytes: ArrayLike<number>): string {
  const parts: string[] = [];
  let at = 0;
  while (at < bytes.length) {
    const lead = bytes[at++]!;
    let left = lead < 0x80 ? 0 : lead >= 0xc2 && lead <= 0xdf ? 1 : lead >= 0xe0 && lead <= 0xef ? 2 : lead >= 0xf0 && lead <= 0xf4 ? 3 : -1;
    let low = lead === 0xe0 ? 0xa0 : lead === 0xf0 ? 0x90 : 0x80, high = lead === 0xed ? 0x9f : lead === 0xf4 ? 0x8f : 0xbf;
    let code = left < 1 ? lead : lead & (0x3f >> left);
    while (left > 0 && at < bytes.length && bytes[at]! >= low && bytes[at]! <= high) {
      code = code << 6 | bytes[at++]! & 63;
      left--;
      low = 0x80;
      high = 0xbf;
    }
    parts.push(left === 0 ? String.fromCodePoint(code) : "\ufffd");
  }
  return parts.join("");
}
