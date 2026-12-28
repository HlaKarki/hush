import { expect, test } from "bun:test";
import * as ours from "./buffer";

type Kind = typeof ours.Buffer;
const buns = Buffer as unknown as Kind;

function said(read: () => unknown): string {
  try {
    return JSON.stringify(read());
  } catch (error: any) {
    return `${error.name} ${error.code}`;
  }
}

function same<Row>(rows: Row[], read: (Buffer: Kind, row: Row) => unknown) {
  for (const row of rows) expect([row, said(() => read(ours.Buffer, row))]).toEqual([row, said(() => read(buns, row))]);
}

const encodings = [undefined, "utf8", "UTF-8", "base64", "base64url", "hex", "latin1", "binary", "nope", ""];

test("from reads text, lists and bytes as bun's own Buffer does", () => {
  const texts = ["", "a", "é日\u{1f600}", "\ud800x", "aGk", "aGk=", "aGk=aa", "aG k\n", "a-_/+", "!!", "AB", "abzz01", "abc"];
  same(texts.flatMap(text => encodings.map(encoding => [text, encoding] as const)), (Buffer, [text, encoding]) => Buffer.from(text, encoding));
  same([[1, 256, -1], [], new Uint16Array([300, 1]), { type: "Buffer", data: [7] }, { length: 1, 0: 5 }, new String("a"), 1, null, undefined, {}, true, new Set([1])],
    (Buffer, value) => Buffer.from(value));
  const bytes = new Uint8Array([1, 2, 3, 4]).buffer;
  same([[], [1], [1, 2]], (Buffer, [start, length]) => Buffer.from(bytes, start, length));
  expect(ours.Buffer.from(bytes).buffer).toBe(bytes);
});

test("toString writes every encoding as bun's own Buffer does, whole or in part", () => {
  const rows = [[104, 105], [255, 254, 0, 128], [0xf0, 0x9f, 0x98], [0xe6, 0x97, 0xa5, 0xe6], [0xed, 0xa0, 0x80, 65], [0xc0, 0x80, 0xf5]];
  same(rows.flatMap(bytes => encodings.map(encoding => [bytes, encoding] as const)), (Buffer, [bytes, encoding]) => Buffer.from(bytes).toString(encoding));
  same([[1], [1, 3], [0, 99], [2, 2]], (Buffer, [start, end]) => Buffer.from("héllo").toString("utf8", start, end));
});

test("isBuffer tells a Buffer from other bytes", () => {
  const { Buffer } = ours;
  expect([Buffer.from("a"), Buffer.from("ab").subarray(1), Buffer.alloc(1), new Uint8Array(1), "a", null].map(Buffer.isBuffer)).toEqual([true, true, true, false, false, false]);
});

test("the rest of Buffer that script code uses answers as bun's own does", () => {
  same([["b", 0], ["é", 0], ["zz", 0], ["", 1], [98, 0], ["a", 1], ["a", -2]] as const, (Buffer, [value, start]) => {
    const bytes = Buffer.from("abéa");
    return [bytes.indexOf(value, start), bytes.includes(value, start)];
  });
  same([undefined, 0, 2, 9], (Buffer, size) => Buffer.concat([Buffer.from("ab"), new Uint8Array([1])], size));
  same([["é", "utf8"], ["aGk=", "base64"], ["abcd", "hex"]] as const, (Buffer, [text, encoding]) => Buffer.byteLength(text, encoding));
  same([0], Buffer => {
    const bytes = Buffer.from("abc"), part = bytes.slice(1);
    part[0] = 120;
    return [bytes, part, part.equals(Buffer.from("xc")), part.equals(Buffer.from("x")), Buffer.alloc(2, 7), Buffer.isBuffer(part)];
  });
});
