// The parts of JSON Schema the tools' inputSchemas use.
export type Schema = {
  type: string;
  description?: string;
  enum?: string[];
  minimum?: number;
  maximum?: number;
  items?: Schema;
  properties?: Record<string, Schema>;
  required?: string[];
};

// Every argument of a tool call that its schema refuses, one line each, or null when the call is good.
export function wrongArguments(tool: string, schema: Schema, args: unknown): string | null {
  if (kindOf(args) !== "object") return `${tool} takes its arguments as an object, and it got ${shown(args)}`;
  const given = args as Record<string, unknown>;
  const known = schema.properties ?? {};
  const lines: string[] = [];
  for (const [name, value] of Object.entries(given)) {
    // A client that fills in every argument sends null for one it leaves out.
    if (value === undefined || value === null) continue;
    const want = known[name];
    if (!want) {
      const names = Object.keys(known);
      lines.push(`${tool} has no argument ${name}, ${names.length ? `it takes ${names.join(", ")}` : "it takes none"}`);
      continue;
    }
    const wrong = mismatch(want, value);
    if (wrong) lines.push(`${tool}'s ${name} must be ${wrong}`);
  }
  for (const name of schema.required ?? []) {
    if (given[name] !== undefined && given[name] !== null) continue;
    const { description } = known[name]!;
    lines.push(`${tool} needs ${name}, ${kinds[known[name]!.type]}${description ? `: ${description}` : ""}`);
  }
  return lines.length ? lines.join("\n") : null;
}

export function fitted(schema: Schema, args: Record<string, unknown>): Record<string, unknown> {
  const known = schema.properties ?? {};
  return Object.fromEntries(Object.entries(args).flatMap(([name, value]) => {
    const want = Object.hasOwn(known, name) ? known[name]! : undefined;
    if (kindOf(value) !== want?.type) return [];
    return [[name, want.type === "number" ? Math.min(want.maximum ?? Infinity, Math.max(want.minimum ?? -Infinity, value as number)) : value]];
  }));
}

const kinds: Record<string, string> = { string: "a string", number: "a number", boolean: "true or false", array: "a list", object: "an object" };

function mismatch(want: Schema, value: unknown): string | null {
  const got = kindOf(value);
  if (got !== want.type) {
    // Models often quote a number or a boolean, and the fix is only to drop the quotes.
    const quoted = got === "string" && (want.type === "number" || want.type === "boolean");
    return `${kinds[want.type]}, and it got ${shown(value)}${quoted ? `, so send ${kinds[want.type]} without quotes` : ""}`;
  }
  if (want.enum && !want.enum.includes(value as string)) return `one of ${want.enum.join(", ")}, and it got ${shown(value)}`;
  if (want.minimum !== undefined && (value as number) < want.minimum || want.maximum !== undefined && (value as number) > want.maximum) {
    return `${want.minimum} to ${want.maximum}, and it got ${shown(value)}`;
  }
  const { items } = want;
  if (!items) return null;
  const at = (value as unknown[]).findIndex(item => mismatch(items, item) !== null);
  return at < 0 ? null : `a list where every entry is ${kinds[items.type]}, and entry ${at} is ${shown((value as unknown[])[at])}`;
}

function kindOf(value: unknown): string {
  if (value === null) return "null";
  if (Array.isArray(value)) return "array";
  return typeof value === "number" && !Number.isFinite(value) ? "not a number" : typeof value;
}

function shown(value: unknown): string {
  const text = typeof value === "number" ? String(value) : JSON.stringify(value) ?? String(value);
  return text.length > 60 ? `${text.slice(0, 60)}...` : text;
}
