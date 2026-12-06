import { expect, test } from "bun:test";
import { describeRef, findRef, replayName, samePlace } from "./script";

// A real ai-mode snapshot from Playwright's ariaSnapshot, cut down.
const page = `- generic [active] [ref=e1]:
  - heading "To do" [level=1] [ref=e2]
  - list [ref=e3]:
    - listitem [ref=e4]:
      - text: milk
      - button "Remove" [ref=e5]
    - listitem [ref=e6]:
      - text: eggs
      - button "Remove" [ref=e7]
  - textbox "New item" [ref=e8]:
    - /placeholder: Item
  - button "Add" [ref=e9]
  - textbox "Note \\"quoted\\"" [ref=e11]
  - button "a [ref=e2] b" [ref=e12]
  - checkbox "Done" [checked] [ref=e13]: x
  - button [ref=e16]`;

test("describeRef names a ref by its role, its name and its place among the same", () => {
  expect(describeRef(page, "e9")).toEqual({ role: "button", name: "Add", nth: 0 });
  expect(describeRef(page, "e7")).toEqual({ role: "button", name: "Remove", nth: 1 });
  expect(describeRef(page, "e11")).toEqual({ role: "textbox", name: 'Note "quoted"', nth: 0 });
  expect(describeRef(page, "e13")).toEqual({ role: "checkbox", name: "Done", nth: 0 });
  expect(describeRef(page, "e16")).toEqual({ role: "button", name: "", nth: 0 });
  expect(describeRef(page, "e12")).toEqual({ role: "button", name: "a [ref=e2] b", nth: 0 });
  expect(describeRef(page, "e99")).toBeNull();
});

test("findRef finds the same control in a later snapshot, or nothing once it's gone", () => {
  const later = `- generic [ref=e1]:
  - list [ref=e2]:
    - listitem [ref=e3]:
      - button "Remove" [ref=e4]
    - listitem [ref=e5]:
      - button "Remove" [ref=e6]
  - button "Add" [ref=e7]`;
  expect(findRef(later, { role: "button", name: "Add", nth: 0 })).toBe("e7");
  expect(findRef(later, { role: "button", name: "Remove", nth: 1 })).toBe("e6");
  expect(findRef(later, { role: "button", name: "Remove", nth: 2 })).toBeNull();
  expect(findRef(later.replace('"Add"', '"Add item"'), { role: "button", name: "Add", nth: 0 })).toBeNull();
  expect(findRef(page, describeRef(page, "e12")!)).toBe("e12");
});

test("samePlace compares origin and path and nothing else", () => {
  expect(samePlace("http://127.0.0.1:8080/todo?x=1#top", "http://127.0.0.1:8080/todo")).toBe(true);
  expect(samePlace("http://127.0.0.1:8080/todo", "http://127.0.0.1:8080/login")).toBe(false);
  expect(samePlace("http://127.0.0.1:8080/todo", "http://127.0.0.1:9090/todo")).toBe(false);
  expect(samePlace("about:blank", "about:blank")).toBe(true);
  expect(samePlace(null, "http://127.0.0.1:8080/todo")).toBe(false);
  expect(samePlace("not a url", "not a url")).toBe(false);
});

test("replayName gives each chat's replay its own task name that still fits", () => {
  expect(replayName("todo", "ask:3")).toBe("todo-replay3");
  const long = "a".repeat(64);
  expect(replayName(long, "ask:12")).toBe(`${"a".repeat(55)}-replay12`);
  expect(replayName(long, "ask:12")).toMatch(/^[a-z0-9][a-z0-9_-]{0,63}$/);
});
