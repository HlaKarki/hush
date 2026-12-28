import { URL } from "#edge";

// A finished chat's steps, which Hush saves as a script that replay.ts runs again with no model.
export type RefDesc = { role: string; name: string; nth: number };
export type Step = {
  tool: string;
  args: Record<string, unknown>;
  // A ref this step's snapshot couldn't name is null, and Hush cuts the script before that step.
  refs: Record<string, RefDesc | null>;
  from: string | null;
  to: string | null;
};
export type Script = { id: string; title: string; space: string; created: string; steps: Step[] };

export const actingTools = new Set(["task_start", "execute", "dialog", "handoff", "approve", "task_end"]);

type Line = { role: string; name: string; ref: string };

// An ai-mode line reads `- button "Send" [disabled] [ref=e12]: text`, and the name is a JSON string.
function lines(snapshot: string): Line[] {
  const out: Line[] = [];
  for (const line of snapshot.split("\n")) {
    const head = /^\s*- ([a-z][a-zA-Z]*)( "(?:[^"\\]|\\.)*")?(.*)$/.exec(line);
    if (!head) continue;
    const ref = /\[ref=([^\]\s]+)\]/.exec(head[3]!)?.[1];
    if (!ref) continue;
    let name = "";
    try {
      name = head[2] ? JSON.parse(head[2].slice(1)) : "";
    } catch {
      continue;
    }
    out.push({ role: head[1]!, name, ref });
  }
  return out;
}

export function describeRef(snapshot: string, id: string): RefDesc | null {
  const all = lines(snapshot);
  const at = all.findIndex(line => line.ref === id);
  if (at < 0) return null;
  const { role, name } = all[at]!;
  const nth = all.slice(0, at).filter(line => line.role === role && line.name === name).length;
  return { role, name, nth };
}

export function findRef(snapshot: string, want: RefDesc): string | null {
  return lines(snapshot).filter(line => line.role === want.role && line.name === want.name)[want.nth]?.ref ?? null;
}

export function samePlace(a: string | null, b: string | null): boolean {
  if (a === null || b === null) return false;
  try {
    const [x, y] = [new URL(a), new URL(b)];
    return x.origin === y.origin && x.pathname === y.pathname;
  } catch {
    return false;
  }
}

// Task names cap at 64 characters, so a long name gives up its end to the suffix.
export function replayName(task: string, run: string): string {
  const suffix = `-replay${run.replace(/^ask:/, "")}`;
  return task.slice(0, 64 - suffix.length) + suffix;
}
