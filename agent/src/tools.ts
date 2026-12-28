import { clearTimeout, config, log, readShot, setTimeout, type Timer } from "#edge";
import { wrongArguments, type Schema } from "./args";
import { Cancelled, type Call } from "./call";
import { ControlError } from "./control";
import { foldRepeats } from "./events";
import type { HushLink } from "./link";
import { failedLine } from "./loads";
import { Logged } from "./logged";
import { historyText, lentAccess, tabsText, usedNote } from "./reads";
import { actingTools, type Step } from "./script";
import { Secrets } from "./secrets";
import { ToolError, crashLine, stageLost, type Executed, type Frame, type Proof, type Started, type TaskEvent } from "./session";
import { shownURL } from "./urls";
import { WebKitSession } from "./webkit/session";

// A hidden page's field read can wait out its 1.5 s cap until task.act leases the page, so these tools read right after their act.
const readsAfterAct = new Set(["execute", "dialog"]);
const doingTools = new Set(["execute", "snapshot", "screenshot"]);

type Content = { type: "text"; text: string } | { type: "image"; data: string; mimeType: string };
export type ToolResult = { content: Content[]; isError?: boolean };

const task = { type: "string", description: "The task's name, or the lent- name of a tab the user lent." };
const page = { type: "string", minLength: 1, examples: ["p2"], description: "A page id like p2. Defaults to the task's current page." };
const spaceArg = { type: "string", description: "A Space's id or name from spaces_list." };
const colors = "Blue, Purple, Pink, Red, Orange, Yellow, Green, Teal or Gray";
const siteList = { type: "array", items: { type: "string" }, examples: [["example.edu"]] };
const sites = {
  ...siteList,
  description: "Sites whose links open in this Space, like example.edu. The list replaces the Space's sites, and each site " +
    "leaves any other Space that had it.",
};
const askWait = { type: "number", minimum: 1, maximum: 600, description: "How long to wait for the user, 1 to 600 seconds. Defaults to 120." };
const placeArgs = (whereDefault: string) => ({
  where: { type: "string", enum: ["favorites", "pinned", "open"], description: whereDefault },
  folder: { type: "string", description: "A folder's id from tabs_list, to put a pinned tab or folder inside it." },
  index: { type: "integer", minimum: 0, maximum: 10_000, description: "The place within that section or folder, 0 first. Defaults to the end." },
});

type Definition = { name: string; description: string; inputSchema: Schema };

const loose: Definition[] = [
  {
    name: "spaces_list",
    description: "List the user's Spaces. A task runs in one Space's profile, so it has that Space's logins. Spaces in one " +
      "sharesWith list share a profile, so they hold the same logins, history and extensions.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "tabs_list",
    description: "List the user's own tabs in every Space, or in one: favorites, pinned tabs in their folders, open tabs and " +
      "archived tabs, with URLs and titles, the shown tab and the tabs the user lent you. Each sidebar tab and folder starts " +
      "with its id in brackets, which sidebar_update and sidebar_remove take. It only reads. To act on a page in one of " +
      "these tabs, use its lent- name once the user lends it with Cmd+Shift+L, or start a task on its URL.",
    inputSchema: {
      type: "object",
      properties: {
        space: { type: "string", description: "A Space's id or name. Lists every Space when left out." },
        text: { type: "string", description: "Only the tabs whose title or URL contains this, and the folders whose name does." },
        folder: { type: "string", description: "Only this folder, by its id in brackets. A list too long to fit shows each folder as a count." },
      },
    },
  },
  {
    name: "history_search",
    description: "Search one Space's browsing history for words in a page's title or URL. Returns one row per page, " +
      "newest first, with its last visit and visit count. It only reads, and no text lists the latest pages.",
    inputSchema: {
      type: "object",
      properties: {
        space: { type: "string", description: "A Space's id or name from spaces_list." },
        text: { type: "string", description: "Words to match. Leave it out for the latest pages." },
        days: { type: "number", minimum: 1, maximum: 3650, description: "Only pages visited in the last this many days, 1 to 3650." },
        limit: { type: "number", minimum: 1, maximum: 100, description: "How many rows, 1 to 100. Defaults to 25." },
      },
      required: ["space"],
    },
  },
  {
    name: "space_create",
    description: "Make a new Space in the user's Space bar with its own tabs. It gets a new profile with no sign-ins, or shares " +
      "an existing Space's profile and with it that Space's sign-ins, history and extensions. A Space keeps its profile for " +
      "good, so ask the user which one when the job doesn't say. The user's shown Space stays shown.",
    inputSchema: {
      type: "object",
      properties: {
        name: { type: "string", description: "A name no other Space has." },
        from: {
          type: "string",
          description: "\"new\" for a profile of its own, or the id or name of the Space whose profile the new Space shares.",
        },
        pinned: { type: "boolean", description: "Start with copies of that Space's pinned tabs and folders. Needs from to name a Space." },
        color: { type: "string", description: `One of ${colors}. Defaults to a color no Space uses yet.` },
        icon: {
          type: "string",
          description: "One emoji or letter shown instead of the color dot, or the name of one of Hush's own icons, such as " +
            "home, work, school, code or music. A name Hush doesn't have fails with the full list.",
        },
        sites,
      },
      required: ["name", "from"],
    },
  },
  {
    name: "space_update",
    description: "Rename a Space or change its color, icon or sites.",
    inputSchema: {
      type: "object",
      properties: {
        space: spaceArg,
        name: { type: "string", description: "The new name." },
        color: { type: "string", description: `One of ${colors}.` },
        icon: {
          type: "string",
          description: "One emoji or letter, the name of one of Hush's own icons (a wrong name fails with the full list), " +
            "or an empty string for the color dot.",
        },
        sites,
      },
      required: ["space"],
    },
  },
  {
    name: "space_delete",
    description: "Delete a Space with its tabs, once the user presses Delete Space in the prompt Hush shows. Its sign-ins and " +
      "history go too, unless another Space shares its profile. Returns rejected or not_answered, and changes nothing, when " +
      "the user says no or doesn't answer. General stays.",
    inputSchema: { type: "object", properties: { space: spaceArg, wait_s: askWait }, required: ["space"] },
  },
  {
    name: "sidebar_add",
    description: "Add a tab or a folder to a Space's sidebar. The tab loads when the user opens it. Pass url for a tab or " +
      "folder_name for a folder.",
    inputSchema: {
      type: "object",
      properties: {
        space: spaceArg,
        url: { type: "string", description: "An http or https address." },
        title: { type: "string", description: "The row's title until the page loads." },
        folder_name: { type: "string", description: "Make a folder with this name instead of a tab." },
        ...placeArgs("Defaults to pinned. A folder goes only in pinned."),
      },
      required: ["space"],
    },
  },
  {
    name: "sidebar_update",
    description: "Rename or move one tab or folder in a Space's sidebar. A folder moves only within the pinned section.",
    inputSchema: {
      type: "object",
      properties: {
        space: spaceArg,
        item: { type: "string", description: "The tab's or folder's id from tabs_list, like 3fa2c1." },
        name: { type: "string", description: "The new name. An empty string gives a tab back its page's title." },
        ...placeArgs("Defaults to where the item is now."),
      },
      required: ["space", "item"],
    },
  },
  {
    name: "sidebar_remove",
    description: "Remove tabs and folders from a Space's sidebar once the user presses Remove in the prompt Hush shows. Each " +
      "tab joins Recently Closed, and a folder's tabs stay in its place. Returns rejected or not_answered, and changes " +
      "nothing, when the user says no or doesn't answer.",
    inputSchema: {
      type: "object",
      properties: {
        space: spaceArg,
        items: { type: "array", items: { type: "string" }, description: "1 to 50 ids from tabs_list." },
        wait_s: askWait,
      },
      required: ["space", "items"],
    },
  },
  {
    name: "task_start",
    description: "Start a named task, or pick up a running or suspended one with the pages it had. Its pages live in a " +
      "window the user never sees, in the Space's profile, which holds that Space's sign-ins. Returns the pages, a snapshot of " +
      "the current one, and a note for each allowed site another Space owns or the user used in another Space.",
    inputSchema: {
      type: "object",
      properties: {
        name: { type: "string", description: "Lowercase letters, digits, - and _." },
        space: { type: "string", description: "A Space's id or name from spaces_list." },
        allow: {
          ...siteList,
          description: "Where the task's pages may go. A host like example.edu covers it and its subdomains over http and " +
            "https, an origin like https://example.edu:8443 covers only that scheme, host and port, and \"*\" allows " +
            "everything. Hush stops a page navigating anywhere else and reports a blocked event. Frames inside a page " +
            "aren't checked.",
        },
        url: { type: "string", description: "An http or https address the task's current page loads before the snapshot, as page.goto does in execute." },
        take: { type: "boolean", description: "Take the task over from another agent session that still runs and holds it. A task whose session ended needs no take." },
      },
      required: ["name", "space", "allow"],
    },
  },
  {
    name: "task_list",
    description: "List every task Hush knows: running, suspended and ended, with their pages, and the tabs the user lent.",
    inputSchema: { type: "object", properties: {} },
  },
  {
    name: "task_end",
    description: "End a task: its pages close and its folder stays. A page the user has open or took over stays with them until they close it, so end the " +
      "task even then. A suspended task ends without loading its pages again. On a lent tab it gives the tab back and leaves it open. The user can end a " +
      "task too, and every call on it then fails with task_closed, so stop there and start it again only if they ask.",
    inputSchema: { type: "object", properties: { task }, required: ["task"] },
  },
  {
    name: "execute",
    description: "Run an async JavaScript function body with Playwright against a task's pages. Put steps that " +
      "don't need you to read the page between them in one call. In scope: page (the " +
      "current Page), context, pages() (each page's id and URL), use(id) (make a page current and return it), snapshot() " +
      "(the current page's full AI snapshot with refs), ref(id) (a Locator for a ref like k7q2e12), screenshot({ fullPage, " +
      "ref }) (saves a PNG and returns its path). Return a value to see it. On a lent tab a call still running when your " +
      "code ends sends the page nothing more, but what the page already got can still finish. Every result shows the current page's URL, title and the snapshot lines that changed, cut to 4,000 characters when the code returns a value, plus events like new tabs and console errors. A tab the page opens becomes the current page. A dialog (alert, confirm, prompt, " +
      "beforeunload) that your own page.on('dialog') doesn't answer pauses the result: answer it with the dialog tool, " +
      "which returns the code's result. Upload with locator.setInputFiles(path) from ~/Downloads, ~/Desktop, ~/Documents " +
      "or a task's folder. A click of yours on an upload button opens no panel. Downloads save in the task's downloads folder, and a lent tab's in ~/Downloads, and come back " +
      "as a download event with the path. Playwright's own download event never fires, so don't wait for it. A password " +
      "field reads (hidden password) once it holds a value, and Hush keeps saved and typed passwords out of every result, " +
      "so never read one. A saved password event means Hush filled a sign-in for you, so press its sign-in button. " +
      "Pages keep the user's color scheme, motion and contrast settings. The pointer stays where a click left it, so when a " +
      "page's hover tooltip covers something, move it away with page.mouse.move(x, y). Reach into an iframe with " +
      "page.frameLocator(selector). A page starts at 1280x800, and page.setViewportSize({ width, height }) sizes the current " +
      "one alone, as a desktop page with no touch. A call waits while the user has the page in Hush. A handed_back result " +
      "means the user had the page and nothing ran, or the code stopped where they took it, so read the page before the next step.",
    inputSchema: {
      type: "object",
      properties: {
        task,
        code: { type: "string", description: "An async function body, like: await ref('k7q2e4').fill('hi'); return page.url()" },
        doing: { type: "string", description: "A few words for the user on what this code does, like \"Filling in the shipping form\". " +
          "Hush shows them on the tab while you work in it." },
        // A timer set for longer than 2^31 - 1 ms fires at once, so the range ends there.
        timeout_ms: { type: "number", minimum: 1, maximum: 2 ** 31 - 1, description: "Defaults to 30000. Code that waits longer is stopped. Time a dialog holds it doesn't count, except on a lent tab." },
      },
      required: ["task", "code"],
    },
  },
  {
    name: "dialog",
    description: "Answer the dialog that paused a task's code, then wait for that code and return its result like " +
      "execute. Hush dismisses a dialog nobody answers within 2 minutes. Like execute, it waits while the user has the page.",
    inputSchema: {
      type: "object",
      properties: {
        task,
        accept: { type: "boolean", description: "true presses OK or Leave, false presses Cancel or Stay." },
        text: { type: "string", description: "What to type into a prompt before accepting it." },
        page,
      },
      required: ["task", "accept"],
    },
  },
  {
    name: "handoff",
    description: "Ask the user to do a step only a person can do: a sign-in, a 2FA code, a push approval, a passkey or a captcha. " +
      "Hush notifies the user and waits until the user presses Done or Cancel in the task's bar, then returns the answer and the " +
      "page as it is now. While the user has the page, execute and dialog wait too. Never type or guess the user's " +
      "credentials. When events say a saved password filled the sign-in, press its sign-in button instead of asking the user. " +
      "A tab the user lent is the user's own and the user is at it, so handoff refuses there: say in your answer what the user should do.",
    inputSchema: {
      type: "object",
      properties: {
        task,
        message: { type: "string", description: "One sentence for the user, up to 300 characters, like: Sign in to GitHub with your work account." },
        wait_s: {
          type: "number", minimum: 1, maximum: 600,
          description: "Leave it out to wait until the user answers. With it, 1 to 600 seconds, handoff_pending comes back " +
            "when the time runs out, while the task keeps waiting in Hush, so call handoff again with the same message.",
        },
      },
      required: ["task", "message"],
    },
  },
  {
    name: "approve",
    description: "Ask the user's OK for a step that sends, posts, pays or deletes. Fill everything in first, then pass the ref of " +
      "the control that does the step, like the Send button. Hush outlines that control and notifies the user, and the user's own " +
      "click on it is the OK and the step at once, so never click it yourself. Returns approved or rejected and the page " +
      "as it is now. While it waits, execute and dialog wait too. While the user has the " +
      "page, approve waits until they hand it back and returns handed_back without asking, so take a new snapshot and call " +
      "it again. On a tab the user lent, only the Ask Claude chat that was asked from that tab can ask.",
    inputSchema: {
      type: "object",
      properties: {
        task,
        summary: { type: "string", description: "One sentence for the user of what the click does, up to 300 characters, like: Send the reply to Alex." },
        ref: { type: "string", description: "The control's ref, like k7q2e12, from the current page's latest snapshot." },
        wait_s: {
          type: "number", minimum: 1, maximum: 600,
          description: "Leave it out to wait until the user answers. With it, 1 to 600 seconds, approval_pending comes back " +
            "when the time runs out, while the task keeps waiting in Hush, so call approve again with the same summary and ref.",
        },
      },
      required: ["task", "summary", "ref"],
    },
  },
  {
    name: "snapshot",
    description: "A page's whole accessibility snapshot with refs. A snapshot too long to send starts with the page's main region. " +
      "A password field that holds a value reads (hidden password).",
    inputSchema: { type: "object", properties: { task, page }, required: ["task"] },
  },
  {
    name: "screenshot",
    description: "Screenshot a page, or one element by ref. Saves a PNG in the task's folder and returns its path and the image.",
    inputSchema: {
      type: "object",
      properties: { task, page, full_page: { type: "boolean" }, ref: { type: "string" } },
      required: ["task"],
    },
  },
  {
    name: "events",
    description: "Events since the last result for this task: new and closed pages, navigations of pages that aren't " +
      "current, navigations Hush blocked, pages on a site another Space owns, sign-ins a saved password filled, console " +
      "errors, uncaught page errors, clicks on a disabled control, mouse buttons still down, " +
      "dialogs, prompts Hush refused " +
      "(permissions, sign-in, other apps, file choosers), downloads, and the result of paused code that finished later.",
    inputSchema: { type: "object", properties: { task }, required: ["task"] },
  },
];

export const definitions = loose.map((definition): Definition => ({ ...definition, inputSchema: { ...definition.inputSchema, additionalProperties: false } }));

const whileHeld = "execute and dialog wait until the user hands it back";

export class Tools {
  private sessions = new Map<string, WebKitSession>();
  private lending = new Map<string, Promise<WebKitSession>>();
  private idle = new Map<string, { timer?: Timer; calls: number }>();
  private suspending = new Map<string, Promise<void>>();
  private readonly unopened = new WeakSet<ToolResult>();
  // One set for every task, so a password seen in one task stays hidden in all of them.
  private readonly secrets = new Secrets();
  // An Ask Claude job's steps go to Hush, which saves them as the chat's script. A replay records nothing.
  private readonly record: boolean;

  private readonly logged: Logged;
  private readonly write: (text: string) => void;
  private calls = 0;
  private writing = Promise.resolve();

  constructor(private readonly link: HushLink, options: { record?: boolean; logged?: Logged; write?: (text: string) => void } = {}) {
    this.record = options.record ?? Boolean(config.run);
    this.logged = options.logged ?? new Logged();
    this.write = options.write ?? log;
    link.onLost(() => {
      for (const session of this.sessions.values()) session.gone = true;
    });
  }

  // A replay passes the refs its step recorded, and the task's ref() finds each one again in today's snapshot.
  async call(name: string, given: Record<string, any>, refs?: Step["refs"], call?: Call): Promise<ToolResult> {
    const known = definitions.find(definition => definition.name === name);
    const wrong = known && wrongArguments(name, known.inputSchema, given);
    if (wrong) return failure(new ToolError("bad_args", wrong));
    const args = Object.fromEntries(Object.entries(given).filter(([, value]) => value !== null));
    const target = name === "task_start" ? args.name : args.task;
    // A field read can wait 1.5 s on a hidden page's renderer under load, so the idle clock holds from the call's start to its answer.
    const watched = typeof target === "string" && name !== "task_end" ? this.busy(target) : undefined;
    this.calls++;
    try {
      // Hush has already closed the pages of a suspend on its way, so the call waits until the sleep is undone.
      if (typeof target === "string") await this.suspending.get(target);
      return await this.answer(name, args, target, refs, call);
    } finally {
      if (watched) this.done(watched);
      // A step that still runs in another task can type a password its code logged already, so the last call to end writes the lines.
      if (--this.calls === 0) void this.writeLogged();
    }
  }

  // No line says which task's code logged it, so every task's fields are read first, and one task that can't be read leaves out all the lines.
  private writeLogged(): Promise<void> {
    return this.writing = this.writing.then(async () => {
      if (this.logged.empty) return;
      const { text, count } = this.logged.take(), unread = new Set<string>();
      await Promise.all([...this.sessions.values()].map(async session => {
        if (!session.gone && !(await session.collect())) unread.add(session.name);
      }));
      for (const task of this.secrets.unread) {
        if (!task.gone) continue;
        unread.add(task.name);
        this.secrets.unread.delete(task);
      }
      this.write(unread.size ? `hush-agent: left out ${count} logged ${count === 1 ? "line" : "lines"}, since the fields of ${unread.size === 1 ? "task" : "tasks"} ${[...unread].join(", ")} couldn't be read to hide ${unread.size === 1 ? "its" : "their"} passwords`
        : this.secrets.scrub(text));
    // A failed write has nowhere to be told, and the next lines still have to go out.
    }).catch(() => {});
  }

  private async answer(name: string, args: Record<string, any>, target: any, refs?: Step["refs"], call?: Call): Promise<ToolResult> {
    const records = this.record && actingTools.has(name) && typeof target === "string" && !lentName(target);
    const before = typeof target === "string" ? this.sessions.get(target) : undefined;
    const from = before && !before.gone ? before.where() : null;
    if (records) before?.noteRefs();
    if (refs) before?.mapRefs(refs, name === "dialog");
    if (typeof target === "string" && doingTools.has(name)) this.doing(target, name, args.doing);
    // Acting code can read a field and then leave its page, so the fields are read before it runs too.
    if (before && !before.gone && actingTools.has(name) && !readsAfterAct.has(name)) await before.collect();
    const result = await this.dispatch(name, args, call);
    const after = typeof target === "string" && name !== "task_end" ? this.sessions.get(target) : undefined;
    if (after && !after.gone) await after.collect();
    if (records) await this.step(target, { tool: name, args, refs: {}, from, to: null }, result);
    return { ...result, content: result.content.map(block => block.type === "text" ? { ...block, text: this.secrets.scrub(block.text) } : block) };
  }

  private async step(task: string, step: Step, result: ToolResult) {
    const session = this.sessions.get(task);
    const refs = session?.takeRefs() ?? {};
    const head = result.content[0]?.type === "text" ? result.content[0].text : "";
    // A task whose url didn't load still started, so a replay starts it without that address.
    if (this.unopened.has(result)) {
      const { url: _, ...args } = step.args;
      step = { ...step, args };
    } else if (result.isError || /^(rejected|cancelled):/.test(head)) return;
    const to = step.tool !== "task_end" && session && !session.gone ? session.where() : null;
    const frame = step.tool !== "task_end" ? await this.frame(task) : null;
    // Recording must never fail the tool call, so a step Hush won't take is dropped.
    await this.link.call("run.step", { step: { ...step, refs, to }, title: frame?.title ?? null, shot: frame?.shot ?? null })
      .catch(() => {});
  }

  // The line is only for the user's eyes, so the call never waits on it and an older Hush that lacks the verb changes nothing.
  private doing(task: string, tool: string, doing?: string) {
    this.link.call("task.doing", { name: task, tool, doing: doing ?? null }).catch(() => {});
  }

  where(task: string): string | null {
    const session = this.sessions.get(task);
    return session && !session.gone ? session.where() : null;
  }

  async frame(task: string): Promise<Frame | null> {
    const session = this.sessions.get(task);
    return session && !session.gone ? session.frame() : null;
  }

  private async dispatch(name: string, args: Record<string, any>, call?: Call): Promise<ToolResult> {
    try {
      switch (name) {
        case "spaces_list":
          return text(JSON.stringify(await this.link.call("spaces.list")));
        case "tabs_list": {
          return text(tabsText(await this.link.call("tabs.list", { space: args.space ?? null }),
            { text: args.text?.trim() || undefined, folder: args.folder?.trim() || undefined }));
        }
        case "history_search": {
          const words = args.text?.trim() ?? "";
          const reply = await this.link.call("history.search", { space: want(args, "space"), text: words,
            days: args.days ?? null, limit: args.limit ?? null });
          return text(historyText(reply, words));
        }
        case "space_create":
        case "space_update": {
          // Making a Space from another loads that Space's profile first, so the call gets more time.
          const reply = await this.edit(name, args, name === "space_create" ? 60_000 : undefined);
          const space = reply.space;
          const took = reply.took.map((t: { site: string; from: string }) => `${t.site} from ${t.from}`);
          return text([`${name === "space_create" ? "made" : "changed"} the Space ${space.name} (id ${space.id}, ${space.color}` +
            `${space.icon ? `, icon ${space.icon}` : ""}${space.sites.length ? `, sites ${space.sites.join(", ")}` : ""}` +
            `${space.sharesWith?.length ? `, shares a profile with ${space.sharesWith.join(", ")}` : ""})`,
            ...(took.length ? [`took ${took.join(", ")}`] : [])].join("\n"));
        }
        case "space_delete":
          return text(`deleted the Space ${(await this.edit(name, args, askTimeout(args))).deleted}`);
        case "sidebar_add":
        case "sidebar_update": {
          const reply = await this.edit(name, args);
          const spot = reply.where === "pinned" && reply.folder ? `pinned in ${reply.folder}` : reply.where;
          return text(`${name === "sidebar_add" ? "added" : "changed"} [${reply.item}] ${reply.name ? `"${reply.name}" ` : ""}` +
            `at ${spot} ${reply.index}`);
        }
        case "sidebar_remove": {
          const removed = (await this.edit(name, args, askTimeout(args))).removed;
          return text(`removed ${removed} item${removed === 1 ? "" : "s"}, and Cmd+Shift+T brings a removed tab back`);
        }
        case "task_start":
          return await this.start(args, call);
        case "task_list":
          return await this.list();
        case "task_end":
          return await this.end(want(args, "task"));
        case "execute": {
          const session = await this.session(want(args, "task"));
          return executed(await session.execute(args.code, args.timeout_ms, call).finally(() => session.ended(call)));
        }
        case "dialog": {
          const session = await this.session(want(args, "task"));
          return executed(await session.dialog(args.accept, args.text, args.page, call).finally(() => session.ended(call)));
        }
        case "handoff": {
          const session = await this.session(want(args, "task"));
          const message = want(args, "message").trim();
          const { answer, proof, events } = await session.handoff(message, args.wait_s, call);
          const head = answer === "done" ? `done: the user finished: ${message}` : "cancelled: the user pressed Cancel, so stop this step and tell the user what you needed";
          return text([head, ...proofLines(proof), ...eventLines(events)].join("\n"));
        }
        case "approve": {
          const session = await this.session(want(args, "task"));
          const summary = want(args, "summary").trim();
          const { answer, proof, events } = await session.approve(summary, want(args, "ref"), args.wait_s, call).finally(() => session.ended(call));
          const head = answer === "approved" ? `approved: the user clicked it: ${summary}` : `rejected: the user said no to: ${summary}, so don't do it and tell the user`;
          return text([head, ...proofLines(proof), ...eventLines(events)].join("\n"));
        }
        case "snapshot": {
          const session = await this.session(want(args, "task"));
          const { page, change } = await session.snapshot({ page: args.page, full: true });
          const { url, failed } = await session.failedLoads(page);
          return text([`page ${page}`, ...lineOf(failedLine(failed, url)), ...changeLines(change), ...eventLines(await session.drain())].join("\n"));
        }
        case "screenshot": {
          const session = await this.session(want(args, "task"));
          const path = await session.screenshot({ page: args.page, fullPage: args.full_page === true, ref: args.ref });
          return {
            content: [
              { type: "text", text: [path, ...eventLines(await session.drain())].join("\n") },
              { type: "image", data: readShot(path), mimeType: "image/png" },
            ],
          };
        }
        case "events":
          return text(eventLines(await (await this.session(want(args, "task"))).drain()).join("\n") || "no events");
        default:
          throw new ToolError("unknown_tool", `hush has no tool ${name}`);
      }
    } catch (error) {
      if (error instanceof Cancelled) throw error;
      return failure(error);
    }
  }

  // Hush checks every argument itself, so the agent passes them on with the chat's run.
  private async edit(tool: string, args: Record<string, any>, timeoutMs?: number) {
    return this.link.call(tool.replace("_", "."), args, timeoutMs);
  }

  private busy(task: string) {
    const watch = this.idle.get(task) ?? { calls: 0 };
    this.idle.set(task, watch);
    clearTimeout(watch.timer);
    watch.calls++;
    return task;
  }

  private done(task: string) {
    const watch = this.idle.get(task);
    if (watch && --watch.calls === 0) this.arm(task, watch);
  }

  private arm(task: string, watch: { timer?: Timer }) {
    const session = this.sessions.get(task);
    if (!session || session.gone) return void this.idle.delete(task);
    clearTimeout(watch.timer);
    // A task nobody has used for this long gives its pages back, and task_start wakes it where it was.
    watch.timer = setTimeout(() => void this.sleep(task, session), config.idleMs);
  }

  private async sleep(task: string, session: WebKitSession) {
    // A stray timer still finds the call count here, so at worst it suspends an idle task early.
    if (this.sessions.get(task) !== session || session.gone || this.idle.get(task)?.calls) return;
    // A lent tab stays the user's, so sleep only lets go of it and the next call attaches again.
    if (session.started.lent) {
      this.idle.delete(task);
      this.sessions.delete(task);
      return void (await session.detach());
    }
    const landing = this.suspend(task, session);
    this.suspending.set(task, landing);
    try {
      await landing;
    } finally {
      this.suspending.delete(task);
    }
  }

  private async suspend(task: string, session: WebKitSession) {
    try {
      await this.link.call("task.suspend", { name: task, reason: "idle" });
    } catch (error) {
      // A running download or an open dialog keeps the task awake for another interval.
      if (error instanceof ControlError && error.code === "task_busy") {
        const watch = this.idle.get(task);
        // A call that started while Hush answered arms the clock when it ends, so only an idle task arms it here.
        return void (watch && !watch.calls && this.arm(task, watch));
      }
      // The user or another session ended it already.
      if (error instanceof ControlError && ["task_closed", "unknown_task"].includes(error.code)) return void this.idle.delete(task);
      return void log(`hush-agent: task ${task} couldn't sleep:`, error);
    }
    session.slept = true;
    await session.detach();
    if (!this.idle.get(task)?.calls) return void this.idle.delete(task);
    // A call that started during the round trip expects the task awake, so it wakes the way task_start does.
    const start = { name: task, space: session.started.space, allow: session.allow };
    try {
      const woken = await WebKitSession.start(this.link, start, this.secrets);
      this.sessions.set(task, woken);
    } catch (error) {
      log(`hush-agent: task ${task} couldn't wake for a call that came while it went to sleep:`, error);
    }
  }

  async close() {
    for (const watch of this.idle.values()) clearTimeout(watch.timer);
    await this.writeLogged();
    await Promise.all([...this.sessions.values()].map(session => session.detach()));
    await this.link.close();
  }

  private async start(args: Record<string, any>, call?: Call): Promise<ToolResult> {
    const name = want(args, "name");
    const allow = args.allow;
    const old = this.sessions.get(name);
    // A start of an ended task begins a new one, and the old session knows none of its pages.
    if (old && !old.gone && !(await old.live())) await old.detach();
    if (old?.gone) this.sessions.delete(name);
    let session = this.sessions.get(name);
    let resumed = true;
    let reply: Started;
    if (session) {
      // This connection already holds the task, so starting it again only updates its allow list.
      reply = await this.link.call("task.start", { name, space: want(args, "space"), allow });
      session.allow = allow;
    } else {
      const start = { name, space: want(args, "space"), allow, take: args.take };
      session = await WebKitSession.start(this.link, start, this.secrets);
      this.sessions.set(session.name, session);
      reply = session.started;
      resumed = reply.resumed;
    }
    const paused = reply.paused;
    const notes = (reply.owned ?? []).map(({ site, space }) => `note: ${site} belongs to the ${space} Space, so a sign-in it ` +
      `needs lives there. Start the job in ${space} if it needs that account, rather than asking the user to sign in`);
    notes.push(...(reply.used ?? []).map(used => usedNote(used, Date.now() / 1000)));
    const { task, space } = session.started;
    const held = paused === "handoff" ? ["paused: the task waits on the user's handoff, so call handoff with the same message to wait for the answer"]
      : paused === "approval" ? ["paused: the task waits on the user's OK, so take a snapshot and call approve with the same summary and the control's ref to wait for the answer"]
      : paused ? [`paused: the user holds this task in Hush, so ${whileHeld}`] : [];
    const started = () => [`task ${task} in ${space}, ${resumed ? "resumed" : "started"}`, ...notes, ...held, "pages:",
      ...session.pages().map(p => `  ${p.id} ${shownURL(p.url)}${p.current ? " (current)" : ""}`)];
    const { url } = args;
    if (url !== undefined && !paused) {
      try {
        return executed(await session.open(url, call).finally(() => session.ended(call)), started());
      } catch (error) {
        if (error instanceof Cancelled) throw error;
        const failed = failure(error, started());
        this.unopened.add(failed);
        return failed;
      }
    }
    // The load would wait for the user, and the reply has to say what the task waits on first.
    if (url !== undefined) held.push(`note: ${shownURL(url)} wasn't loaded, so load it with page.goto once the task runs again`);
    const result = text([...started(), ...proofLines(await session.proof())].join("\n"));
    if (url !== undefined) this.unopened.add(result);
    return result;
  }

  private async list(): Promise<ToolResult> {
    const tasks: any[] = await this.link.call("task.list");
    if (!tasks.length) return text("no tasks and no lent tabs, the user lends a tab with Cmd+Shift+L");
    return text(tasks.map(t => {
      const held = this.sessions.get(t.name) && !this.sessions.get(t.name)!.gone ? ", held here" : "";
      const pages = t.pages.map((p: any) => `  ${p.url ?? ""}${p.title ? ` "${p.title}"` : ""}`);
      const waiting = t.handoff ? `, waiting on the user: ${t.handoff}` : t.approval ? `, waiting on the user's OK: ${t.approval}` : "";
      if (t.state === "lent") return [`${t.name} (${t.space}) lent by the user, ${lentAccess(t.mode)}${waiting}`, ...pages].join("\n");
      return [`${t.name} (${t.space}) ${t.state}${held}${waiting}`, ...pages].join("\n");
    }).join("\n"));
  }

  private async end(name: string): Promise<ToolResult> {
    const session = this.sessions.get(name);
    if (lentName(name)) {
      clearTimeout(this.idle.get(name)?.timer);
      this.idle.delete(name);
      this.sessions.delete(name);
      await session?.detach();
      await this.link.call("task.end", { name });
      return text(`gave ${name} back to the user, the tab stays open`);
    }
    // An older Hush refuses an end while the user has the page, and a refused end must leave the session where it was.
    await this.link.call("task.end", { name });
    clearTimeout(this.idle.get(name)?.timer);
    this.idle.delete(name);
    this.sessions.delete(name);
    await session?.detach();
    return text(`ended ${name}`);
  }

  private async session(name: string): Promise<WebKitSession> {
    const session = this.sessions.get(name);
    if (!lentName(name)) {
      if (!session) throw new ToolError("no_session", `this session hasn't started task ${name}, so call task_start with that name first. A task that an ended session left picks up where it was`);
      return session;
    }
    if (session && !session.gone) {
      await session.checkLent();
      if (!session.gone) return session;
    }
    if (session) {
      this.sessions.delete(name);
      await session.detach();
    }
    let lending = this.lending.get(name);
    if (!lending) {
      lending = WebKitSession.lend(this.link, name, this.secrets).finally(() => this.lending.delete(name));
      this.lending.set(name, lending);
    }
    const lent = await lending;
    this.sessions.set(name, lent);
    return lent;
  }
}

function lentName(name: string): boolean {
  return name.startsWith("lent-");
}

// The call outlives the user's longest wait by 5 s, so a late answer still gets its reply.
function askTimeout(args: Record<string, any>): number {
  return (args.wait_s ?? 120) * 1000 + 5000;
}

function want(args: Record<string, any>, key: string): string {
  const value = args[key];
  if (typeof value !== "string" || !value) throw new ToolError("bad_args", `${key} must be a non-empty string`);
  return value;
}

function text(body: string, isError = false): ToolResult {
  return { content: [{ type: "text", text: body }], ...(isError ? { isError } : {}) };
}

function failure(error: unknown, started: string[] = []): ToolResult {
  if (error instanceof ToolError) {
    return text([`${error.code}: ${error.message}`, ...started, ...(error.proof ? proofLines(error.proof) : []), ...eventLines(error.events)].join("\n"), true);
  }
  const head = error instanceof ControlError ? `${error.code}: ${error.reason}` : `error: ${error instanceof Error ? error.message : String(error)}`;
  return text([head, ...started].join("\n"), true);
}

function executed(result: Executed, started: string[] = []): ToolResult {
  const lines = result.paused ? ["paused: a dialog is open, so answer it with the dialog tool, which returns this code's result"]
    : result.value === undefined ? [] : [`value: ${result.value}`];
  return text([...lines, ...started, ...proofLines(result.proof), ...eventLines(result.events)].join("\n"));
}

function proofLines(proof: Proof): string[] {
  if (!proof.page) return ["page: none open"];
  return [`page ${proof.page}: ${proof.title || "(no title)"}`, `url: ${shownURL(proof.url)}`, ...lineOf(failedLine(proof.failed ?? [], proof.url)),
    ...changeLines(proof.snapshot)];
}

function lineOf(line: string | null): string[] {
  return line === null ? [] : [line];
}

function changeLines(change: Proof["snapshot"]): string[] {
  switch (change.kind) {
    case "none": return ["snapshot: no change"];
    case "error": return [`snapshot failed: ${change.text}`];
    case "skipped": return [`snapshot skipped: ${change.text}`];
    case "diff": return ["snapshot changes:", change.text];
    case "full": return ["snapshot:", change.text];
  }
}

function eventLines(events: TaskEvent[]): string[] {
  if (!events.length) return [];
  return ["events:", ...foldRepeats(events).map(({ event, times }) => {
    const repeats = times > 1 ? ` (${times} times)` : "";
    switch (event.type) {
      case "page": return `  ${event.page} opened`;
      case "navigated": return `  ${event.page} went to ${shownURL(event.url)}`;
      case "closed": return `  ${event.page} closed`;
      case "console": return `  ${event.page} console error: ${event.text}${repeats}`;
      case "pageerror": return `  ${event.page} uncaught: ${event.text}${repeats}`;
      case "missed": return event.through
        ? `  ${event.page}'s control at ${event.x}, ${event.y} is disabled and lets clicks through, so the click went to what is behind it. Read the page before the next step${repeats}`
        : `  ${event.page} didn't report the click at ${event.x}, ${event.y}, where the control was disabled, so read the page before the next step${repeats}`;
      case "unawaited": return `  ${event.count} ${event.count === 1 ? "call was" : "calls were"} still running when the code ended. Nothing more is sent to the page for ${event.count === 1 ? "it" : "them"}, but what the page already got can still finish`;
      case "holding": return `  ${event.page} still has the ${event.button} mouse button down, so let go with use("${event.page}").mouse.up({ button: "${event.button}" })`;
      case "blocked": return `  blocked ${shownURL(event.url)}, which isn't on the allow list`;
      case "filled": return `  ${event.page} has a saved password for ${event.host} filled in, which stays hidden from you, so press the form's sign-in button rather than calling handoff`;
      case "owned": return `  ${event.host} belongs to the ${event.space} Space, so a sign-in it needs lives there: run the job in ${event.space} rather than asking the user to sign in`;
      case "crashed": return `  ${event.page ?? "a page"} at ${shownURL(event.url)} ${crashLine(event.reason)}, so Hush closed it`;
      case "dialog": return `  ${event.page} ${event.kind} "${event.message}"` + (event.default ? ` (default "${event.default}")` : "") +
        (event.answered ? `, ${event.answered} by your handler` : ", open");
      case "answer_failed": return `  your answer to ${event.page}'s ${event.kind} failed: ${event.reason}`;
      case "dialog_timeout": return `  Hush dismissed the ${event.kind} "${event.message}"${event.page ? ` on ${event.page}` : ""}, which nobody answered in time`;
      case "refused": return `  ${refusalLine(event)}${repeats}`;
      case "download": return `  ${downloadLine(event)}`;
      case "finished": return event.ok ? `  the paused code finished${event.value === undefined ? "" : `: ${event.value}`}`
        : `  the paused code failed: ${event.error}`;
      case "dropped": return `  ${event.count} older events dropped`;
      case "paused": return `  the user took over the task in Hush, so ${whileHeld}`;
      case "resumed": return "  the user handed the task back, so it runs again";
      case "handoff": return event.answer === "done" ? "  the user finished the handoff, so the task runs again"
        : event.answer === "lost" ? "  the handoff's page closed before the user finished, so open it again and call handoff again if the step still needs the user"
        : "  the user cancelled the handoff, so stop that step and tell the user what you needed";
      case "approval": return event.answer === "approved" ? "  the user did the step you staged"
        : event.answer === "lost" ? `  ${stageLost}`
        : "  the user rejected the step you staged, so don't do it and tell the user";
    }
  })];
}

function refusalLine(event: Extract<TaskEvent, { type: "refused" }>): string {
  switch (event.kind) {
    case "permission": return `refused ${event.detail} for ${event.origin}`;
    case "signin": return `refused a sign-in prompt for ${event.detail}`;
    case "app": return `refused opening ${event.detail}`;
    case "filechooser": return "a file chooser closed without a panel, so use locator.setInputFiles(path)";
    case "extension": return `refused an install or permission ask from the extension ${event.detail}`;
    case "popup": return `blocked a pop-up from ${event.detail} that no click opened, so click the control that opens it`;
    case "menu": return `closed a native menu the page at ${event.origin} opened, since a task window never shows one`;
  }
}

function downloadLine(event: Extract<TaskEvent, { type: "download" }>): string {
  switch (event.state) {
    case "started": return `download from ${shownURL(event.url)} started, saving to ${event.path}`;
    case "done": return `downloaded ${event.path} from ${shownURL(event.url)}`;
    case "failed": return `download from ${shownURL(event.url)} failed${event.reason ? ` (${event.reason})` : ""}`;
  }
}
