import { expect, test } from "bun:test";
import { inspect } from "node:util";
import { Secrets, scrub } from "./secrets";

test("a password in a snapshot line comes back hidden", () => {
  expect(scrub(`- textbox "Password" [ref=e7]: s4-pass-Zq81`, ["s4-pass-Zq81"])).toBe(`- textbox "Password" [ref=e7]: (hidden password)`);
});

test("a password inside JSON, a URL or a form body comes back hidden", () => {
  const secret = `p"a\\ss w&rd!`;
  expect(scrub(JSON.stringify({ value: secret }), [secret])).toBe(`{"value":"(hidden password)"}`);
  expect(scrub(`url: http://127.0.0.1/hello?password=${encodeURIComponent(secret)}`, [secret])).toBe("url: http://127.0.0.1/hello?password=(hidden password)");
  expect(scrub(new URLSearchParams({ user: "s4-user", password: secret }).toString(), [secret])).toBe("user=s4-user&password=(hidden password)");
});

test("a password inside an object that console prints comes back hidden, whatever quotes it holds", () => {
  for (const secret of [`p'a"s\`s`, `p'a"s\${x}`, `p"a\\ss`, `p'a"\\ss`, `p'a\\ss`, "pa\tss", "pa\u0001\u007fss"]) {
    expect(scrub(inspect({ value: secret }), [secret])).toMatch(/^{ value: (['"\`])\(hidden password\)\1 }$/);
  }
});

test("the longer of two overlapping passwords is hidden whole", () => {
  expect(scrub("abcdefgh and abcd", ["abcd", "abcdefgh"])).toBe("(hidden password) and (hidden password)");
});

test("values under 4 characters stay, so ordinary words aren't blanked", () => {
  expect(scrub("the cat sat", ["cat"])).toBe("the cat sat");
  const secrets = new Secrets();
  secrets.add(["cat", "longer-one"]);
  expect(secrets.scrub("cat and longer-one")).toBe("cat and (hidden password)");
});

test("the set keeps the newest 500 passwords", () => {
  const secrets = new Secrets();
  secrets.add(Array.from({ length: 501 }, (_, i) => `secret-${i}`));
  expect(secrets.scrub("secret-0 secret-500")).toBe("secret-0 (hidden password)");
});
