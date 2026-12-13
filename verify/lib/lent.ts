import { expect } from "bun:test";
import type { Hush } from "./hush";
import type { Mcp } from "./mcp";
import { center, row } from "./sidebar";

// Lends the shown tab with Cmd+Shift+L, lets Claude act on it, and returns the lend's name.
export async function lendShownToAct(hush: Hush): Promise<string> {
  let s = await hush.state();
  const before = s.lends.length;
  await hush.key("l", "cmd", "shift");
  s = await hush.waitFor("the lend", s => s.lends.length === before + 1);
  const tab = s.tabs.general.active;
  await hush.menu(...center(row(s, tab).frame), "Allow Claude to Act");
  s = await hush.waitFor("actions on", s => s.lends.some((l: any) => l.tab === tab && l.mode === "actions"));
  return s.lends.find((l: any) => l.tab === tab).name;
}

export async function agentClick(mcp: Mcp, name: string, selector: string) {
  const ran = await mcp.tool("execute", { task: name, code: `await page.click(${JSON.stringify(selector)}); return true` });
  expect(ran.isError).toBe(false);
}
