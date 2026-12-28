import { expect, test } from "bun:test";
import { randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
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

const encodings = [undefined, "utf8", "UTF-8", "base64", "base64url", "hex", "latin1", "binary", "ascii", "nope", ""];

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

test("isBuffer and instanceof tell a Buffer, bun's own too, from other bytes", () => {
  const { Buffer } = ours;
  const values = [Buffer.from("a"), Buffer.from("ab").subarray(1), Buffer.alloc(1), readFileSync(import.meta.path), randomBytes(2), new Uint8Array(1), "a", null];
  const right = [true, true, true, true, true, false, false, false];
  expect(values.map(Buffer.isBuffer)).toEqual(right);
  expect(values.map(value => (value as unknown) instanceof Buffer)).toEqual(right);
  class Part extends Buffer {}
  expect([new Part(1), Buffer.alloc(1), randomBytes(1)].map(value => value instanceof Part)).toEqual([true, false, false]);
});

const bytesOf = (...bytes: number[]) => new Uint8Array(bytes);

// Each supported name with the arguments it is called with, and for a method the text its Buffer starts as.
const statics: Record<string, unknown[][]> = {
  from: [[new ArrayBuffer(4), 5], [new ArrayBuffer(4), 1, 9], [new ArrayBuffer(4), -1], [new ArrayBuffer(4), "1", "2"], [new ArrayBuffer(2), 2.9, -2], [new ArrayBuffer(4), 1.5], [new ArrayBuffer(4), 0.5, 1.5], [new ArrayBuffer(4), 1.5, 2.5], [new ArrayBuffer(4), 1.5, 3], [new DataView(new ArrayBuffer(2))], [{ length: "2" }], [{ length: -1 }],
    [["1", "x", 2.7, null]], [{ type: "Buffer", data: "abc" }], [{ valueOf: () => "abc" }], [new Date(0)], ["a", 5], ["a", null], [Symbol("a")]],
  alloc: [[3, "a"], [4, "6162", "hex"], [3, ""], [3, bytesOf()], [3, bytesOf(1, 2)], [3, "zz", "hex"], [2.5], [3, null], [3, true], [3, "a", "nope"], [3, "", "nope"], [2, 300], [2, -1], [-1], [NaN], ["3"], [0, "a"]],
  allocUnsafe: [[0], [-1], ["a"]], allocUnsafeSlow: [[0], [-1], ["a"]],
  byteLength: [["é"], ["é", "latin1"], ["é", "nope"], ["aGk=", "base64"], ["aG k", "base64"], ["aG==k", "base64url"], ["abc", "hex"], ["zz", "HEX"], [new Uint16Array(3)], [new ArrayBuffer(2)], [5]],
  compare: [[bytesOf(1), bytesOf(2)], [bytesOf(1, 2), bytesOf(1)], [bytesOf(1), bytesOf(1)], ["a", bytesOf(1)]],
  concat: [[[bytesOf(97, 98), bytesOf(1)]], ...[0, 2, 9, -1, 1.5, "2"].map(size => [[bytesOf(97, 98), bytesOf(1)], size]), [[], 3], ["a"], [["a"]]],
  isBuffer: [[bytesOf(1)], ["a"]], isEncoding: ["utf8", "UTF8", "ascii", "utf16le", "ucs-2", "buffer", "", undefined, 5].map(name => [name]),
  of: [[1, 300]], poolSize: [],
};
const methods: Record<string, unknown[]> = {
  toString: ["héllo", ["utf8", -2], ["utf8", 1, -1], ["utf8", "1"], ["utf8", 1.9, 2.9], ["utf8", NaN], ["utf8", 0, null], [null], ["hex", 1]], toLocaleString: ["é", [], ["hex"]], toJSON: ["ab", []],
  equals: ["ab", [bytesOf(97, 98)], [bytesOf(97)], [bytesOf(97, 99)], ["ab"]],
  compare: ["abc", [bytesOf(98)], [bytesOf(120, 97, 98, 99), 1], [bytesOf(98), 0, 1, 1, 2], [bytesOf(98), 9], [bytesOf(98), 0, 0], [bytesOf(98), 0, 1, 2, 1], [bytesOf(98), 0, 9], [bytesOf(98), -1], [bytesOf(98), 0, 1, 0, 9], ["abc"]],
  slice: ["abcd", [-2], [1, -1], ["1"]], subarray: ["abcd", [1, 3]],
  fill: ["abcde", ["xy"], ["xy", 1], ["xy", 1, 4], ["7879", "hex"], ["é", 0, 5, "latin1"], ["x", 1, "latin1"], ["", 1], [bytesOf(1, 2), 1], [bytesOf()], [new Uint16Array([258])], [[5]], [{}], [1.7], [300],
    ["x", -1], ["x", 0, 9], [1, 9], [1, 2, 1], [1, 1.5], [1, null], ["x", "nope"], ["x", 0, 5, 5],
    [1, undefined, 3], [1, undefined, 99], [1, undefined, null], [null, undefined, 2], [bytesOf(1, 2), undefined, 3], ["ab", undefined, 3], ["6162", undefined, "hex"], ["6162", undefined, undefined, "hex"], ["ab", null, 3], ["", "nope"], ["", undefined, "nope"]],
  indexOf: ["abéab", ["b"], ["b", 2], ["é"], ["zz"], ["", 1], ["", 99], ["", -2], [98], [98 + 256], [98.5], ["a", -2], [97, -99], ["6162", 1, "hex"], ["ab", "latin1"], ["a", NaN], ["a", 1.7], ["a", null], ["a", 0, "nope"], [bytesOf(98)], [{}]],
  lastIndexOf: ["abcab", ["a"], ["ab"], ["ab", 2], ["ab", -3], ["ab", -9], ["ab", 99], ["ab", null], ["ab", NaN], ["6162", undefined, "hex"], ["ab", "latin1"], [""], ["", 2], ["", -9], [97], [97, 2], [bytesOf(97, 98)], ["abcabc"], [{}]],
  includes: ["abc", ["b"], ["b", 2], ["6162", "hex"], [{}]],
  write: ["......", ["aé日x"], ["abc", 1], ["abc", 1, 1], ["6162", "hex"], ["6162", 1, "hex"], ["é日", 2], ["\u{1f600}", 3], ["abc", 1, 2, "latin1"], ["ab", undefined, undefined, "latin1"], ["a", 6], ["a", 7], ["a", -1], ["a", 1.5], ["a", 0, 9], ["a", "nope"], [5],
    ["QQ==", undefined, "base64"], ["QQ==", undefined, 2, "base64"], ["QQ==", undefined, {}, "base64"], ["€", undefined, "latin1"], ["abc", undefined, 1], ["abc", undefined, 99], ["abc", undefined, "nope"], ["abc", null, 1], ["6162", 0, undefined, "hex"], ["6162", 0, null, "hex"], ["abc", 0, "nope"]],
  copy: ["abc", [], [2], [1, 1, 2], [9], [0, 2, 1], [0, 3], [0, 0, 9], ["1", NaN], [1.5], [Infinity], [-1], [0, 9], [0, -1], [0, 0, -1]],
  parent: [""], offset: [""],
};

test("each call Buffer supports answers as bun's own does", () => {
  for (const [name, rows] of Object.entries(statics)) same(rows, (Buffer, args) => (Buffer as any)[name](...args));
  for (const [name, [text, ...rows]] of Object.entries(methods)) {
    same(rows as unknown[][], (Buffer, args) => {
      const bytes = Buffer.from(text), into = Buffer.alloc(4);
      return [(bytes as any)[name](...name === "copy" ? [into, ...args] : args), bytes, into];
    });
  }
  same([["abc"], ["6162", "hex"], [3], [[1, 2]], [new ArrayBuffer(4), 1, 2], [-1], []], (Buffer, args) => new Buffer(...args));
  same([0], Buffer => {
    const bytes = Buffer.from("abcd"), part = bytes.slice(1), own = bytes.map(byte => byte + 1);
    part[0] = 120;
    return [bytes, bytes.copy(bytes, 1), bytes, own, Buffer.isBuffer(own), Buffer.isBuffer(part), Buffer.poolSize, (part as any).offset === part.byteOffset, (part as any).parent === part.buffer];
  });
});

test("what Buffer lacks throws an error that names it", () => {
  const { Buffer } = ours, bytes = Buffer.from("abc") as any;
  const inherited = (name: string) => ["constructor", "length", "name", "prototype"].includes(name);
  for (const [bunHas, supported, call] of [[buns, statics, (Buffer as any)], [buns.prototype, methods, bytes]] as const) {
    const lacking = Object.getOwnPropertyNames(bunHas).filter(name => !inherited(name) && !Object.hasOwn(supported, name));
    expect(lacking.length).toBeGreaterThan(0);
    for (const name of lacking) expect(() => call[name](0)).toThrow(`Buffer.${name} is not available in a Hush script`);
  }
  for (const name of ["utf16le", "utf-16le", "ucs2", "UCS-2"] as any[]) {
    for (const call of [() => Buffer.from("a", name), () => bytes.toString(name), () => bytes.write("a", name), () => bytes.fill("a", name), () => bytes.indexOf("a", 0, name), () => bytes.lastIndexOf("a", 0, name), () => Buffer.alloc(1, "a", name), () => Buffer.byteLength("a", name)]) {
      expect(call).toThrow(`Buffer's ${name} encoding is not available in a Hush script`);
    }
  }
  expect(() => new Buffer({})).toThrow("new Buffer() from this value is not available in a Hush script");
});
