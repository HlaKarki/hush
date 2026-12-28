// How bun runs the agent: as an MCP server on stdin and stdout, or once over a saved script.
import { readFileSync } from "node:fs";
import { setGlobals } from "../globals";
import { HushLink } from "../link";
import { Logged } from "../logged";
import { play } from "../player";
import { Server } from "../serve";
import { Tools } from "../tools";
import { config } from "./bun";
import { setConsole } from "./console";
import { encode } from "./encode";

const print = (line: object, printed?: () => void) => void process.stdout.write(encode(line) + "\n", printed);

// A stray rejection from page code never ends the process. Its error can quote the page, so it waits with what the code logs.
function ready(name: string): Logged {
  const logged = new Logged();
  setGlobals();
  setConsole(logged);
  process.on("unhandledRejection", error => console.error(`${name}:`, error));
  process.on("uncaughtException", error => console.error(`${name}:`, error));
  return logged;
}

export function startServer() {
  const server = new Server(new Tools(new HushLink(), { logged: ready("hush-agent") }), message => print(message));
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
  const logged = ready("hush-replay");
  await play(() => readFileSync(process.env.HUSH_SCRIPT ?? "", "utf8"), config.run ?? "ask:0", line => new Promise(done => print(line, done)), logged);
  process.exit(0);
}
