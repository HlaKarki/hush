import { uuid } from "#edge";

// A ref is the mark of the document that gave it, then e and a number, as in k7q2e12.
// A mark holds no e or f, so a ref from before marks, like e12 or f1e3, never reads as one of a marked document.
const starts = "abcdghijklmnopqrstuvwxyz", letters = `${starts}0123456789`;
// JSON writes a line break as \n, whose n reads as a part of the word after it.
const wholeRef = new RegExp(`(\\[?(aria-)?ref=)?(?:\\b|(?<=\\\\[nrt]))[${starts}][${letters}]{3}e\\d+\\b`, "g");
let marks = parseInt(uuid().slice(0, 8), 16);

export function nextMark(): string {
  let left = marks++, mark = "";
  for (const from of [starts, letters, letters, letters]) {
    mark += from[left % from.length];
    left = Math.floor(left / from.length);
  }
  return mark;
}

export const markOf = (ref: string) => ref.slice(0, 4);

// A ref cut short can name another element, so the text ends before a ref that doesn't fit whole.
export function cutAt(text: string, cap: number): string {
  const from = Math.max(0, cap - 40);
  for (const { 0: ref, index } of text.slice(from, cap + 40).matchAll(wholeRef)) {
    if (from + index < cap && from + index + ref.length > cap) return text.slice(0, from + index);
  }
  return text.slice(0, cap);
}
