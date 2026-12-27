// WebKit gives Hush a load's address, method, kind, headers and status but no body and no hold on it, so these mirror only that much of Playwright.
import { MissingError, strict, type Page } from "./page";

export type UrlMatch = string | RegExp | ((url: URL) => boolean);

export const watchInstead = "watch loads with page.on(\"request\"), page.on(\"response\") or page.waitForResponse, and fetch a URL in " +
  "page.evaluate to read its body";

export const noRouting = (what: string) =>
  new MissingError(`${what}() isn't available in Hush's WebKit engine, which can't stop, change or answer a request, so ${watchInstead}`);

type Playwright = { iso: { urlMatches(base: string | undefined, url: string, match: UrlMatch): boolean } };

// Playwright keeps its URL matcher internal, so a Playwright update that moves it fails network.test.ts.
// The bundle takes over 100 ms to load, so it waits for the first match that needs it.
export function urlMatches(match: UrlMatch | undefined, url: string): boolean {
  if (match === undefined) return true;
  const { iso } = require("playwright-core/lib/coreBundle") as Playwright;
  return iso.urlMatches(undefined, url, match);
}

type Headers = Record<string, string>;
const headerList = (headers: Headers) => Object.entries(headers).map(([name, value]) => ({ name, value }));
// Playwright's headers() leaves the cookie headers out and allHeaders() keeps them, so code that prints headers() shows no session cookie.
const cookieHeaders = new Set(["cookie", "cookie2", "set-cookie", "set-cookie2"]);
const withoutCookies = (headers: Headers) => Object.fromEntries(Object.entries(headers).filter(([name]) => !cookieHeaders.has(name)));

class WkRequest {
  readonly proxy: WkRequest;
  res: WkResponse | null = null;
  to: WkRequest | null = null;
  private failed: string | null = null;
  private ended = false;
  private waiting: Array<(response: WkResponse | null) => void> = [];

  constructor(private readonly line: Record<string, any>, readonly page: Page, private readonly from: WkRequest | null) {
    this.proxy = strict(this, "request");
  }

  url(): string { return String(this.line.url ?? ""); }
  method(): string { return String(this.line.method ?? "GET"); }
  resourceType(): string { return String(this.line.resourceType ?? "other"); }
  isNavigationRequest(): boolean { return this.resourceType() === "document"; }
  headers(): Headers { return withoutCookies(this.all()); }
  async allHeaders(): Promise<Headers> { return this.all(); }
  async headersArray() { return headerList(this.all()); }
  async headerValue(name: string): Promise<string | null> { return this.all()[name.toLowerCase()] ?? null; }
  private all(): Headers { return { ...(this.line.headers ?? {}) }; }
  postData(): string | null {
    if (this.line.postDataCut) throw new MissingError("the request's body was over 64 KB, which Hush's WebKit engine doesn't keep, so read what the page sent another way");
    return typeof this.line.postData === "string" ? this.line.postData : null;
  }
  postDataBuffer(): Buffer | null {
    const text = this.postData();
    return text === null ? null : Buffer.from(text);
  }
  postDataJSON(): unknown {
    const text = this.postData();
    if (text === null) return null;
    if ((this.headers()["content-type"] ?? "").includes("application/x-www-form-urlencoded")) return Object.fromEntries(new URLSearchParams(text));
    return JSON.parse(text);
  }
  redirectedFrom(): WkRequest | null { return this.from?.proxy ?? null; }
  redirectedTo(): WkRequest | null { return this.to?.proxy ?? null; }
  failure(): { errorText: string } | null { return this.failed === null ? null : { errorText: this.failed }; }
  serviceWorker() { return null; }
  async response(): Promise<WkResponse | null> {
    if (this.res || this.ended) return this.res?.proxy ?? null;
    return new Promise(resolve => this.waiting.push(resolve));
  }

  answered(response: WkResponse) {
    this.res = response;
    this.settle();
  }

  end(error: string | null) {
    this.failed = error;
    this.ended = true;
    this.res?.end(error);
    this.settle();
  }

  private settle() {
    for (const resolve of this.waiting.splice(0)) resolve(this.res?.proxy ?? null);
  }
}

class WkResponse {
  readonly proxy: WkResponse;
  private ending: { error: string | null } | null = null;
  private waiting: Array<(error: Error | null) => void> = [];

  constructor(private readonly line: Record<string, any>, private readonly req: WkRequest) {
    this.proxy = strict(this, "response");
  }

  url(): string { return String(this.line.url || this.req.url()); }
  status(): number { return Number(this.line.status ?? 0); }
  // NSHTTPURLResponse keeps no reason phrase, and HTTP/2 sends none, so the text is empty as Playwright's is for HTTP/2.
  statusText(): string { return ""; }
  ok(): boolean { const status = this.status(); return status === 0 || (status >= 200 && status <= 299); }
  headers(): Headers { return withoutCookies(this.all()); }
  async allHeaders(): Promise<Headers> { return this.all(); }
  async headersArray() { return headerList(this.all()); }
  async headerValue(name: string): Promise<string | null> { return this.all()[name.toLowerCase()] ?? null; }
  private all(): Headers { return { ...(this.line.headers ?? {}) }; }
  async headerValues(name: string): Promise<string[]> { const value = await this.headerValue(name); return value === null ? [] : [value]; }
  request(): WkRequest { return this.req.proxy; }
  fromServiceWorker(): boolean { return false; }
  async finished(): Promise<Error | null> {
    if (this.ending) return this.ending.error === null ? null : new Error(this.ending.error);
    return new Promise(resolve => this.waiting.push(resolve));
  }
  body(): never { throw this.noBody("body"); }
  text(): never { throw this.noBody("text"); }
  json(): never { throw this.noBody("json"); }

  end(error: string | null) {
    this.ending = { error };
    for (const resolve of this.waiting.splice(0)) resolve(error === null ? null : new Error(error));
  }

  private noBody(method: string) {
    return new MissingError(`response.${method}() isn't available in Hush's WebKit engine, which sees a load's status and headers but not its body, ` +
      "so fetch the URL in page.evaluate to read it");
  }
}

// One page's loads in flight, by the id Hush gives each request, which a redirect hop takes a new one of.
export class Network {
  private open = new Map<string, WkRequest>();

  constructor(private readonly page: Page) {}

  heard(line: Record<string, any>) {
    const id = String(line.id ?? "");
    switch (line.type) {
      case "request": {
        const from = line.from ? this.open.get(String(line.from)) ?? null : null;
        const request = new WkRequest(line, this.page, from);
        if (from) {
          // Playwright ends a redirected request as finished once the next hop starts, so this one ends the same way.
          this.open.delete(String(line.from));
          from.to = request;
          from.end(null);
          this.page.emit("requestfinished", from.proxy);
        }
        this.open.set(id, request);
        this.page.emit("request", request.proxy);
        // A load that never ends, like a long poll the page dropped, would pile up here, so the oldest fails and every wait on it settles.
        if (this.open.size > 2000) {
          const [oldest, dropped] = this.open.entries().next().value!;
          this.open.delete(oldest);
          dropped.end(`Hush stopped tracking this load after ${this.open.size} newer ones started, so its end is unknown`);
          this.page.emit("requestfailed", dropped.proxy);
        }
        break;
      }
      case "response": {
        const request = this.open.get(id);
        if (!request) break;
        const response = new WkResponse(line, request);
        request.answered(response);
        this.page.emit("response", response.proxy);
        break;
      }
      case "requestfinished":
      case "requestfailed": {
        const request = this.open.get(id);
        if (!request) break;
        this.open.delete(id);
        request.end(line.type === "requestfailed" ? String(line.error ?? "failed") : null);
        this.page.emit(line.type, request.proxy);
        break;
      }
    }
  }
}

export const networkEvents = new Set(["request", "response", "requestfinished", "requestfailed"]);
