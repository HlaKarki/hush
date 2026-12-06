import { createHash, createSign, generateKeyPairSync, type KeyObject } from "node:crypto";
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

// A scenario packs its own extension files, since a test instance never reaches the Chrome Web Store.

const varint = (value: number): number[] => {
  const out: number[] = [];
  for (; value > 0x7f; value = Math.floor(value / 128)) out.push((value % 128) | 0x80);
  return [...out, value];
};
const field = (number: number, body: Uint8Array) => Buffer.from([...varint(number * 8 + 2), ...varint(body.length), ...body]);
const le32 = (value: number) => {
  const out = Buffer.alloc(4);
  out.writeUInt32LE(value);
  return out;
};

// Chrome's id for a key: the first 16 bytes of its SHA-256, each half byte as a letter from a to p.
export const chromeID = (bytes: Uint8Array | string) =>
  [...createHash("sha256").update(bytes).digest().subarray(0, 16)]
    .map(byte => String.fromCharCode(97 + (byte >> 4)) + String.fromCharCode(97 + (byte & 15))).join("");

export type PackKey = { private: KeyObject; der: Buffer; id: string };

export const packKey = (): PackKey => {
  const made = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const der = made.publicKey.export({ type: "spki", format: "der" });
  return { private: made.privateKey, der, id: chromeID(der) };
};

// A CRX3 the way Chrome packs one: the signed header names the id, and the proof signs that header and the zip.
export const crx3 = (zip: Uint8Array, key: PackKey) => {
  const signed = field(1, createHash("sha256").update(key.der).digest().subarray(0, 16));
  const signature = createSign("sha256").update(Buffer.concat([Buffer.from("CRX3 SignedData\0"), le32(signed.length), signed, zip])).sign(key.private);
  const header = Buffer.concat([field(2, Buffer.concat([field(1, key.der), field(2, signature)])), field(10000, signed)]);
  return Buffer.concat([Buffer.from("Cr24"), le32(3), le32(header.length), header, zip]);
};

export const crx2 = (zip: Uint8Array) => Buffer.concat([Buffer.from("Cr24"), le32(2), le32(0), le32(0), zip]);

// Copies the folder into `work`, lets the test change the copy, and zips it with the Mac's own zip.
export const zipFolder = (source: string, work: string, name: string,
                          opts: { manifest?: (manifest: any) => void; change?: (copy: string) => void; wrap?: boolean } = {}) => {
  const top = join(work, name), copy = opts.wrap ? join(top, "extension") : top, out = join(work, `${name}.zip`);
  rmSync(top, { recursive: true, force: true });
  rmSync(out, { force: true });
  mkdirSync(top, { recursive: true });
  cpSync(source, copy, { recursive: true });
  if (opts.manifest) {
    const manifest = JSON.parse(readFileSync(join(copy, "manifest.json"), "utf8"));
    opts.manifest(manifest);
    writeFileSync(join(copy, "manifest.json"), JSON.stringify(manifest));
  }
  opts.change?.(copy);
  // -y keeps a link a link, so a test can pack one.
  const zipped = Bun.spawnSync(["/usr/bin/zip", "-q", "-r", "-X", "-y", out, "."], { cwd: top });
  if (zipped.exitCode !== 0) throw new Error(`zip failed: ${zipped.stderr.toString()}`);
  return out;
};
