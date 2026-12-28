import { fromUtf8, toUtf8 } from "./utf8";

type Codec = { read(text: string): ArrayLike<number>; write(bytes: Uint8Array): string };

// Text with characters that are no base64 still reads, up to its first "=", as Node reads it.
function readBase64(text: string): Uint8Array {
  const [clean] = text.replaceAll("-", "+").replaceAll("_", "/").replace(/[^A-Za-z\d+/=]/g, "").split("=") as [string];
  return Uint8Array.fromBase64(clean.length % 4 === 1 ? clean.slice(0, -1) : clean);
}

const utf8: Codec = { read: toUtf8, write: fromUtf8 };
const latin1: Codec = {
  read: text => Array.from({ length: text.length }, (_, at) => text.charCodeAt(at)),
  write: bytes => Array.from(bytes, byte => String.fromCharCode(byte)).join(""),
};
const codecs: Record<string, Codec> = {
  utf8, "utf-8": utf8, latin1, binary: latin1,
  base64: { read: readBase64, write: bytes => bytes.toBase64() },
  base64url: { read: readBase64, write: bytes => bytes.toBase64({ alphabet: "base64url", omitPadding: true }) },
  hex: { read: text => Uint8Array.fromHex(/^(?:[\da-f]{2})*/i.exec(text)![0]), write: bytes => bytes.toHex() },
};

function codec(name: unknown): Codec {
  const known = String(name).toLowerCase();
  if (Object.hasOwn(codecs, known)) return codecs[known]!;
  throw Object.assign(new TypeError(`Unknown encoding: ${name}`), { code: "ERR_UNKNOWN_ENCODING" });
}

// The part of Node's Buffer that code for a page uses, since JavaScriptCore on its own has none. Every method of Uint8Array works too.
export class Buffer extends Uint8Array {
  static override from(value: any, encoding?: any, length?: any): Buffer {
    if (typeof value === "string" || value instanceof String) return new Buffer(codec(encoding ?? "utf8").read(String(value)));
    if (value instanceof ArrayBuffer) return new Buffer(value, encoding, length);
    const list = value?.type === "Buffer" ? value.data : value;
    if (typeof list?.length === "number") return new Buffer(list);
    throw Object.assign(new TypeError("The first argument must be of type string or an instance of Buffer, ArrayBuffer, or Array or an Array-like Object."),
      { code: "ERR_INVALID_ARG_TYPE" });
  }

  static isBuffer(value: unknown): value is Buffer { return value instanceof Buffer; }
  static alloc(size: number, fill = 0): Buffer { return new Buffer(size).fill(fill); }
  static byteLength(value: string | ArrayBufferView | ArrayBuffer, encoding?: string): number {
    return typeof value === "string" ? Buffer.from(value, encoding).length : value.byteLength;
  }
  static concat(list: Uint8Array[], size = list.reduce((sum, { length }) => sum + length, 0)): Buffer {
    const all = new Buffer(size);
    let at = 0;
    for (const bytes of list) {
      all.set(bytes.subarray(0, size - at), at);
      at += Math.min(bytes.length, size - at);
    }
    return all;
  }

  override toString(encoding: string = "utf8", start = 0, end = this.length): string {
    return codec(encoding).write(this.subarray(start, end));
  }
  toJSON() { return { type: "Buffer", data: Array.from(this) }; }
  equals(other: Uint8Array): boolean { return this.length === other.length && this.every((byte, i) => byte === other[i]); }
  // Node's slice shares its bytes, where Uint8Array's copies them.
  override slice(start?: number, end?: number): Buffer { return this.subarray(start, end) as Buffer; }
  override indexOf(value: string | number | Uint8Array, start = 0): number {
    if (typeof value === "number") return super.indexOf(value & 255, start);
    const want = typeof value === "string" ? toUtf8(value) : [...value];
    const from = start < 0 ? Math.max(0, this.length + start) : start;
    for (let at = from; at <= this.length - want.length; at++) if (want.every((byte, i) => this[at + i] === byte)) return at;
    return -1;
  }
  override includes(value: string | number | Uint8Array, start = 0): boolean { return this.indexOf(value, start) >= 0; }
}
