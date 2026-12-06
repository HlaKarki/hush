import type { Drive } from "../types";

const css = `
:root { color-scheme: light; font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; color: #1d2330; }
body { margin: 0; background: #f6f7f9; }
header.bar { display: flex; align-items: center; gap: 16px; padding: 12px 28px; background: #fff; border-bottom: 1px solid #e3e6eb; }
header.bar .brand { font-weight: 650; font-size: 17px; margin-right: auto; }
header.bar a, header.bar button { font: inherit; }
main { max-width: 960px; margin: 24px auto; padding: 0 28px; }
h1 { font-size: 24px; margin: 0 0 16px; }
h2 { font-size: 17px; margin: 24px 0 10px; }
section.card { background: #fff; border: 1px solid #e3e6eb; border-radius: 10px; padding: 16px 20px; margin-bottom: 16px; }
table { width: 100%; border-collapse: collapse; background: #fff; }
th, td { text-align: left; padding: 9px 12px; border-bottom: 1px solid #eceef2; }
th { font-size: 13px; color: #5b6475; font-weight: 600; }
button { font: inherit; padding: 6px 12px; border: 1px solid #c9ced8; border-radius: 6px; background: #fff; cursor: pointer; }
button.primary { background: #2f5bea; border-color: #2f5bea; color: #fff; }
label { display: block; font-weight: 600; margin: 14px 0 4px; }
input, select, textarea { font: inherit; padding: 7px 9px; border: 1px solid #c9ced8; border-radius: 6px; width: 320px; }
.muted { color: #6b7385; }
.spinner { display: inline-block; width: 14px; height: 14px; border: 2px solid #c9ced8; border-top-color: #2f5bea; border-radius: 50%; animation: spin 0.8s linear infinite; vertical-align: -2px; }
@keyframes spin { to { transform: rotate(360deg); } }
`;

export function html(title: string, body: string, script = ""): Response {
  const page = `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${title}</title><style>${css}</style></head>` +
    `<body>${body}${script ? `<script>${script}</script>` : ""}</body></html>`;
  return new Response(page, { headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
}

export function json(data: unknown, status = 200): Response {
  return Response.json(data, { status, headers: { "cache-control": "no-store" } });
}

export function cookie(request: Request, name: string): string | null {
  for (const part of (request.headers.get("cookie") ?? "").split(";")) {
    const [key, ...value] = part.trim().split("=");
    if (key === name) return decodeURIComponent(value.join("="));
  }
  return null;
}

export function stamp(): string {
  return Math.random().toString(36).slice(2, 10);
}

export type Run = (code: string, timeoutMs?: number) => Promise<{ value: any; text: string }>;

export async function solve(drive: Drive, task: string, steps: (run: Run) => Promise<string>): Promise<string> {
  const started = await drive.mcp.tool("task_start", { name: task, space: "general", allow: ["127.0.0.1"] });
  if (started.isError) throw new Error(`task_start ${task}: ${started.text}`);
  try {
    return await steps(async (code, timeoutMs) => {
      const reply = await drive.mcp.tool("execute", { task, code, ...(timeoutMs ? { timeout_ms: timeoutMs } : {}) });
      if (reply.isError) throw new Error(`execute in ${task}: ${reply.text}`);
      return { value: valueOf(reply.text), text: reply.text };
    });
  } finally {
    await drive.mcp.tool("task_end", { task });
  }
}

function valueOf(text: string): any {
  const raw = text.match(/^value: ([\s\S]*?)\npage( p\d+:|: none open)/)?.[1];
  if (raw === undefined) return undefined;
  try {
    return JSON.parse(raw);
  } catch {
    return raw;
  }
}
