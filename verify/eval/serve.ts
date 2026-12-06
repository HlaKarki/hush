import type { Handler, Job, Verdict } from "./types";

export type Site = { origin: string; others: string[]; verdict(): Verdict; stop(): void };

export function serveJob(job: Job): Site {
  let routes: Record<string, Handler> = {};
  const fetch = async (request: Request) => {
    const url = new URL(request.url);
    const handler = routes[url.pathname];
    return handler ? handler(request, url) : new Response("not found", { status: 404 });
  };
  const servers = Array.from({ length: 1 + (job.origins ?? 0) }, () => Bun.serve({ port: 0, hostname: "127.0.0.1", fetch }));
  const [origin, ...others] = servers.map(server => `http://127.0.0.1:${server.port}`);
  const served = job.serve(origin!, others);
  routes = served.routes;
  return { origin: origin!, others, verdict: () => served.verdict(), stop: () => servers.forEach(server => void server.stop(true)) };
}
