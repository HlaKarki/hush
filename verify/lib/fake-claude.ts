// Stands in for claude -p in S49. It writes its argv into its working folder, then acts out the job's first word:
// say answers, with a typed \n as a line break, task starts a task through the hush server Hush configured and waits,
// and anything else exits 3. flaky <n> exits 3 before init the first n times in its folder, the way a claude that
// can't start names no session, then answers Worked.
// task <name> handoff also asks the user for a handoff once the test writes a go file, so the test sees the row before it,
// and says Signed in after the next go file, so the test reads the step the user's answer wrote.
// todo <url> adds milk on the to-do page by its refs, asks the user's OK on Send, and answers once the user clicks it, so S50
// has a finished chat with steps to replay. A prompt that starts "A saved script" is a broken replay's pickup: it takes
// back the first task the prompt lists, adds milk with whichever button reads Add, and asks the user's OK on Send.
// drive works in the tab the user lent the chat, by the lend's name in the prompt, and holds for a go file between steps so
// the test reads each state: it adds milk, asks the user's OK on Send, then tries one more act and answers with what Hush
// said. drive stay adds milk and waits for Stop. drive twice asks the user's OK, writes the answer to reject.json, asks again
// after a go file and waits for Stop. drive late lets the OK's wait run out and asks again after a go file. drive frame asks the user's OK on the Pay button inside the page's frame and answers once the user clicks it.
// drive run <code> runs the code on whatever page the tab shows and waits for Stop.
// read reads each tab the user added to the chat, by the lends the prompt lists, one per go file, writes what it read to
// read.json, then tries to act in the first and answers after one more go file.
// With --include-partial-messages, the text streams first, and say holds at each ⏸ (U+23F8) until the test writes a go
// file, which it then removes, so the test can read a half-written answer. The answer leaves the markers out.
import { dlopen } from "bun:ffi";
import { createWriteStream, existsSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";

// A test polls these files, so each lands whole by a rename and a read never finds one half-written.
const put = (name: string, text: string) => {
  writeFileSync(name + ".part", text);
  renameSync(name + ".part", name);
};

// macOS opens Hush's guarded profile folder to whatever it holds Hush responsible for, so the test reads who answers for this process.
const { responsibility_get_pid_responsible_for_pid: responsible } = dlopen("/usr/lib/libSystem.B.dylib", {
  responsibility_get_pid_responsible_for_pid: { args: ["i32"], returns: "i32" },
}).symbols;

const argv = process.argv.slice(2);
const after = (flag: string) => argv[argv.indexOf(flag) + 1];
put("argv.json", JSON.stringify({
  argv, pid: process.pid, responsible: responsible(process.pid), env: { MCP_TOOL_TIMEOUT: process.env.MCP_TOOL_TIMEOUT ?? null },
}));
const emit = (line: object) => process.stdout.write(JSON.stringify(line) + "\n");
const [verb, ...words] = after("--").split(" ");

// Real claude names the full model in init, so an alias the card offers comes back as its newest model.
const model = argv.includes("--model") ? ({ sonnet: "claude-sonnet-5-5" }[after("--model")] ?? after("--model")) : undefined;
const session = argv.includes("--resume") ? after("--resume") : after("--session-id");
if (verb === "flaky") {
  const flaked = existsSync("flaked") ? Number(readFileSync("flaked", "utf8")) : 0;
  if (flaked < Number(words[0])) {
    writeFileSync("flaked", String(flaked + 1));
    await new Promise(done => process.stderr.write("fake claude: no luck\n", done));
    process.exit(3);
  }
}
emit({ type: "system", subtype: "init", session_id: session, model });
if (verb === "say") {
  const text = await say(words.join(" ").replaceAll("\\n", "\n"));
  emit({ type: "result", subtype: "success", is_error: false, result: text, total_cost_usd: 0.01, duration_ms: 2400 });
} else if (verb === "flaky") {
  emit({ type: "result", subtype: "success", is_error: false, result: await say("Worked"), total_cost_usd: 0.01, duration_ms: 900 });
} else if (verb === "task") {
  await hold(words[0], words[1] === "handoff");
} else if (verb === "todo") {
  await todo(words[0]!);
} else if (verb === "drive") {
  await drive(words[0]);
} else if (verb === "read") {
  await read();
} else if (after("--").startsWith("A saved script")) {
  await pickUp(after("--"));
} else {
  process.stderr.write("fake claude: no luck\n");
  process.exitCode = 3;
}

async function say(typed: string) {
  const parts = typed.split("\u23F8");
  const text = parts.join("");
  const said = { type: "assistant", message: { content: [{ type: "text", text }] } };
  if (!argv.includes("--include-partial-messages")) {
    emit(said);
    return text;
  }
  // Real claude sends the whole text as an assistant event before the message's end, so the fake keeps that order.
  const stream = (event: object) => emit({ type: "stream_event", event, parent_tool_use_id: null, session_id: session });
  const write = (part: string) => {
    const pieces = part.split(/(?<= )/).filter(Boolean);
    for (let at = 0; at < pieces.length; at += 3) {
      stream({ type: "content_block_delta", index: 0, delta: { type: "text_delta", text: pieces.slice(at, at + 3).join("") } });
    }
  };
  stream({ type: "message_start", message: { role: "assistant", content: [] } });
  stream({ type: "content_block_start", index: 0, content_block: { type: "text", text: "" } });
  for (const [at, part] of parts.entries()) {
    if (at > 0) {
      while (!existsSync("go")) await Bun.sleep(50);
      rmSync("go");
    }
    write(part);
  }
  emit(said);
  stream({ type: "content_block_stop", index: 0 });
  stream({ type: "message_stop" });
  return text;
}

async function connect() {
  const server = JSON.parse(after("--mcp-config")).mcpServers.hush;
  const agent = Bun.spawn([server.command, ...server.args], {
    stdin: "pipe", stdout: "pipe", stderr: "pipe", env: { ...process.env, ...server.env },
  });
  const log = createWriteStream("hush-agent.log");
  void agent.stderr.pipeTo(new WritableStream({ write: chunk => void log.write(chunk) }));
  const replies = new Map<number, (message: any) => void>();
  void (async () => {
    let buffer = "";
    for await (const chunk of agent.stdout) {
      buffer += new TextDecoder().decode(chunk);
      for (let at = buffer.indexOf("\n"); at >= 0; at = buffer.indexOf("\n")) {
        const message = JSON.parse(buffer.slice(0, at));
        buffer = buffer.slice(at + 1);
        replies.get(message.id)?.(message);
      }
    }
  })();
  let id = 0;
  const send = (message: object) => {
    agent.stdin.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\n");
    agent.stdin.flush();
  };
  const request = (method: string, params: object) => new Promise<any>(resolve => {
    replies.set(++id, resolve);
    send({ id, method, params });
  });
  await request("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "fake-claude", version: "1" } });
  send({ method: "notifications/initialized" });
  // Real claude names each tool call and sends its result back as a user line, which is how Hush ties the user's answer to an ask.
  let calls = 0;
  const use = async (name: string, input: object) => {
    const call = `toolu_fake_${++calls}`;
    emit({ type: "assistant", message: { content: [{ type: "tool_use", id: call, name: `mcp__hush__${name}`, input }] } });
    const reply = await request("tools/call", { name, arguments: input });
    const content = (reply.result?.content ?? []).filter((block: any) => block.type === "text");
    emit({ type: "user", message: { role: "user", content: [{ tool_use_id: call, type: "tool_result", content, is_error: reply.result?.isError === true }] },
           parent_tool_use_id: null, session_id: session });
    return reply;
  };
  return { agent, request, use };
}

async function todo(url: string) {
  await acts(async (call, refOf) => {
    await call("task_start", { name: "todo", space: "General", allow: ["127.0.0.1"] });
    const page = await call("execute", { task: "todo", code: `await page.goto(${JSON.stringify(url)})` });
    await call("execute", { task: "todo", code: `await ref("${refOf(page, 'textbox "Item"')}").fill("milk"); await ref("${refOf(page, 'button "Add"')}").click()` });
    return "todo";
  });
}

async function pickUp(prompt: string) {
  const [, name, space] = /^- (\S+) in the (\S+) Space, on /m.exec(prompt)!;
  await acts(async (call, refOf) => {
    await call("task_start", { name, space, allow: ["127.0.0.1"] });
    const page = await call("snapshot", { task: name, full: true });
    await call("execute", { task: name, code: `await ref("${refOf(page, 'textbox "Item"')}").fill("milk"); await ref("${refOf(page, 'button "Add[^"]*"')}").click()` });
    return name!;
  });
}

type Call = (name: string, input: object) => Promise<string>;

function refOf(text: string, control: string) {
  // A snapshot can mark a control [active] or [checked] before its ref.
  const found = new RegExp(`${control}(?: \\[[a-z]+\\])* \\[ref=((?:f\\d+)?e\\d+)\\]`).exec(text);
  if (!found) throw new Error(`no ${control} in ${text}`);
  return found[1]!;
}

async function go() {
  while (!existsSync("go")) await Bun.sleep(50);
  rmSync("go");
}

async function drive(how?: string) {
  const lend = /as task (lent-\d+)/.exec(after("--append-system-prompt"))![1]!;
  const { agent, use } = await connect();
  // A refusal is what the test reads here, so an error comes back as text.
  const call: Call = async (name, input) => (await use(name, input)).result.content[0].text;
  const page = await call("snapshot", { task: lend, full: true });
  if (how === "run") {
    await call("execute", { task: lend, doing: "Working on the page", code: words.slice(1).join(" ") });
    return void setInterval(() => {}, 1 << 30);
  }
  if (how === "shadow") {
    await call("execute", { task: lend, code: "return await page.title()" });
    void call("approve", { task: lend, summary: "Send it", ref: refOf(page, 'button "Send"'), wait_s: 60 });
    return void setInterval(() => {}, 1 << 30);
  }
  if (how === "frame") {
    put("approve.json", JSON.stringify(await call("approve", { task: lend, summary: "Pay the fee", ref: refOf(page, 'button "Pay"'), wait_s: 60 })));
    emit({ type: "result", subtype: "success", is_error: false, result: await say("Paid"), total_cost_usd: 0.01, duration_ms: 1200 });
    agent.stdin.end();
    return void await agent.exited;
  }
  const added = await call("execute", { task: lend, doing: "Adding milk to the list",
                                        code: `await ref("${refOf(page, 'textbox "Item"')}").fill("milk"); await ref("${refOf(page, 'button "Add"')}").click()` });
  put("added.json", JSON.stringify(added));
  if (how === "stay") return void setInterval(() => {}, 1 << 30);
  if (how === "late") {
    const ask = { task: lend, summary: "Send the list", ref: refOf(await call("snapshot", { task: lend, full: true }), 'button "Send"'), wait_s: 1 };
    put("pending.json", JSON.stringify(await call("approve", ask)));
    await go();
    put("approve.json", JSON.stringify(await call("approve", ask)));
    emit({ type: "result", subtype: "success", is_error: false, result: await say("Sent"), total_cost_usd: 0.01, duration_ms: 1200 });
    agent.stdin.end();
    return void await agent.exited;
  }
  if (how !== "twice") await go();
  const ask = { task: lend, summary: "Send the list", ref: refOf(await call("snapshot", { task: lend, full: true }), 'button "Send"'), wait_s: 60 };
  if (how === "twice") {
    put("reject.json", JSON.stringify(await call("approve", ask)));
    await go();
    void call("approve", ask);
    return void setInterval(() => {}, 1 << 30);
  }
  put("approve.json", JSON.stringify(await call("approve", ask)));
  await go();
  const refused = await call("execute", { task: lend, code: "return await page.title()" });
  emit({ type: "result", subtype: "success", is_error: false, result: await say(`Stopped there, ${refused.split("\n")[0]!.split(". ")[0]}`),
         total_cost_usd: 0.01, duration_ms: 1200 });
  agent.stdin.end();
  await agent.exited;
}

async function read() {
  const lends = [...after("--append-system-prompt").matchAll(/^- (lent-\d+): /gm)].map(found => found[1]!);
  const { agent, use } = await connect();
  const call: Call = async (name, input) => (await use(name, input)).result.content[0].text;
  const seen: Record<string, string> = {};
  for (const lend of lends) {
    await go();
    seen[lend] = await call("snapshot", { task: lend, full: true });
    put("read.json", JSON.stringify(seen));
  }
  seen.refused = await call("execute", { task: lends[0], code: "return await page.title()" });
  put("read.json", JSON.stringify(seen));
  await go();
  emit({ type: "result", subtype: "success", is_error: false, result: await say(`Read ${lends.length} tabs`), total_cost_usd: 0.01, duration_ms: 1500 });
  agent.stdin.end();
  await agent.exited;
}

// Both jobs end the same way once milk is on the list: the user's OK on Send, then the page's title as the answer.
async function acts(add: (call: Call, refOf: (text: string, control: string) => string) => Promise<string>) {
  const { agent, use } = await connect();
  const call: Call = async (name, input) => {
    const { result } = await use(name, input);
    if (result.isError) throw new Error(result.content[0].text);
    return result.content[0].text as string;
  };
  try {
    const task = await add(call, refOf);
    const read = await call("snapshot", { task, full: true });
    await call("approve", { task, summary: "Send the list", ref: refOf(read, 'button "Send"'), wait_s: 60 });
    const title = await call("execute", { task, code: "return await page.title()" });
    emit({ type: "result", subtype: "success", is_error: false, result: await say(`Done, the page says ${title.split("\n")[0]!.replace("value: ", "")}`),
           total_cost_usd: 0.01, duration_ms: 1200 });
  } catch (error) {
    emit({ type: "result", subtype: "error_during_execution", is_error: true, result: String(error), duration_ms: 1200 });
  }
  agent.stdin.end();
  await agent.exited;
}

async function hold(name: string, handoff: boolean) {
  const { use } = await connect();
  const started = await use("task_start", { name, space: "General", allow: ["127.0.0.1"] });
  put("started.json", JSON.stringify(started));
  if (handoff) {
    await go();
    put("handoff.json", JSON.stringify(await use("handoff", { task: name, message: "Sign in for me", wait_s: 60 })));
    await go();
    await say("Signed in");
  }
  // Only Hush's stop ends the job, the way a real run waits on a long handoff.
  setInterval(() => {}, 1 << 30);
}
