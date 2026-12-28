import { expect, test } from "bun:test";
import { setGlobals } from "./globals";
import { describe } from "./session";
import * as ours from "./url";

type Kind = { URL: typeof ours.URL; URLSearchParams: typeof ours.URLSearchParams };
const buns = { URL, URLSearchParams } as unknown as Kind;

const heads = ["http://", "https://", "HTTP:", "http:/", "ws://", "ftp://", "file://", "file:", "file:///", "about:", "data:", "blob:https://", "javascript:",
  "mailto:", "foo://", "foo:/", "foo:", "//", "/", "\\\\", "", "?", "#", " http://", "hush://"];
const hosts = ["example.com", "EXAMPLE.com:80", "a.b:443", "a.b:8080", "u:p@h", "u@h:1", "u:p:q@h@x", "127.1", "0x7f.1", "1.2.3.4.5", "256.1.1.1", "[::1]",
  "[1:2::3:4]:90", "[::ffff:1.2.3.4]", "[1::2::3]", "bücher.de", "日本.jp", "a b", "a%20b", "%41.com", "xn--bcher-kva.de", "", "localhost", "C:", "c|",
  "a_b.c", "h:99999", "h:", "a^b", "-x-"];
const paths = ["", "/", "/a/b", "/a/../b", "/a/./b/", "/%2e%2e/x", "/a b", "/ü?q=ü", "/a\\b", "/x?y=1&z='2'#h h", "?q#f", "#f", "/a//b/..", "/{x}|^`", "/\"<>",
  "/a%zz", "/..", "x y ", "/c:/d", "/a?b?c#d#e", "/;p=1,2", "/\u{1f600}", "/a\tb\n"];
const base = "http://base.org/one/two?x=1#y";
// An address with a scheme of its own reads the same over any base but one of that scheme, so these bases meet only the heads that need one. A host reads the same over any base too.
const otherBases = ["file:///C:/dir/file", "file:///dir/file", "about:blank", "foo://h/p/q", "https://user:pw@base.org:81/z"];
const relativeHeads = ["HTTP:", "http:/", "file:", "foo:", "//", "/", "\\\\", "", "?", "#"];
const fewHosts = ["example.com", "a.b:8080", "u:p@h", "a b", "", "localhost", "C:", "c|", "h:99999"];

// What each side says of the same thing, an error with everything it holds.
function said(read: () => unknown): string {
  try {
    return JSON.stringify(read());
  } catch (error: any) {
    return `${error.name} ${error.code} ${error.message} ${error.input} ${error.base}`;
  }
}
const parts = (url: ours.URL) => [url.href, url.origin, url.protocol, url.username, url.password, url.host, url.hostname, url.port, url.pathname, url.search,
  url.hash, [...url.searchParams]];

function differ<Row>(rows: Iterable<Row>, read: (kind: Kind, row: Row) => unknown): string[] {
  const found: string[] = [];
  for (const row of rows) {
    const [mine, theirs] = [said(() => read(ours, row)), said(() => read(buns, row))];
    if (mine !== theirs) found.push(`${JSON.stringify(row)}\n  bun  ${theirs}\n  ours ${mine}`);
    if (found.length === 20) break;
  }
  return found;
}

test("every address reads as bun's own URL reads it, with and without a base", () => {
  function* rows() {
    const sets = [...[undefined, base].map(over => [over, heads, hosts] as const), ...otherBases.map(over => [over, relativeHeads, fewHosts] as const)];
    for (const [over, begun, named] of sets) for (const head of begun) for (const host of named) for (const path of paths) yield [head + host + path, over] as const;
  }
  expect(differ(rows(), ({ URL }, [input, base]) => parts(new URL(input, base)))).toEqual([]);
});

test("setting a part changes an address as bun's own URL changes it", () => {
  const sets = [["hash", "x y"], ["hash", ""], ["search", "?a=1&b=ü"], ["search", ""], ["pathname", "/q r/?#"], ["pathname", "z"], ["host", "n.org:81"],
    ["hostname", "m.org"], ["port", "8080"], ["port", ""], ["port", "x"], ["protocol", "http"], ["protocol", "foo"], ["username", "a b"], ["password", "p:w"],
    ["href", "https://z.org/1?b=2"], ["href", "nowhere"]] as const;
  const rows = ["https://u:p@a.org:44/p/q?x=1#h", "http://b.org", "https://c.org/?", "file:///C:/a", "foo://h/p", "mailto:a@b"]
    .flatMap(from => sets.map(([part, value]) => ({ from, part, value })));
  expect(differ(rows, ({ URL }, { from, part, value }) => {
    const url = new URL(from);
    void url.searchParams;
    url[part] = value;
    return parts(url);
  })).toEqual([]);
});

test("search params read, change and write as bun's own do, and carry over to their address", () => {
  const texts = ["a=1&b=2", "?x=%20+y", "a&b=&=c&&", "ü=é", "a=%zz&%41=%c3%28", "x=\u{1f600}", "a=1&b=2&a=3", "\ud800=1"];
  expect(differ(texts, ({ URL, URLSearchParams }, text) => {
    const params = new URLSearchParams(text);
    const before = [params.size, params.get("a"), params.getAll("a"), params.has("a", "3"), params.toString()];
    params.append("b", "é &");
    params.set("a", "~'()*");
    params.delete("b", "2");
    params.sort();
    const url = new URL("http://h/?" + text);
    url.searchParams.append("n", "1 2");
    url.searchParams.delete("a");
    return [before, params.toString(), [...params.keys()], [...params.values()], params, url.href];
  })).toEqual([]);
  expect(differ([{ a: "1", b: "x y" }, [["a", "1"], ["a", "2"]]] as (Record<string, string> | [string, string][])[],
    ({ URLSearchParams }, init) => new URLSearchParams(init).toString())).toEqual([]);
});

test("script code finds the agent's own URL and Buffer behind the global names, and a bad address names its line", async () => {
  const { Buffer, URL, URLSearchParams } = globalThis;
  try {
    setGlobals();
    const code = "const url = new URL('/b?x=1', 'http://a');\nreturn [url instanceof globalThis.URL, url.searchParams instanceof URLSearchParams, Buffer.isBuffer(Buffer.from('a')), URL];";
    const { compile } = await import("./edge/bun");
    expect(await compile([], code)()).toEqual([true, true, true, ours.URL]);
    expect(await compile([], "\nnew URL('nowhere');")().catch(describe)).toBe("TypeError: Invalid URL\nat line 2 of the code");
  } finally {
    Object.assign(globalThis, { Buffer, URL, URLSearchParams });
  }
});
