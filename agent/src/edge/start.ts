// How bun runs the agent: as an MCP server on stdin and stdout, or once over a saved script.
import { readFileSync } from "node:fs";
import { setGlobals } from "../globals";
import { HushLink } from "../link";
import { play } from "../player";
import { Server } from "../serve";
import { Tools } from "../tools";
import { config, log } from "./bun";
import { encode } from "./encode";

const print = (line: object, printed?: () => void) => void process.stdout.write(encode(line) + "\n", printed);

// A stray rejection from page code never ends the process.
function outlive(name: string) {
  process.on("unhandledRejection", error => log(`${name}:`, error));
  process.on("uncaughtException", error => log(`${name}:`, error));
}

export function startServer() {
  setGlobals();
  outlive("hush-agent");
  const server = new Server(new Tools(new HushLink()), message => print(message));
  // Bun's readline also splits on U+2028, which can sit inside a JSON string, so lines are split on \n here.
  let rest = "";
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk: string) => {
    const lines = (rest + chunk).split("\n");
    rest = lines.pop()!;
    for (const line of lines) server.line(line);
  });
  process.stdin.on("end", async () => {
    await server.close();
    process.exit(0);
  });
}

export async function startReplay() {
  setGlobals();
  outlive("hush-replay");
  await play(() => readFileSync(process.env.HUSH_SCRIPT ?? "", "utf8"), config.run ?? "ask:0", line => new Promise(done => print(line, done)));
  process.exit(0);
}
