import { describe, expect, test } from "bun:test";
import { fitted, wrongArguments, type Schema } from "./args";
import { definitions } from "./tools";

const schemaOf = (tool: string): Schema => definitions.find(definition => definition.name === tool)!.inputSchema;
const wrong = (tool: string, args: unknown) => wrongArguments(tool, schemaOf(tool), args);

const right: Record<string, Record<string, unknown>> = {
  spaces_list: {},
  tabs_list: { space: "general", text: "mail", folder: "3fa2c1" },
  history_search: { space: "general", text: "mail", days: 7, limit: 25 },
  space_create: { name: "Reading", from: "new", pinned: false, color: "Teal", icon: "book", sites: ["example.org"] },
  space_update: { space: "general", name: "Home", color: "Red", icon: "", sites: [] },
  space_delete: { space: "general", wait_s: 1 },
  sidebar_add: { space: "general", url: "https://example.org", title: "Example", folder_name: "Work", where: "pinned", folder: "3fa2c1", index: 0 },
  sidebar_update: { space: "general", item: "3fa2c1", name: "", where: "open", folder: "3fa2c1", index: 2 },
  sidebar_remove: { space: "general", items: ["3fa2c1"], wait_s: 600 },
  task_start: { name: "form", space: "general", allow: ["*"], url: "https://example.edu/", take: true },
  task_list: {},
  task_end: { task: "form" },
  execute: { task: "form", code: "return 1", doing: "Counting", timeout_ms: 5000 },
  dialog: { task: "form", accept: false, text: "Sam", page: "p2" },
  handoff: { task: "form", message: "Sign in", wait_s: 1.5 },
  approve: { task: "form", summary: "Send it", ref: "e12", wait_s: 60 },
  snapshot: { task: "form", page: "p1" },
  screenshot: { task: "form", page: "p1", full_page: true, ref: "e3" },
  events: { task: "form" },
};

test("the table covers every tool and every argument it declares", () => {
  expect(Object.fromEntries(definitions.map(({ name, inputSchema }) => [name, Object.keys(inputSchema.properties ?? {})])))
    .toEqual(Object.fromEntries(Object.entries(right).map(([name, args]) => [name, Object.keys(args)])));
  expect(definitions.filter(({ inputSchema }) => inputSchema.additionalProperties !== false)).toEqual([]);
});

describe.each(Object.keys(right))("%s", tool => {
  const schema = schemaOf(tool);
  const args = right[tool]!;

  test("passes with every argument, with only the required ones, and with null for the rest", () => {
    const required = Object.fromEntries((schema.required ?? []).map(name => [name, args[name]]));
    expect(wrong(tool, args)).toBe(null);
    expect(wrong(tool, required)).toBe(null);
    expect(wrong(tool, { ...Object.fromEntries(Object.keys(args).map(name => [name, null])), ...required })).toBe(null);
  });

  test("names an argument of the wrong type, one it doesn't have and one that is missing", () => {
    for (const [name, { type }] of Object.entries(schema.properties ?? {})) {
      expect(wrong(tool, { ...args, [name]: type === "string" ? 5 : "5" })).toStartWith(`${tool}'s ${name} must be `);
    }
    expect(wrong(tool, { ...args, colour: 1 })).toStartWith(`${tool} has no argument colour, it takes `);
    for (const name of schema.required ?? []) {
      const { [name]: _, ...rest } = args;
      expect(wrong(tool, rest)).toStartWith(`${tool} needs ${name}, `);
      expect(wrong(tool, { ...rest, [name]: null })).toStartWith(`${tool} needs ${name}, `);
    }
  });
});

test("the line says what to send instead", () => {
  const run = { task: "form", code: "return 1" };
  expect(wrong("execute", { ...run, timeout_ms: "5000" })).toBe(`execute's timeout_ms must be a number, and it got "5000", so send a number without quotes`);
  expect(wrong("dialog", { task: "form", accept: "true" })).toBe(`dialog's accept must be true or false, and it got "true", so send true or false without quotes`);
  expect(wrong("execute", { ...run, timeout: 5000 })).toBe("execute has no argument timeout, it takes task, code, doing, timeout_ms");
  expect(wrong("spaces_list", { space: "general" })).toBe("spaces_list has no argument space, it takes none");
  expect(wrong("execute", { task: "form", script: "return 1" })).toBe("execute has no argument script, it takes task, code, doing, timeout_ms\n" +
    "execute needs code, a string: An async function body, like: await ref('k7q2e4').fill('hi'); return page.url()");
  expect(wrong("sidebar_add", { space: "general", where: "top" })).toBe(`sidebar_add's where must be one of favorites, pinned, open, and it got "top"`);
  const start = { name: "form", space: "general" };
  expect(wrong("task_start", { ...start, allow: "example.edu" })).toBe(`task_start's allow must be a list like ["example.edu"], and it got "example.edu"`);
  expect(wrong("task_start", { ...start, allow: `["example.edu"]` })).toBe(`task_start's allow must be a list like ["example.edu"], and it got "[\\"example.edu\\"]", so send a list without quotes`);
  expect(wrong("task_start", start)).toStartWith(`task_start needs allow, a list like ["example.edu"]: Where the task's pages may go.`);
  expect(wrong("space_update", { space: "general", sites: "example.edu" })).toBe(`space_update's sites must be a list like ["example.edu"], and it got "example.edu"`);
  expect(wrong("execute", { ...run, constructor: 1 })).toBe("execute has no argument constructor, it takes task, code, doing, timeout_ms");
  expect(wrong("task_start", { name: "form", space: "general", allow: ["example.edu", 5] })).toBe("task_start's allow must be a list where every entry is a string, and entry 1 is 5");
  expect(wrong("execute", ["form"])).toBe(`execute takes its arguments as an object, and it got ["form"]`);
});

test("a saved step's arguments fit the schema: the unknown and the wrong typed go, and a number comes into its range", () => {
  const fit = (tool: string, args: Record<string, unknown>) => fitted(schemaOf(tool), args);
  const run = { task: "form", code: "return 1" };
  for (const [tool, args] of Object.entries(right)) expect(fit(tool, args)).toEqual(args);
  expect(fit("execute", { ...run, description: "Read the title", timeout: 60000, page: "p1", constructor: "x", doing: null, timeout_ms: "60000" })).toEqual(run);
  expect(fit("execute", { ...run, timeout_ms: 2 ** 40 })).toEqual({ ...run, timeout_ms: 2 ** 31 - 1 });
  expect(fit("handoff", { task: "form", message: "Sign in", wait_s: 0 })).toEqual({ task: "form", message: "Sign in", wait_s: 1 });
  expect(fit("task_start", { name: "form", space: "general", allow: ["*"], take: "false" })).toEqual({ name: "form", space: "general", allow: ["*"] });
  expect(fit("sidebar_add", { space: "general", where: "top" })).toEqual({ space: "general", where: "top" });
  // Hush cut an index down to a whole number and read an empty page as the current one, so a replay still does.
  expect(fit("sidebar_add", { space: "general", index: 1.5 })).toEqual({ space: "general", index: 1 });
  expect(fit("snapshot", { task: "form", page: "" })).toEqual({ task: "form" });
});

test("an empty page is refused by name, since it used to read as the current page", () => {
  for (const tool of ["dialog", "snapshot", "screenshot"]) {
    expect(wrong(tool, { ...right[tool], page: "" })).toBe(`${tool}'s page must be a string like "p2", and it got ""`);
  }
});

test("a number outside the range its schema states is named with the range", () => {
  const ask = { task: "form", message: "Sign in" };
  expect(wrong("handoff", { ...ask, wait_s: 0 })).toBe("handoff's wait_s must be 1 to 600, and it got 0");
  expect(wrong("handoff", { ...ask, wait_s: 601 })).toBe("handoff's wait_s must be 1 to 600, and it got 601");
  expect(wrong("history_search", { space: "general", limit: 101 })).toBe("history_search's limit must be 1 to 100, and it got 101");
  for (const [tool, args] of [["sidebar_add", { space: "general" }], ["sidebar_update", { space: "general", item: "3fa2c1" }]] as const) {
    expect(wrong(tool, { ...args, index: -1 })).toBe(`${tool}'s index must be 0 to 10000, and it got -1`);
  }
  const bound = (limits: object) => wrongArguments("dig", { type: "object", properties: { depth: { type: "number", ...limits } } }, { depth: 5 });
  expect(bound({ minimum: 6 })).toBe("dig's depth must be 6 or more, and it got 5");
  expect(bound({ maximum: 4 })).toBe("dig's depth must be 4 or less, and it got 5");
  expect(wrong("sidebar_add", { space: "general", index: 0.5 })).toBe("sidebar_add's index must be a whole number, and it got 0.5");
  expect(wrong("sidebar_add", { space: "general", index: "2" })).toBe(`sidebar_add's index must be a whole number, and it got "2", so send a whole number without quotes`);
  // A timer set past 2^31 ms fires at once, so a limit that long would stop the code as it starts.
  expect(wrong("execute", { task: "form", code: "", timeout_ms: 2 ** 31 })).toBe("execute's timeout_ms must be 1 to 2147483647, and it got 2147483648");
});
