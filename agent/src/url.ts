// The WHATWG URL, since JavaScriptCore on its own has none. https://url.spec.whatwg.org names the states these functions stand for.
import { asciiHost } from "#edge";
import { fromUtf8, toUtf8 } from "./utf8";

type Parts = { scheme: string; user: string; pass: string; host: string | null; port: string; path: string[] | string; query: string | null; hash: string | null };

const ports: Record<string, string> = { http: "80", https: "443", ws: "80", wss: "443", ftp: "21", file: "" };
const isSpecial = (scheme: string) => Object.hasOwn(ports, scheme);

const unsafe = {
  control: /[^ -~]/gu,
  fragment: /[^ -~]|[ "<>`]/gu,
  query: /[^ -~]|[ "#<>]/gu,
  specialQuery: /[^ -~]|[ "#<>']/gu,
  path: /[^ -~]|[ "#<>?^`{}]/gu,
  user: /[^ -~]|[ "#<>?^`{}/:;=@[\\\]|]/gu,
};
const percent = (byte: number) => "%" + byte.toString(16).toUpperCase().padStart(2, "0");
const encode = (text: string, set: RegExp) => text.replace(set, char => toUtf8(char).map(percent).join(""));
const decode = (text: string) => text.replace(/(?:%[\da-f]{2})+/gi, run => fromUtf8(run.slice(1).split("%").map(pair => parseInt(pair, 16))));

const unbroken = (text: string) => text.toWellFormed().replace(/[\t\n\r]/g, "");
const isDrive = (text: string) => /^[a-z][:|]$/i.test(text);
const startsWithDrive = (text: string) => /^[a-z][:|](?:[/\\?]|$)/i.test(text);

function parse(input: string, base: Parts | null): Parts | null {
  let rest = unbroken(input.toWellFormed().replace(/^[\0- ]+|[\0- ]+$/g, ""));
  const url: Parts = { scheme: "", user: "", pass: "", host: null, port: "", path: [], query: null, hash: null };
  const hash = rest.indexOf("#");
  if (hash >= 0) {
    url.hash = encode(rest.slice(hash + 1), unsafe.fragment);
    rest = rest.slice(0, hash);
  }
  const named = /^([a-z][a-z\d+.-]*):/i.exec(rest);
  if (named) {
    url.scheme = named[1]!.toLowerCase();
    rest = rest.slice(named[0].length);
  } else if (!base) return null;
  else if (typeof base.path === "string") return rest === "" && hash >= 0 ? { ...base, hash: url.hash } : null;
  else url.scheme = base.scheme;

  const special = isSpecial(url.scheme);
  // Naming the base's own scheme still reads as relative for the web's schemes, so "http:x" is a file beside the base.
  if (named && !(special && base?.scheme === url.scheme)) base = null;
  const query = rest.indexOf("?");
  const before = query < 0 ? rest : rest.slice(0, query);
  if (query >= 0) url.query = encode(rest.slice(query + 1), special ? unsafe.specialQuery : unsafe.query);
  const slashes = (special ? /^[/\\]*/ : /^\/*/).exec(before)![0].length;

  if (url.scheme === "file") return readFile(url, before, slashes, base);
  if (!base) {
    if (special) return readAuthority(url, before.slice(slashes));
    if (slashes >= 2) return readAuthority(url, before.slice(2));
    if (slashes === 1) return readPath(url, before.slice(1));
    url.path = encode(before, unsafe.control);
    if (url.query !== null || url.hash !== null) url.path = url.path.replace(/ $/, "%20");
    return url;
  }
  if (slashes >= 2) return readAuthority(url, before.slice(special ? slashes : 2));
  const { user, pass, host, port, path } = base;
  Object.assign(url, { user, pass, host, port });
  if (slashes === 1) return readPath(url, before.slice(1));
  return readBeside(url, before, base, path as string[]);
}

// A relative address takes the base's folder, or its whole path when it names none.
function readBeside(url: Parts, before: string, base: Parts, path: string[]): Parts {
  url.path = [...path];
  if (before === "") {
    url.query ??= base.query;
    return url;
  }
  shorten(url);
  return readPath(url, before);
}

function readFile(url: Parts, before: string, slashes: number, base: Parts | null): Parts | null {
  url.host = "";
  if (slashes >= 2) {
    const [name] = /^[^/\\]*/.exec(before.slice(2))!;
    if (isDrive(name)) return readPath(url, before.slice(2) + (name === before.slice(2) && ended(url) ? "/" : ""));
    if (!readFileHost(url, name)) return null;
    return readPath(url, before.slice(2 + name.length).replace(/^[/\\]/, ""));
  }
  if (!base) return readPath(url, before.slice(slashes));
  const path = base.path as string[];
  url.host = base.host;
  if (slashes === 1) {
    if (!startsWithDrive(before.slice(1)) && /^[a-z]:$/i.test(path[0] ?? "")) url.path = [path[0]!];
    return readPath(url, before.slice(1));
  }
  return startsWithDrive(before) ? readPath(url, before) : readBeside(url, before, base, path);
}

function readFileHost(url: Parts, name: string): boolean {
  const host = name === "" ? "" : readHost(name, true);
  if (host === null) return false;
  url.host = host === "localhost" ? "" : host;
  return true;
}

function readAuthority(url: Parts, text: string): Parts | null {
  const special = isSpecial(url.scheme);
  const [authority] = (special ? /^[^/\\]*/ : /^[^/]*/).exec(text)!;
  const at = authority.lastIndexOf("@"), spot = authority.slice(at + 1);
  if (at >= 0) {
    if (spot === "") return null;
    const [, user, pass = ""] = /^([^:]*):?([^]*)$/.exec(authority.slice(0, at))!;
    url.user = encode(user!, unsafe.user);
    url.pass = encode(pass, unsafe.user);
  }
  const { name, port } = splitPort(spot);
  if (name === "" && (special || port !== undefined)) return null;
  url.host = readHost(name, special);
  if (url.host === null || (port && !(/^\d+$/.test(port) && readPort(url, port)))) return null;
  const path = text.slice(authority.length);
  return path === "" && !special && !(at >= 0 && ended(url)) ? url : readPath(url, path.slice(1));
}

// WebKit adds a slash the standard doesn't when a query or a hash comes right after a login's host or a drive, so these do too.
const ended = (url: Parts) => url.query !== null || url.hash !== null;

function splitPort(spot: string): { name: string; port?: string } {
  const [name] = /^(?:\[[^\]]*(?:\]|$)|[^:[])*/.exec(spot)!;
  return name.length < spot.length ? { name, port: spot.slice(name.length + 1) } : { name };
}

function readPort(url: Parts, digits: string): boolean {
  if (Number(digits) > 65535) return false;
  const port = String(Number(digits));
  url.port = port === ports[url.scheme] ? "" : port;
  return true;
}

// Takes the path without the slash it begins with.
function readPath(url: Parts, text: string): Parts {
  const path = url.path as string[], file = url.scheme === "file";
  const parts = text.split(isSpecial(url.scheme) ? /[/\\]/ : "/");
  for (const [i, part] of parts.entries()) {
    const last = i === parts.length - 1, dots = part.replace(/%2e/gi, ".");
    if (dots === "..") shorten(url);
    if (dots === "." || dots === "..") {
      if (last) path.push("");
    } else path.push(file && !path.length && isDrive(part) ? `${part[0]}:` : encode(part, unsafe.path));
  }
  return url;
}

function shorten(url: Parts) {
  const path = url.path as string[];
  if (url.scheme !== "file" || path.length !== 1 || !/^[a-z]:$/i.test(path[0]!)) path.pop();
}

const badName = /[\0-\x20#%/:<>?@[\\\]^|\x7f]/;

function readHost(text: string, special: boolean): string | null {
  if (text[0] === "[") return text.at(-1) === "]" ? readIPv6(text.slice(1, -1)) : null;
  if (!special) return /[\0\t\n\r #/:<>?@[\\\]^|]/.test(text) ? null : encode(text, unsafe.control);
  const name = decode(text);
  // Only a name with letters outside ASCII, or one that says it holds some, needs the engine's own tables.
  const host = badName.test(name) ? null : /[^\0-\x7f]|(?:^|\.)xn--/i.test(name) ? asciiHost(name) : name.toLowerCase();
  if (!host || badName.test(host)) return null;
  return /(?:^|\.)(?:\d+|0x[\da-f]*)\.?$/.test(host) ? readIPv4(host) : host;
}

function readIPv4(host: string): string | null {
  const parts = host.replace(/\.$/, "").split(".");
  const numbers = parts.map(part => /^0x[\da-f]*$/.test(part) ? parseInt(part.slice(2) || "0", 16)
    : /^0[0-7]*$/.test(part) ? parseInt(part, 8) : /^[1-9]\d*$/.test(part) ? Number(part) : NaN);
  const last = numbers.pop()!;
  if (numbers.length > 3 || numbers.some(n => !(n <= 255)) || !(last < 256 ** (4 - numbers.length))) return null;
  const value = numbers.reduce((sum, n, i) => sum + n * 256 ** (3 - i), last);
  return [24, 16, 8, 0].map(bits => Math.floor(value / 2 ** bits) % 256).join(".");
}

function readIPv6(text: string): string | null {
  const four = /^(.*:)(\d+)\.(\d+)\.(\d+)\.(\d+)$/.exec(text);
  if (four) {
    const [a, b, c, d] = four.slice(2).map(part => /^(?:0|[1-9]\d{0,2})$/.test(part) && Number(part) <= 255 ? Number(part) : NaN) as [number, number, number, number];
    if (Number.isNaN(a + b + c + d)) return null;
    text = `${four[1]}${(a * 256 + b).toString(16)}:${(c * 256 + d).toString(16)}`;
  }
  const halves = text.split("::").map(half => half === "" ? [] : half.split(":"));
  const count = halves.flat().length;
  if (halves.length > 2 || (halves.length === 2 ? count > 7 : count !== 8) || halves.flat().some(piece => !/^[\da-f]{1,4}$/i.test(piece))) return null;
  const [head, tail = []] = halves as [string[], string[]?];
  const pieces = [...head, ...Array<string>(8 - count).fill("0"), ...tail].map(piece => parseInt(piece, 16).toString(16)).join(":");
  // The longest run of zeros shortens to ::, the first of them when two are as long.
  const run = [...pieces.matchAll(/\b0(?::0)+\b/g)].reduce((best, [zeros]) => zeros.length > best.length ? zeros : best, "");
  return `[${run ? pieces.replace(new RegExp(`(?:^|:)\\b${run}\\b(?::|$)`), "::") : pieces}]`;
}

const writePath = ({ path }: Parts) => typeof path === "string" ? path : path.map(part => `/${part}`).join("");
const writeHost = ({ host, port }: Parts) => (host ?? "") + (port && `:${port}`);

function write(url: Parts): string {
  const { scheme, user, pass, host, path, query, hash } = url;
  const login = user || pass ? `${user}${pass && `:${pass}`}@` : "";
  // Without the dot, a path that begins with an empty part would read back as a host.
  const front = host !== null ? `//${login}${writeHost(url)}` : typeof path !== "string" && path.length > 1 && path[0] === "" ? "/." : "";
  return `${scheme}:${front}${writePath(url)}${query === null ? "" : `?${query}`}${hash === null ? "" : `#${hash}`}`;
}

const formEncode = (text: string) => encode(text, /[^A-Za-z\d*\-._ ]/gu).replaceAll(" ", "+");
const formDecode = (text: string) => decode(text.replaceAll("+", " "));
const formParse = (text: string) => text.split("&").filter(Boolean).map((pair): [string, string] => {
  const [, name, value = ""] = /^([^=]*)=?([^]*)$/.exec(pair)!;
  return [formDecode(name!), formDecode(value)];
});
const plain = (value: unknown) => String(value).toWellFormed();

export class URLSearchParams {
  #pairs: [string, string][] = [];
  #changed: (text: string) => void = () => {};

  constructor(init: string | Iterable<Iterable<string>> | Record<string, string> = "") {
    if (typeof init !== "object" || init === null) this.#pairs = formParse(plain(init).replace(/^\?/, ""));
    else if (Symbol.iterator in init) {
      this.#pairs = [...init as Iterable<Iterable<string>>].map(pair => {
        const [name, value, ...more] = [...pair];
        if (value === undefined || more.length) throw new TypeError("Expected each pair of URLSearchParams to hold a name and a value");
        return [plain(name), plain(value)];
      });
    } else this.#pairs = Object.entries(init).map(([name, value]) => [plain(name), plain(value)]);
  }

  static of(query: string, changed: (text: string) => void): URLSearchParams {
    const params = new URLSearchParams();
    params.#pairs = formParse(query);
    params.#changed = changed;
    return params;
  }
  static reset(params: URLSearchParams, query: string) { params.#pairs = formParse(query); }
  #set(pairs: [string, string][]) {
    this.#pairs = pairs;
    this.#changed(this.toString());
  }

  get size() { return this.#pairs.length; }
  append(name: string, value: string) { this.#set([...this.#pairs, [plain(name), plain(value)]]); }
  delete(name: string, value?: string) { this.#set(this.#pairs.filter(pair => !matches(pair, name, value))); }
  get(name: string): string | null { return this.#pairs.find(pair => matches(pair, name))?.[1] ?? null; }
  getAll(name: string): string[] { return this.#pairs.filter(pair => matches(pair, name)).map(pair => pair[1]); }
  has(name: string, value?: string): boolean { return this.#pairs.some(pair => matches(pair, name, value)); }
  set(name: string, value: string) {
    const first = this.#pairs.findIndex(pair => matches(pair, name));
    if (first < 0) return this.append(name, value);
    this.#set(this.#pairs.filter((pair, i) => i <= first || !matches(pair, name)).map((pair, i) => i === first ? [pair[0], plain(value)] : pair));
  }
  sort() { this.#set(this.#pairs.toSorted(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)); }
  forEach(each: (value: string, name: string, params: URLSearchParams) => void, self?: unknown) {
    for (const [name, value] of this) each.call(self, value, name, this);
  }
  *entries(): Generator<[string, string]> { for (let i = 0; i < this.#pairs.length; i++) yield [...this.#pairs[i]!]; }
  *keys() { for (const [name] of this) yield name; }
  *values() { for (const [, value] of this) yield value; }
  [Symbol.iterator]() { return this.entries(); }
  toString(): string { return this.#pairs.map(([name, value]) => `${formEncode(name)}=${formEncode(value)}`).join("&"); }
  toJSON(): Record<string, string | string[]> {
    return Object.fromEntries(this.#pairs.map(([name, value]) => {
      const all = this.getAll(name);
      return [name, all.length > 1 ? all : value];
    }));
  }
  get [Symbol.toStringTag]() { return "URLSearchParams"; }
}

function matches([name, value]: [string, string], wantName: string, wantValue?: string): boolean {
  return name === plain(wantName) && (wantValue === undefined || value === plain(wantValue));
}

export class URL {
  #url: Parts;
  #params?: URLSearchParams;

  constructor(input: string | URL, base?: string | URL) {
    const from = base === undefined ? null : parse(String(base), null);
    const url = base !== undefined && !from ? null : parse(String(input), from);
    if (!url) {
      throw Object.assign(new TypeError("Invalid URL"), { code: "ERR_INVALID_URL", input: String(input), ...base !== undefined && { base: String(base) } });
    }
    this.#url = url;
  }
  static canParse(input: string | URL, base?: string | URL): boolean { return URL.parse(input, base) !== null; }
  static parse(input: string | URL, base?: string | URL): URL | null {
    try {
      return new URL(input, base);
    } catch {
      return null;
    }
  }

  get href() { return write(this.#url); }
  set href(value: string) {
    this.#url = new URL(value).#url;
    this.#reread();
  }
  toString() { return this.href; }
  toJSON() { return this.href; }
  get [Symbol.toStringTag]() { return "URL"; }

  get origin(): string {
    const { scheme } = this.#url;
    if (scheme === "blob") {
      const inner = URL.parse(this.pathname);
      return inner && /^https?:$/.test(inner.protocol) ? inner.origin : "null";
    }
    return isSpecial(scheme) && scheme !== "file" ? `${scheme}://${this.host}` : "null";
  }

  get protocol() { return `${this.#url.scheme}:`; }
  set protocol(value: string) {
    const url = this.#url, scheme = /^([a-z][a-z\d+.-]*)(?::|$)/i.exec(unbroken(String(value)))?.[1]!.toLowerCase();
    if (!scheme || isSpecial(scheme) !== isSpecial(url.scheme)) return;
    if (scheme === "file" ? url.user || url.pass || url.port : url.scheme === "file" && !url.host) return;
    url.scheme = scheme;
    if (url.port === ports[scheme]) url.port = "";
  }

  // An address with no host, and a file, can hold no login and no port.
  get #bare() { return !this.#url.host || this.#url.scheme === "file"; }
  get username() { return this.#url.user; }
  set username(value: string) { if (!this.#bare) this.#url.user = encode(plain(value), unsafe.user); }
  get password() { return this.#url.pass; }
  set password(value: string) { if (!this.#bare) this.#url.pass = encode(plain(value), unsafe.user); }

  get host() { return writeHost(this.#url); }
  set host(value: string) { this.#move(value, true); }
  get hostname() { return this.#url.host ?? ""; }
  set hostname(value: string) { this.#move(value, false); }
  #move(value: string, withPort: boolean) {
    const url = this.#url, special = isSpecial(url.scheme);
    if (typeof url.path === "string") return;
    const [spot] = (special ? /^[^/\\?#]*/ : /^[^/?#]*/).exec(unbroken(String(value)))!;
    if (url.scheme === "file") return void readFileHost(url, spot);
    const { name, port } = splitPort(spot);
    if (name === "" ? special || port !== undefined || url.user || url.pass || url.port : port !== undefined && !withPort) return;
    const host = readHost(name, special);
    if (host === null) return;
    url.host = host;
    const digits = /^\d+/.exec(port ?? "")?.[0];
    if (digits) readPort(url, digits);
  }

  get port() { return this.#url.port; }
  set port(value: string) {
    if (this.#bare) return;
    const text = unbroken(String(value)), digits = /^\d+/.exec(text)?.[0];
    if (text === "") this.#url.port = "";
    else if (digits) readPort(this.#url, digits);
  }

  get pathname() { return writePath(this.#url); }
  set pathname(value: string) {
    const url = this.#url, text = String(value), special = isSpecial(url.scheme);
    if (typeof url.path === "string") return;
    url.path = [];
    if (text !== "" || url.host === null || special) readPath(url, unbroken(text).replace(special ? /^[/\\]/ : /^\//, ""));
  }

  get search() { return this.#url.query ? `?${this.#url.query}` : ""; }
  set search(value: string) {
    const text = String(value);
    this.#url.query = text === "" ? null : encode(unbroken(text.replace(/^\?/, "")), isSpecial(this.#url.scheme) ? unsafe.specialQuery : unsafe.query);
    this.#reread();
  }
  get searchParams(): URLSearchParams {
    return this.#params ??= URLSearchParams.of(this.#url.query ?? "", query => { this.#url.query = query || null; });
  }
  #reread() { if (this.#params) URLSearchParams.reset(this.#params, this.#url.query ?? ""); }

  get hash() { return this.#url.hash ? `#${this.#url.hash}` : ""; }
  set hash(value: string) {
    const text = String(value);
    this.#url.hash = text === "" ? null : encode(unbroken(text.replace(/^#/, "")), unsafe.fragment);
  }
}
