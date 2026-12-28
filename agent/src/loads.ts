import { URL } from "#edge";
import { shownURL } from "./urls";

export type FailedLoad = { method: string; url: string; status?: number; error?: string; kind: string; count: number; ago: number };

export function failedLoads(reply: unknown): FailedLoad[] {
  if (!Array.isArray(reply)) return [];
  return reply.filter((row): row is FailedLoad => typeof row === "object" && row !== null
    && typeof row.method === "string" && typeof row.url === "string" && typeof row.kind === "string"
    && typeof row.count === "number" && typeof row.ago === "number"
    && (typeof row.status === "number" || typeof row.error === "string"));
}

const shownLoads = 3;

export function failedLine(failed: FailedLoad[], pageURL: string): string | null {
  if (!failed.length) return null;
  const parts = failed.slice(0, shownLoads).map(load => {
    const outcome = load.status !== undefined ? String(load.status) : `"${(load.error ?? "").replace(/\.$/, "")}"`;
    const when = `${Math.round(load.ago)} s ago`;
    return `${load.method} ${where(load.url, pageURL)} ${outcome} (${load.count > 1 ? `${load.count} times, ${when}` : when})`;
  });
  if (failed.length > shownLoads) parts.push(`and ${failed.length - shownLoads} more`);
  return `failed loads: ${parts.join(", ")}, so what the page shows may be missing data`;
}

function where(url: string, pageURL: string): string {
  const target = parse(url);
  if (!target) return shownURL(url);
  if (target.origin !== "null" && target.origin === parse(pageURL)?.origin) return shownURL(target.pathname + target.search);
  return shownURL(target.host + target.pathname);
}

function parse(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}
