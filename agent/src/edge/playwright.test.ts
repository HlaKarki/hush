import { expect, test } from "bun:test";
import { installedBundle, pageSource, urlMatcher } from "./playwright";

const { text, version } = installedBundle();
const matcherMark = "\n// packages/isomorphic/urlMatch.ts\n";
const sourceMark = "\n// packages/playwright-core/src/generated/injectedScriptSource.ts\n";

function changed(from: string, to: string) {
  expect(text).toContain(from);
  return { text: text.replaceAll(from, () => to), version: "9.9.9" };
}

const matcherFails = (from: string, to: string) => expect(() => urlMatcher(changed(from, to)));
const matcherError = (missing: string) => `playwright-core 9.9.9 doesn't hold its URL matcher the way Hush reads it: ${missing}`;
const sourceFails = (from: string, to: string) => expect(() => pageSource(changed(from, to)));
const sourceError = (missing: string) => `playwright-core 9.9.9 doesn't hold the script Hush runs in every page the way Hush reads it: ${missing}`;

test("a Playwright whose URL matcher moved, doubled or lost its end says so with its version", () => {
  matcherFails(matcherMark, "\n// packages/isomorphic/match.ts\n").toThrow(matcherError("it has 0 parts named packages/isomorphic/urlMatch.ts"));
  matcherFails(matcherMark, matcherMark + matcherMark).toThrow(matcherError("it has 2 parts named packages/isomorphic/urlMatch.ts"));
  expect(() => urlMatcher({ text: text.slice(0, text.indexOf(matcherMark) + 200), version: "9.9.9" }))
    .toThrow(matcherError("nothing marks the end of packages/isomorphic/urlMatch.ts"));
});

test("a Playwright that renamed what the URL matcher needs says which name is missing", () => {
  matcherFails("init_urlMatch", "init_match").toThrow(matcherError("init_urlMatch is not defined"));
  matcherFails("function urlMatches(", "function matchesUrl(").toThrow(matcherError("urlMatches is not defined"));
  matcherFails("function urlMatches(", "var urlMatches = 1; function matchesUrl(").toThrow(matcherError("urlMatches is not a function"));
  matcherFails("return globToRegexPattern(glob);", "return lowered(globToRegexPattern(glob));").toThrow(matcherError("lowered is not defined"));
  matcherFails("return match.test(url2.href);", "return tested(match, url2);").toThrow(matcherError("tested is not defined"));
  matcherFails("return match(url2);", "return;").toThrow(matcherError("urlMatches gives no answer for"));
});

test("a Playwright that moved or changed its page script says what is missing", () => {
  sourceFails(sourceMark, "\n// packages/injected/source.ts\n").toThrow(sourceError("it has 0 parts named packages/playwright-core/src/generated/injectedScriptSource.ts"));
  sourceFails(sourceMark, sourceMark + sourceMark).toThrow(sourceError("it has 2 parts named packages/playwright-core/src/generated/injectedScriptSource.ts"));
  sourceFails(sourceMark, `${sourceMark}var source99;\n`).toThrow(sourceError("it has 2 source variables"));
  sourceFails("init_injectedScriptSource", "init_source").toThrow(sourceError("init_injectedScriptSource is not defined"));
  sourceFails("InjectedScript: () => InjectedScript", "Injected: () => Injected").toThrow(sourceError("its source has no InjectedScript"));
  sourceFails("_lastAriaSnapshotForQuery) == null", "_lastSnapshot) == null").toThrow(sourceError("its source looks a ref up another way"));
});

test("the installed Playwright gives both", () => {
  expect(version).toMatch(/^\d+\.\d+\.\d+/);
  expect(pageSource()).toContain("var InjectedScript = class {");
  expect(urlMatcher()(undefined, "http://a/b", "**/b")).toBe(true);
});
