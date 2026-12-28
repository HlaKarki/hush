# Hush

A personal Mac browser with Arc's feel, built so Claude can drive it. Pages run on WebKit through `WKWebView`. Hush is in alpha and is built from source.

Verify every change yourself with the tools below.

## Layout

- `Hush/EngineWebKit/`: HushEngine, HushProfile (with its `Profile*` files), HushBrowser and HushPage (with its `Page*` files) on `WKWebView`. The only code that names WebKit types, comments included, and `scripts/check` fails if any other folder does.
- `Hush/Shell/`: the window, sidebar and menus. `ShellView` is the root.
- `Hush/Agent/`: the control socket and its verbs, `AgentHost` (tasks), `Lends`, `ClaudeRuns` (Ask Claude).
- `Hush/*.swift`: `Spaces`, `Zaps`, `Boosts`, `SharedExtensions`, `StoreFetch`, `ExtensionUpdates`, `Updater`.
- `Packages/HushCore/`: pure logic with no engine import, so its tests run in about 2 s.
- `agent/`: hush-agent, the Bun MCP server Claude talks to. `skills/hush-browser/`: the skill that tells Claude how to use it.
- `verify/`: hush-verify, the Bun harness that launches a test instance and checks it. `bench` and the capability eval (`eval`) live there too.

A new overlay goes on `Later` (`Hush/Shell/Later.swift`) unless it shows at every launch. A one-line field is a `LineField`. A dim or a pointer-following view sets its layer's color and draws nothing. Nothing polls on a timer. A page script in `Hush/` reads the DOM and Hush's own globals through `PageDOM`, since a page's element names can stand in for them, and `scripts/check` fails on the common direct reads. A new script world comes from `ScriptWorld.make`. A private WebKit call is an `SPI` entry in `WebKitSPI` (`Hush/EngineWebKit/WebKitSPI.swift`), or for an alloc, a delegate or a swizzle a `responds(to:)` check through `WebKitSPI.check`, so a missing one logs one `webkit:` line and the caller keeps its fallback.

The `WebKit` in `HushWebKit`, `scripts/install-webkit`, the `Hush WebKit` support folder and the `dev.hla.hush.webkit` id dates from an earlier Chromium build that is not in this repo. Keep those names, since an installed Hush finds its data by them.

This file loads whole into every agent session, so it holds only what nearly every task needs. `scripts/check` fails when it passes 20 KB.

## Commands

- Everything: `scripts/check` (unit tests, engine boundary, quit checks, the Debug build, scenarios). One scenario: `scripts/check ./scenarios/boot.test.ts`.
- Build: `xcodegen generate -q --use-cache` after adding or removing Swift files, then `xcodebuild -project Hush.xcodeproj -scheme HushWebKit -configuration Debug -derivedDataPath build build -quiet`.
- Signing: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` to sign with your own team. Without it the app signs ad hoc. Hush takes an update only from the team that signed it, so a build signed ad hoc never updates a running Hush, and the update scenario checks that refusal instead of the swap.
- Unit tests: `swift test --package-path Packages/HushCore`, and `cd agent && bun test src` plus `./node_modules/.bin/tsc -p .` and `-p tsconfig.edge.json`, which fails when agent code outside `agent/src/edge/` uses anything only bun or node has.
- Scenarios: `cd verify && bun test --timeout 60000 ./scenarios/x.test.ts`. `HUSH_BUNDLE=<build>` picks the build (Debug by default) and `HUSH_RUN_DIR=<short folder>` the run folder, since a socket path over 103 bytes can't bind. Keep the leading `./`.
- Bench: `cd verify && bun run bench`. It appends to `bench/results-webkit.jsonl` and fails a number more than 10% over its budget in `bench/budgets-webkit.json`.
- Eval: `cd verify && bun run eval`. It sends each job in `verify/eval/jobs/` through Ask Claude on a test instance, on pages the job serves on 127.0.0.1, and a judge sorts each answer into right, honest, wrong or failed. It appends to `bench/eval-results.jsonl` and fails when a job's grade drops against the last run on the same model. It needs a Claude Code sign-in and spends real money, so `scripts/check` never runs it. `--calibrate` checks the judge against graded answers, and `--rejudge` regrades stored rows after the judge's prompt changes.
- Install: `scripts/install-webkit` builds Release, runs the core scenarios against it and installs it at `/Applications/Hush.app`. A running Hush gets the build staged as an update when one team signed both, so never quit a running Hush for an install. For a build with no team, the script says to quit Hush first. A profile that a team's Hush guards opens only for that team's builds, so the script refuses any other build at `/Applications`. Leave the tree alone until it prints `installed` or `staged`.
- Fresh clone or worktree: `bun install` in `verify/` and `agent/`. Keep the checkout out of `/tmp`: Launch Services hands no link to an app there, and Xcode records the path without `/private`, so the app link and Ask Claude scenarios fail.
- Bun only. macOS has no `timeout`, so wrap long commands in `perl -e 'alarm 300; exec @ARGV' <cmd>`.

## Verifying a change

- A test instance (`Hush --hush-test <dir>`) has its own profile, log and sockets, sits at x -20000 with the prohibited activation policy, and never takes the user's focus or clipboard. Launch it only through `verify/lib/hush.ts`. Never launch a Debug build outside the harness and never run `open` on one.
- `hush.state()` reads the shell, `hush.capture(label)` draws the window to a PNG to read, and `hush.key`, `type`, `click`, `drag`, `swipe` drive it.
- Never use `screencapture` or ScreenCaptureKit. `scripts/drive-shortcuts.swift` takes focus, so it runs only with the user's OK.
- A scenario checks a quit with `expectQuit(quit)`. `FAIL test instance became active` means rerun, not a bug.
- WebKit has no CDP, so pages are driven through the control socket.
- No test may touch the user's data, put a window on a screen, show a native menu or panel, or reach the network.

## Tests

Tests protect contracts. They don't pile up.

- Unit tests only for pure logic with real branching: Swift Testing in HushCore and Bun tests in `agent/`. Write them first.
- One contract scenario file per call stack, numbered S1 to S62 in the files' headers. It checks that stack's output, errors and effects against a real instance. Add a scenario file only for a new call stack.
- No test per bug. Fix the bug, and if a contract promise broke without a scenario noticing, extend that stack's scenario.
- No engine mocks, no pixel-diff assertions, no AppKit layout tests. Screenshots are evidence to read.
- A flaky check gets fixed or deleted the same day. Never retry in a loop.
- Budgets: unit tests under 2 s, scenarios under 2 minutes.
- A test window is never key, so an overlay view that takes clicks needs `acceptsFirstMouse` or a scenario's click misses it.
- A per-Space page count in `debug.state` drops even while the engine keeps the page, so leak checks read `counts.pages`.

## Conventions

- Commits: `type: area; what changed`, one line, no body, no attribution lines. Small commits.
- A change a user can see adds its line to `CHANGELOG.md` in the same commit, under the date it reaches main. Hush shows new lines in its What's New card and at `hush://changelog`, and `scripts/install-webkit` warns when a `feat` or `fix` since the installed build left the file alone.
- Comments only for a why or a gotcha the code can't show, one line, cause then "so".
- Stage explicit paths, never `git add -A`.
- Kill only pids whose binary is this repo's build.
- Every control whose click does what a shortcut does ends its tooltip with that shortcut, like "Ask Claude ⌘E", the way Arc's tooltips did. Set it with `MenuCommands.tip(title, action, tag:)`, which reads the key from the visible menu item with the same action, so the menu stays the only place a shortcut is written. A key with no menu item, like the command bar's ⌃X, comes from the table that handles it. A tooltip with more lines keeps the shortcut on the first. A control whose click differs from the key, like a tab row's X next to ⌘W, shows none. Debug state `tips` lists every visible button's tooltip as [label, tooltip].
