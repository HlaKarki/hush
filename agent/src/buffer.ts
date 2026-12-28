import { hostBuffer } from "#edge";
import { fromUtf8, toUtf8 } from "./utf8";

type Codec = { read(text: string): ArrayLike<number>; write(bytes: Uint8Array): string };

// Text with characters that are no base64 still reads, up to its first "=", as Node reads it.
function readBase64(text: string): Uint8Array {
  const [clean] = text.replaceAll("-", "+").replaceAll("_", "/").replace(/[^A-Za-z\d+/=]/g, "").split("=") as [string];
  return Uint8Array.fromBase64(clean.length % 4 === 1 ? clean.slice(0, -1) : clean);
}

const readLatin1 = (text: string) => Array.from({ length: text.length }, (_, at) => text.charCodeAt(at));
const writeLatin1 = (bytes: Uint8Array) => Array.from(bytes, byte => String.fromCharCode(byte)).join("");

const utf8: Codec = { read: toUtf8, write: fromUtf8 };
const latin1: Codec = { read: readLatin1, write: writeLatin1 };
const codecs: Record<string, Codec> = {
  utf8, "utf-8": utf8, latin1, binary: latin1,
  ascii: { read: readLatin1, write: bytes => writeLatin1(bytes.map(byte => byte & 127)) },
  base64: { read: readBase64, write: bytes => bytes.toBase64() },
  base64url: { read: readBase64, write: bytes => bytes.toBase64({ alphabet: "base64url", omitPadding: true }) },
  hex: { read: text => Uint8Array.fromHex(/^(?:[\da-f]{2})*/i.exec(text)![0]), write: bytes => bytes.toHex() },
};
const missingCodecs = ["utf16le", "utf-16le", "ucs2", "ucs-2"];

const missing = (what: string) => new Error(`${what} is not available in a Hush script`);
const coded = (error: Error, code: string) => Object.assign(error, { code });
const wrongType = (name: string, want: string) => coded(new TypeError(`The ${name} argument must be ${want}`), "ERR_INVALID_ARG_TYPE");

function codec(name: unknown): Codec {
  const known = String(name).toLowerCase();
  if (Object.hasOwn(codecs, known)) return codecs[known]!;
  if (missingCodecs.includes(known)) throw missing(`Buffer's ${name} encoding`);
  throw coded(new TypeError(`Unknown encoding: ${name}`), "ERR_UNKNOWN_ENCODING");
}

function checked(name: string, value: unknown, high = 2 ** 32, whole = true): number {
  if (typeof value !== "number") throw wrongType(`"${name}"`, "of type number");
  if (value >= 0 && value <= high && (!whole || Number.isInteger(value))) return value;
  throw coded(new RangeError(`The value of "${name}" is out of range. It must be ${whole ? "an integer " : ""}from 0 to ${high}. Received ${value}`), "ERR_OUT_OF_RANGE");
}

function bytesIn(name: string, value: unknown): Uint8Array {
  if (value instanceof Uint8Array) return value;
  throw wrongType(`"${name}"`, "an instance of Buffer or Uint8Array");
}

const integer = (value: unknown) => Math.trunc(Number(value)) || 0;
const viewed = (value: unknown): unknown => ArrayBuffer.isView(value) ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength) : value;
const isArrayBuffer = (value: unknown): value is ArrayBuffer => /^\[object (?:Shared)?ArrayBuffer\]$/.test(Object.prototype.toString.call(value));

function part(buffer: ArrayBuffer, offset: unknown, length: unknown): [ArrayBuffer, number, number] {
  const start = Number(offset) || 0, left = buffer.byteLength - start;
  const size = length === undefined ? left : Math.max(0, Number(length) || 0);
  if (start >= 0 && left >= 0 && size <= left) return [buffer, integer(start), length === undefined ? buffer.byteLength - integer(start) : integer(size)];
  throw coded(new RangeError(`"${start < 0 || left < 0 ? "offset" : "length"}" is outside of buffer bounds`), "ERR_BUFFER_OUT_OF_BOUNDS");
}

// Uint8Array's own methods build their answers with this too, from a size or from a part of a buffer.
function contents(args: any[]): any[] {
  const [value, second, length] = args;
  if (!args.length) return [0];
  if (typeof value === "number" && second === undefined) return [checked("size", value, undefined, false)];
  if (typeof value === "string") return [codec(typeof second === "string" ? second : "utf8").read(value)];
  if (isArrayBuffer(value)) return part(value, second, length);
  if (typeof value === "object" && typeof value?.length === "number" && !(value instanceof String)) return [value];
  throw missing("new Buffer() from this value");
}

function compared(one: Uint8Array, other: Uint8Array): number {
  const at = one.findIndex((byte, i) => byte !== other[i]);
  return Math.sign(at < 0 || at >= other.length ? one.length - other.length : one[at]! - other[at]!);
}

// The part of Node's Buffer that code for a page uses, since JavaScriptCore on its own has none. Every method of Uint8Array works too.
export class Buffer extends Uint8Array {
  static poolSize = 8192;

  constructor(...args: any[]) { super(...contents(args) as [any]); }

  static override from(value: any, encoding?: any, length?: any): Buffer {
    if (typeof value === "string" || isArrayBuffer(value)) return new Buffer(value, encoding, length);
    if (typeof value === "object" && value !== null) {
      const inner = value.valueOf?.();
      if (inner !== value && (typeof inner === "string" || typeof inner === "object" && inner !== null)) return Buffer.from(inner, encoding, length);
      if (value.length !== undefined || isArrayBuffer(value.buffer)) return new Buffer(typeof value.length === "number" ? value : 0);
      if (value.type === "Buffer" && Array.isArray(value.data)) return new Buffer(value.data);
      const text = value[Symbol.toPrimitive]?.("string");
      if (typeof text === "string") return new Buffer(text, encoding);
    }
    throw wrongType("first", "of type string or an instance of Buffer, ArrayBuffer, or Array or an Array-like Object");
  }

  // Files and random bytes a script reads with bun's modules come as bun's own Buffer, so that one counts too.
  static override [Symbol.hasInstance](value: unknown): boolean {
    return Function.prototype[Symbol.hasInstance].call(this, value) || this === Buffer && hostBuffer(value);
  }
  static isBuffer(value: unknown): value is Buffer { return value instanceof Buffer; }
  static isEncoding(name: unknown): name is string {
    return typeof name === "string" && (Object.hasOwn(codecs, name.toLowerCase()) || missingCodecs.includes(name.toLowerCase()));
  }
  static alloc(size: number, fill?: unknown, encoding?: string): Buffer {
    const bytes = new Buffer(checked("size", size, undefined, false));
    return bytes.length && fill !== undefined ? bytes.fill(fill, 0, bytes.length, encoding) : bytes;
  }
  static allocUnsafe(size: number): Buffer { return Buffer.alloc(size); }
  static allocUnsafeSlow(size: number): Buffer { return Buffer.alloc(size); }
  static byteLength(value: string | ArrayBufferView | ArrayBuffer, encoding?: string): number {
    if (ArrayBuffer.isView(value) || isArrayBuffer(value)) return value.byteLength;
    if (typeof value !== "string") throw wrongType(`"string"`, "of type string or an instance of Buffer or ArrayBuffer");
    const kind = Buffer.isEncoding(encoding) ? encoding : "utf8", name = kind.toLowerCase();
    // Node counts hex and base64 from the text's length alone, so text that is neither still has a count.
    if (name === "hex") return value.length >>> 1;
    if (name.startsWith("base64")) return value.replace(/={1,2}$/, "").length * 3 >>> 2;
    return codec(kind).read(value).length;
  }
  static compare(one: Uint8Array, other: Uint8Array): number { return compared(bytesIn("buf1", one), bytesIn("buf2", other)); }
  static concat(list: Uint8Array[], length?: number): Buffer {
    if (!Array.isArray(list)) throw wrongType(`"list"`, "an instance of Array");
    if (!list.length) return new Buffer(0);
    list.forEach((bytes, at) => bytesIn(`list[${at}]`, bytes));
    const size = length === undefined ? list.reduce((sum, bytes) => sum + bytes.length, 0) : checked("length", length);
    const all = new Buffer(size);
    let at = 0;
    for (const bytes of list) {
      all.set(bytes.subarray(0, size - at), at);
      at += Math.min(bytes.length, size - at);
    }
    return all;
  }

  get parent() { return this.buffer; }
  get offset() { return this.byteOffset; }

  override toString(encoding: any = "utf8", start: number = 0, end: number = this.length): string {
    return codec(encoding).write(this.subarray(Math.max(0, start), Math.max(0, end)));
  }
  override toLocaleString(encoding?: any): string { return this.toString(encoding); }
  toJSON() { return { type: "Buffer", data: Array.from(this) }; }
  equals(other: Uint8Array): boolean { return compared(this, bytesIn("otherBuffer", viewed(other))) === 0; }
  compare(target: Uint8Array, targetStart = 0, targetEnd?: number, start = 0, end = this.length): number {
    const other = bytesIn("target", target);
    const theirs = other.subarray(checked("targetStart", targetStart), checked("targetEnd", targetEnd === undefined ? other.length : targetEnd, other.length));
    return compared(this.subarray(checked("sourceStart", start), checked("sourceEnd", end, this.length)), theirs);
  }
  // Node's slice shares its bytes, where Uint8Array's copies them.
  override slice(start?: number, end?: number): Buffer { return this.subarray(start, end) as Buffer; }

  override fill(value: any, offset?: any, end?: any, encoding?: any): this {
    const text = typeof value === "string";
    if (text && typeof offset === "string") [offset, end, encoding] = [undefined, undefined, offset];
    // Bun reads nothing after an undefined offset, here and in write.
    else if (offset === undefined) [end, encoding] = [undefined, undefined];
    else if (text && typeof end === "string") [end, encoding] = [undefined, end];
    if (text && typeof (encoding ?? "") !== "string") throw wrongType(`"encoding"`, "of type string");
    const from = checked("offset", offset === undefined ? 0 : offset), to = checked("end", end === undefined ? this.length : end, this.length);
    const kind = codec(text ? encoding ?? "utf8" : "utf8");
    if (value === "" || !text && !ArrayBuffer.isView(value)) return super.fill(value, from, to);
    const bytes = text ? kind.read(value) : bytesIn("value", viewed(value));
    if (!bytes.length) throw coded(new TypeError("The argument 'value' is invalid, since it holds no bytes"), "ERR_INVALID_ARG_VALUE");
    for (let at = from; at < to; at++) this[at] = bytes[(at - from) % bytes.length]!;
    return this;
  }

  write(text: string, offset?: any, length?: any, encoding?: any): number {
    if (typeof text !== "string") throw wrongType(`"string"`, "of type string");
    if (typeof offset === "string") [offset, length, encoding] = [undefined, undefined, offset];
    else if (offset === undefined) [length, encoding] = [undefined, undefined];
    else if (typeof length === "string") [length, encoding] = [undefined, length];
    const from = offset === undefined ? 0 : checked("offset", offset, this.length), left = this.length - from;
    const room = length === undefined ? left : checked("length", length, left);
    const kind = codec(encoding ?? "utf8"), bytes = kind.read(text);
    let size = Math.min(bytes.length, room);
    // Node leaves out a character that fits only in part.
    if (kind === utf8 && size < bytes.length) while (size > 0 && (bytes[size]! & 0xc0) === 0x80) size--;
    for (let at = 0; at < size; at++) this[from + at] = bytes[at]!;
    return size;
  }

  copy(target: Uint8Array, targetStart?: any, start?: any, end?: any): number {
    const into = bytesIn("target", viewed(target));
    const place = (value: unknown) => Number.isFinite(Number(value)) ? integer(value) : 0;
    const at = checked("targetStart", place(targetStart), Infinity), from = checked("sourceStart", place(start), this.length);
    const to = end === undefined ? this.length : checked("sourceEnd", place(end), Infinity);
    if (at >= into.length || to <= from) return 0;
    const bytes = this.subarray(from, Math.min(to, from + into.length - at));
    into.set(bytes, at);
    return bytes.length;
  }

  override indexOf(value: string | number | Uint8Array, start?: any, encoding?: any): number {
    const [want, from] = sought(value, start, encoding);
    const first = integer(from);
    for (let at = Math.min(first < 0 ? Math.max(0, this.length + first) : first, this.length); at <= this.length - want.length; at++) if (holds(this, want, at)) return at;
    return -1;
  }
  override lastIndexOf(value: string | number | Uint8Array, start?: any, encoding?: any): number {
    const [want, from] = sought(value, start, encoding);
    const last = Number.isNaN(Number(from)) ? this.length : integer(from), first = last < 0 ? this.length + last : last;
    if (!want.length) return Math.min(Math.max(0, first), this.length);
    for (let at = Math.min(first, this.length - want.length); at >= 0; at--) if (holds(this, want, at)) return at;
    return -1;
  }
  override includes(value: string | number | Uint8Array, start?: any, encoding?: any): boolean { return this.indexOf(value, start, encoding) >= 0; }
}

function sought(value: unknown, start: unknown, encoding: unknown): [want: ArrayLike<number>, start: unknown] {
  if (typeof value === "number") return [[value & 255], start];
  if (value instanceof Uint8Array) return [value, start];
  if (typeof value !== "string") throw wrongType(`"value"`, "one of type number or string or an instance of Buffer or Uint8Array");
  if (typeof start === "string") return [codec(start).read(value), undefined];
  return [codec(typeof encoding === "string" ? encoding : "utf8").read(value), start];
}

function holds(bytes: Uint8Array, want: ArrayLike<number>, at: number): boolean {
  for (let i = 0; i < want.length; i++) if (bytes[at + i] !== want[i]) return false;
  return true;
}

const ordered = ["Int", "UInt", "Uint", "Int16", "UInt16", "Uint16", "Int32", "UInt32", "Uint32", "Float", "Double", "BigInt64", "BigUInt64", "BigUint64"];
const missingMethods = [
  ...["Int8", "UInt8", "Uint8", ...ordered.flatMap(kind => [kind, `${kind}BE`, `${kind}LE`])].flatMap(kind => [`read${kind}`, `write${kind}`]),
  ...["ascii", "base64", "base64url", "hex", "latin1", "ucs2", "utf16le", "utf8"].flatMap(kind => [`${kind}Slice`, `${kind}Write`]),
  "swap16", "swap32", "swap64", "inspect",
];
const refusal = (name: string) => ({ configurable: true, writable: true, value() { throw missing(`Buffer.${name}`); } });
for (const name of missingMethods) Object.defineProperty(Buffer.prototype, name, refusal(name));
Object.defineProperty(Buffer, "copyBytesFrom", refusal("copyBytesFrom"));
