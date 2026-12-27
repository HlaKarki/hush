export type Schema = {
  type: string;
  description?: string;
  enum?: string[];
  minimum?: number;
  maximum?: number;
  minLength?: number;
  items?: Schema;
  examples?: unknown[];
  properties?: Record<string, Schema>;
  required?: string[];
  additionalProperties?: false;
};

export function wrongArguments(tool: string, schema: Schema, args: unknown): string | null {
  if (kindOf(args) !== "object") return `${tool} takes its arguments as an object, and it got ${shown(args)}`;
  const given = args as Record<string, unknown>;
  const lines: string[] = [];
  for (const [name, value] of Object.entries(given)) {
    // A client that fills in every argument sends null for one it leaves out.
    if (value === undefined || value === null) continue;
    const want = argument(schema, name);
    if (!want) {
      const names = Object.keys(schema.properties ?? {});
      lines.push(`${tool} has no argument ${name}, ${names.length ? `it takes ${names.join(", ")}` : "it takes none"}`);
      continue;
    }
    const wrong = mismatch(want, value);
    if (wrong) lines.push(`${tool}'s ${name} must be ${wrong}`);
  }
  for (const name of schema.required ?? []) {
    if (given[name] !== undefined && given[name] !== null) continue;
    const want = argument(schema, name)!;
    lines.push(`${tool} needs ${name}, ${kind(want)}${want.description ? `: ${want.description}` : ""}`);
  }
  return lines.length ? lines.join("\n") : null;
}

export function fitted(schema: Schema, args: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(args).flatMap(([name, value]) => {
    const want = argument(schema, name);
    if (!want || kindOf(value) !== jsType(want) || tooShort(want, value)) return [];
    if (jsType(want) !== "number") return [[name, value]];
    const inside = Math.min(want.maximum ?? Infinity, Math.max(want.minimum ?? -Infinity, value as number));
    return [[name, want.type === "integer" ? Math.trunc(inside) : inside]];
  }));
}

const jsType = ({ type }: Schema) => type === "integer" ? "number" : type;
const tooShort = ({ minLength = 0 }: Schema, value: unknown) => typeof value === "string" && value.length < minLength;

function argument({ properties = {} }: Schema, name: string): Schema | undefined {
  return Object.hasOwn(properties, name) ? properties[name] : undefined;
}

const kinds: Record<string, string> = { string: "a string", number: "a number", integer: "a whole number", boolean: "true or false", array: "a list", object: "an object" };
const kind = ({ type, examples }: Schema) => kinds[type] + (examples ? ` like ${JSON.stringify(examples[0])}` : "");

function mismatch(want: Schema, value: unknown): string | null {
  const got = kindOf(value);
  if (got !== jsType(want) || tooShort(want, value) || (want.type === "integer" && !Number.isInteger(value))) {
    // Models often quote a number, a boolean or a list, and the fix is only to drop the quotes.
    const quoted = got === "string" && (jsType(want) === "number" || want.type === "boolean" || (want.type === "array" && (value as string).trim().startsWith("[")));
    return `${kind(want)}, and it got ${shown(value)}${quoted ? `, so send ${kinds[want.type]} without quotes` : ""}`;
  }
  if (want.enum && !want.enum.includes(value as string)) return `one of ${want.enum.join(", ")}, and it got ${shown(value)}`;
  const { minimum, maximum, items } = want;
  if ((minimum !== undefined && (value as number) < minimum) || (maximum !== undefined && (value as number) > maximum)) {
    return `${minimum === undefined ? `${maximum} or less` : maximum === undefined ? `${minimum} or more` : `${minimum} to ${maximum}`}, and it got ${shown(value)}`;
  }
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
