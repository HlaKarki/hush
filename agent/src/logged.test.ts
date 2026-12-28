import { expect, test } from "bun:test";
import { Logged } from "./logged";

test("the newest lines stay within 200,000 characters with their line ends, also when the lines are empty", () => {
  for (const line of ["", "x".repeat(99)]) {
    const logged = new Logged(), room = 200_000 / (line.length + 1);
    for (let i = 0; i < room + 5; i++) logged.add(line);
    const { text, count } = logged.take();
    expect(count).toBe(room + 5);
    expect(text).toBe(`(5 earlier lines left out)\n${Array(room).fill(line).join("\n")}`);
  }
  const logged = new Logged();
  logged.add("x".repeat(300_000));
  expect(logged.take().text).toBe("x".repeat(199_999));
});
