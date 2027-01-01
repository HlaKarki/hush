# Hush

Hush is my own Mac browser. It has Arc's layout, and Claude can work in it beside you. Pages run on WebKit, the engine Safari uses.

I started it in November 2026, and it's been my daily driver since. It is in alpha and built around how I work. You're welcome to look around, build it or take parts of it.

> [!WARNING]
> Alpha, shared as is. Use at your own risk.

## Before you build it

Hush is a personal project, shared as is. The [MIT License](LICENSE) comes with no warranty, so you use Hush at your own risk.

- Things break. Features change or go away without notice, and I don't promise support. Hush also uses private parts of WebKit, so a macOS update can break it.
- You update it yourself. There is no download and no automatic update. WebKit's own security fixes come with macOS, but a fix in Hush reaches you only when you pull and install again.
- Hush has had no outside security review. Any program that runs under your Mac account can start work in your signed-in Spaces, and Hush doesn't ask you first. Don't use it on a Mac that runs programs you don't trust.
- Claude can get things wrong. A page can hold text that tries to trick it, and the code Claude runs for a task is not sandboxed from your Mac. Claude is told to get your OK before it sends, posts, pays or deletes, but that is an instruction, so it can fail.
- Pages you let Claude read go to the model provider your Claude Code uses, and that includes pages you are signed in to.

## Browse

| Feature | What you can do |
| --- | --- |
| Spaces | Keep up to 9 Spaces, each with its own color, pinned tabs and folders. A Space has its own profile (sign-ins, history and extensions) or shares one with another Space. Ctrl+1 to Ctrl+9 switch between them. |
| Command bar | Press Cmd+T to search your tabs, history, search suggestions and menu commands. Type the start of a site and press Tab to search that site. |
| Link routing | Give a Space its sites, and a link from another app opens in the Space that owns it. |
| Peek | A link from a pinned tab to another site opens in a card over the page. |
| Little windows | Press Cmd+Opt+N to open a small window for a quick look, then move its page into a Space or close it. |
| Split View | Option+click a tab to show up to 4 tabs side by side. |
| Zap, Boost and Capture | Hide parts of a site for good, add your own CSS to a site, or copy part of a page as an image. |
| Chrome extensions | Add an extension with its Chrome Web Store link or id. Hush runs it on WebKit's extension support and fills in parts of the `chrome` API that WebKit lacks. Not every extension works. |
| Import from Arc | File > Import from Arc brings over each Arc Space's pinned tabs, folders and favorites, and each profile's history. |
| Sleeping tabs | A tab you have not shown for a while sleeps to free its memory. A quit keeps your tabs, Little windows and typed text for the next launch. |

## Work with Claude

These need [Claude Code](https://claude.com/claude-code) on your Mac.

| Feature | What you can do |
| --- | --- |
| Ask Claude | Press Cmd+E to open a panel beside the page and ask about what you are looking at. Hush lends Claude the shown tab to read, and you can add more tabs to the chat. |
| Tasks | Claude Code, or any MCP client, runs a browser job in one of your Spaces through hush-agent. A task's pages stay hidden, use that Space's sign-ins and reach only the hosts on the task's allow list. |
| Lend a tab | Press Cmd+Shift+L to lend Claude the tab you are on. A lent tab is read-only until you allow Claude to act. While an Ask Claude chat works in your tab, your clicks and keys stay out of the page until you press Take over, and Claude waits until you press Hand back. |
| Handoff | At a sign-in, a 2FA code, a passkey or a captcha, Claude stops and asks you to do the step. |
| Approve | Before a click that sends, posts, pays or deletes, Claude fills everything in and points at the button. Your own click is the final check. |

## What you need

- macOS 15.4 or later
- Xcode 27. Hush is built with Xcode 27.2, and older versions are untested.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- [Bun](https://bun.sh) at `~/.bun/bin/bun`, where its own installer puts it
- Claude Code, only for Ask Claude and tasks

## Build and install

1. Clone the repo and install the two Bun packages.

   ```sh
   git clone https://github.com/HlaKarki/hush.git
   cd hush
   (cd agent && bun install)
   (cd verify && bun install)
   ```

2. To sign with your own Apple developer team, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set your team id. Without that file the app signs ad hoc.

3. Run the install script.

   ```sh
   scripts/install-webkit
   ```

The script builds Hush in Release, runs the core scenarios against the build and puts it at `/Applications/Hush.app`.

While Hush runs, the script stages the build instead. Hush restarts into it when you are away, or at once when you choose Hush > Restart to Update. Hush takes an update only from the team that signed it, so with an ad hoc build, quit Hush before you run the script again.

Keep the checkout where it is after you install, because the installed app runs hush-agent from the checkout's `agent` folder.

Hush keeps its data in `~/Library/Application Support/Hush WebKit`. The `WebKit` in that name, in the script's name and in the `HushWebKit` scheme comes from an earlier Chromium build that is not in this repo.

## Connect Claude Code

Ask Claude inside Hush needs no setup. To let Claude Code in a terminal run tasks in Hush, do both steps from the checkout.

1. Add hush-agent as an MCP server.

   ```sh
   claude mcp add --scope user hush -e BUN_OPTIONS="--no-env-file --config=/dev/null" -- bun "$PWD/agent/src/main.ts"
   ```

   Keep the `BUN_OPTIONS` part. Claude Code starts hush-agent in the folder you opened it in, and without those two options bun loads that folder's `bunfig.toml` and `.env`, so a project you cloned could run its own code inside the agent. Setting the variable here also replaces a `BUN_OPTIONS` that the session inherited. If you added hush-agent with an earlier form of this command, run `claude mcp remove --scope user hush` and add it again.

2. Link the skill that tells Claude how to pick a Space, when to hand a step to you and when to ask for your approval.

   ```sh
   ln -s "$PWD/skills/hush-browser" ~/.claude/skills/hush-browser
   ```

## Develop

`scripts/check` runs everything a change must pass: the unit tests, the agent's type check and tests, the engine boundary check, a Debug build and the scenarios. The scenarios drive a test instance that sits off screen with its own profile, so a run never touches your Hush, your data or your focus.

| Command | What it runs |
| --- | --- |
| `scripts/check` | Everything |
| `scripts/check ./scenarios/boot.test.ts` | One scenario file |
| `swift test --package-path Packages/HushCore` | The core unit tests |
| `cd verify && bun run bench` | The memory and timing bench |

| Folder | What it holds |
| --- | --- |
| `Hush/EngineWebKit/` | The engine layer on `WKWebView`, and the only code that names WebKit types |
| `Hush/Shell/` | The window, the sidebar and the menus |
| `Hush/Agent/` | The control socket, tasks, lends and Ask Claude |
| `Packages/HushCore/` | Pure logic with no engine import, and its unit tests |
| `agent/` | hush-agent, the MCP server |
| `verify/` | The scenario harness and the bench |

[AGENTS.md](AGENTS.md) has the commands, the test policy and the conventions in full.

## License

Hush is released under the [MIT License](LICENSE). [NOTICE](NOTICE) lists the third-party material in the repo.

Hush is not affiliated with The Browser Company, Apple, Google or Anthropic.
