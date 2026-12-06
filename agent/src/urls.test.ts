import { expect, test } from "bun:test";
import { shownURL } from "./urls";

test("a URL with no secret and no long value prints as it is, encoding and all", () => {
  for (const url of [
    "https://shop.example.com/browse/product.do?pid=1000000001&vid=1&nav=menu%3AMEN%3AMEN%27S+CLOTHING%3ASweaters",
    "https://x.com/i/bookmarks",
    "about:blank",
    "https://example.com/?q=a&&flag&x=",
    "https://example.com/#section-2",
    "not a url",
  ]) expect(shownURL(url)).toBe(url);
});

test("sign-in values in the query and the fragment print as …, whatever their case", () => {
  expect(shownURL("https://accounts.google.com/o/oauth2/auth?client_id=abc.apps&state=Xy12&code=4%2F0Ab&scope=email"))
    .toBe("https://accounts.google.com/o/oauth2/auth?client_id=abc.apps&state=…&code=…&scope=email");
  expect(shownURL("https://app.example/cb#access_token=eyJhb.c.d&token_type=Bearer&ID_TOKEN=eyJ"))
    .toBe("https://app.example/cb#access_token=…&token_type=Bearer&ID_TOKEN=…");
  expect(shownURL("https://sso.example.edu/idp/SSO?SAMLRequest=fZJdb&RelayState=ss%3Amem"))
    .toBe("https://sso.example.edu/idp/SSO?SAMLRequest=…&RelayState=…");
  expect(shownURL("https://bucket.s3.amazonaws.com/f.pdf?X-Amz-Credential=AK%2F1&X-Amz-Signature=9f&X-Amz-Expires=300"))
    .toBe("https://bucket.s3.amazonaws.com/f.pdf?X-Amz-Credential=…&X-Amz-Signature=…&X-Amz-Expires=300");
});

test("any value past 100 characters prints as …, and an empty secret stays empty", () => {
  const long = "a".repeat(101);
  expect(shownURL(`https://login.example/?continue=${long}&hl=en&state=`)).toBe("https://login.example/?continue=…&hl=en&state=");
  expect(shownURL(`https://login.example/?keep=${"a".repeat(100)}`)).toBe(`https://login.example/?keep=${"a".repeat(100)}`);
});
