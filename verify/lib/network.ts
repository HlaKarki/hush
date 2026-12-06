// One execute that reads a page's loads through Playwright's network API, for S4. `start` redirects to /hello, and
// `port` has nothing listening.
export function networkCheck(start: string, port: number): string {
  return `
    const seen = [];
    const log = r => { const path = new URL(r.url()).pathname; if (["/redirect", "/hello", "/nothing", "/pic.png"].includes(path) || r.url().includes(":${port}/")) seen.push(r.method() + " " + r.resourceType() + " " + path); };
    page.on("request", log);
    const [doc] = await Promise.all([page.waitForResponse(r => new URL(r.url()).pathname === "/hello"), page.goto(${JSON.stringify(start)})]);
    const hop = doc.request().redirectedFrom();
    const [posted, answered] = await Promise.all([
      page.waitForRequest(r => r.url().endsWith("/nothing") && r.method() === "POST"),
      page.waitForResponse("**/nothing"),
      page.evaluate(() => fetch("/nothing", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ a: 1 }) }).then(() => {}))]);
    const [image] = await Promise.all([page.waitForResponse(r => r.request().resourceType() === "image"),
      page.evaluate(() => { const i = new Image(); i.src = "/pic.png?" + Date.now(); document.body.append(i); })]);
    const [failed] = await Promise.all([page.waitForEvent("requestfailed"), page.evaluate(() => fetch("http://127.0.0.1:${port}/").catch(() => {}))]);
    page.off("request", log);
    return {
      doc: [doc.status(), doc.ok(), doc.request().method(), doc.request().resourceType(), doc.request().isNavigationRequest(), doc.url()],
      hop: [hop?.url() ?? null, (await hop?.response())?.status() ?? null, hop?.redirectedTo() === doc.request()],
      posted: [posted.method(), posted.resourceType(), posted.postDataJSON(), posted.headers()["content-type"] ?? null],
      answered: [answered.status(), answered.ok(), answered.request() === posted],
      image: [image.status(), image.request().resourceType()],
      failed: [failed.url(), failed.resourceType(), typeof failed.failure()?.errorText, await failed.response()],
      seen,
    };`;
}

export function networkSeen(hello: string, port: number) {
  const start = new URL(hello);
  return {
    doc: [200, true, "GET", "document", true, hello],
    hop: [`${start.origin}/redirect?to=/hello`, 302, true],
    posted: ["POST", "fetch", { a: 1 }, "application/json"],
    answered: [404, false, true],
    image: [404, "image"],
    failed: [`http://127.0.0.1:${port}/`, "fetch", "string", null],
    seen: ["GET document /redirect", "GET document /hello", "POST fetch /nothing", "GET image /pic.png", "GET fetch /"],
  };
}
