# Changelog

Notable changes to Hush, newest first. Hush has no version numbers yet, so each entry carries the date it reached `main`.

## 2026-12-28

### Fixed

- Claude can read and click a page that has an element named `__hush`. It could do neither before.
- The copy button and time under an older Ask Claude answer now follow a scroll too, so they show under the turn the pointer is on without a move of the mouse. Text you selected stays selected when you press Copy under an answer.
- When Claude acts on something it saw in a page, it acts on that very thing or looks again first. After a long pause, a reload or a frame that came and went, it could act on something else.
- A Claude step on a tab you lent sends the page nothing more once the step ends, and Claude hears how many of its calls were still running then.

## 2026-12-27

### Added

- A private window takes known tracking codes, like `gclid` and `fbclid`, off every address it opens, typed and pasted ones too. The rest of the address stays as it was.
- Claude can open a task's first page in the same step that starts the task, so it gets to work a step sooner.

### Changed

- Claude no longer opens a file on your Mac by its address. A task that may go anywhere could do that before. To show Claude a local page, open it in a tab and lend Claude the tab, or have Claude serve it on 127.0.0.1.
- The code Claude runs on a page now gets Hush's own `URL` and `Buffer` in place of Bun's. They answer the same for addresses, text, base64 and hex. Some of what only Bun's had is gone. `Buffer` no longer reads or writes numbers, as `readUInt32BE` did, swaps bytes, handles UTF-16 or has `copyBytesFrom`, and such a call fails with an error that names it. Bun's file functions no longer take a `URL` as a path. A `URLSearchParams` sent as the body of a `fetch` no longer sets the form content type, so the code sets that header itself.
- Once you have had a task's page, because you took it over, answered a sign-in or gave an OK, the code Claude runs next can't use a page object it kept from before. It gets an error that says you had the page and how to take it again.

### Fixed

- On a few pages Hush missed a password you typed, so Claude could read it. Hush hides it there too now. An approval's outline and the scroll keys on Claude's page also work on a few pages where they failed. On macOS 27, Claude also reads and clicks the whole page on a few pages where it saw only a part or its clicks failed.
- Find in Page, Zap, a video's full screen, Close in Picture in Picture and the "Leave this page?" ask work on a few pages where they did nothing. On those pages a tab also stays awake while it holds text you typed.
- When you stop lending Claude a tab, or keep a page of a task that ended, the answer of a script Claude left waiting there no longer reaches Claude.
- An Ask Claude chat stays where you scroll it while an answer comes in, by keys too. A scroll right after the button back to the end, or a very small one, was pulled back down.
- An Ask Claude chat you read at its end stays at its end when the window gets shorter, and switching chats right after the button back to the end no longer moves the other chat.
- The text of an Ask Claude chat holds still while the pointer moves over it. The copy button and time under an older answer pushed the rest of the chat down each time they showed. Now every turn keeps room for them, so the gaps between turns are larger and even. Text selected in an answer stays selected as the pointer moves, and an older turn that failed drops its Try again button when the next question is sent.
- A damaged line in the log of recent history no longer empties your history. Hush skips that line, keeps every other page and leaves a copy of the damaged file beside it.
- Pages Hush couldn't save, for example on a full disk, are saved with the next page that works. A quit before that still loses them.
- Delete Browsing Data now also removes the copies Hush keeps of a damaged history file, since they hold old addresses.
- Delete Browsing Data tells you when it couldn't delete the history saved on your Mac. All Time also deletes a history file Hush can't open, and the site searches and zoom levels saved in that file go with it.
- Opening another Space for the first time no longer freezes the window you are in while Hush reads that Space's history.
- Pages from your history come up in the command bar much sooner when your history is large. With 67,000 pages, ranking them for a key in plain letters took 0.4 to 0.9 seconds, and now it takes about 20 ms.
- What you type in a private window's command bar stays on your Mac until you press Return. It used to go to Google as you typed.
- A site can no longer use its tab icon to tell that a private window, or another Space with its own sign-ins, is yours. A cookie it set with the icon came back from every one of them until Hush quit, and one connection could carry the icons for all of them.
- A step of Claude's that runs out of time or that you cancel stops there. It could go on clicking and typing in the page before. Time a page's dialog waits for an answer no longer counts against the step.
- Claude can go on once a page's own content is there, so a slow image or ad no longer holds it up. Its wait for that used to last until the whole page had loaded.
- Claude waits for the page it goes back or forward to, and for the answer when the page it leaves asks "Leave this page?". It hears when its allow list blocks the page it goes to. It used to read the page it was leaving.
- Claude's steps on a long page are faster when something changes both near its top and far below. A long page of look-alike rows that can't be clicked, such as a table behind a dialog, could come back to Claude whole after such a step, and now only what changed does.
- Claude hears when a mouse button it pressed is still down, as after a drag that stops halfway, and how to let it go.
- Claude hears which argument it got wrong when it calls one of Hush's tools badly. Hush used to ignore the argument and carry on without it.
- Claude's clicks land in a frame the page shrinks, zooms or turns, such as a scaled preview. They used to miss.
- Claude hears when it clicked a disabled button, where before the click looked like it worked.
- The README's command for adding Hush to Claude Code in a terminal now stops a project folder from loading its own code into Hush's agent. If you added Hush with the old command, remove it and add it again with the new one.
- Delete Browsing Data says it is done once the saved data is gone. Open tabs then empty their own copies in memory, and waiting for every one of them could take a long time on a busy Mac.
- A desktop app's helper that an extension starts, such as a password manager's, no longer gets into files just because Hush may open them. macOS now checks the helper on its own.
- A Web Store extension's background script could lose its connection to a desktop app when Hush freed memory, with no word to the script. Hush freeing memory no longer closes the connection while the script still listens on it, except in some scripts, such as those built as modules.
- A bad request from another program, or a page's bad answer to a step of Claude's, can no longer end Hush. The program or Claude gets an error, and Hush carries on. The same goes for a bad extension file, which Hush refuses to add, and for a bad message from a desktop app's helper that an extension starts, which closes that helper's connection. Hush also refuses a very large answer from a page now, and tells Claude to ask for less or to take it in parts.
- A step of Claude's that types or sends text cut in the middle of an emoji works, with � where the half was. Hush used to refuse the whole step.
- When Claude reads NaN or Infinity from a page, it gets null. That step and every step after it used to get no answer.
- One answer from Hush that Claude's side can't read no longer hangs the steps after it. Every step waiting at that moment fails at once, and later steps work. If one of them was waiting for you to sign in or approve something, Hush keeps asking and Claude still gets your answer.
- Claude's step fails at once when waiting can't help, for example when it reads too much of a page at a time or the page is gone. It used to try again for 10 seconds first.

## 2026-12-26

### Changed

- Claude's page ignores your clicks and keys while Claude has it, so a stray click no longer stops Claude. The strip above it says so and lights Take over, which gives you the page. Scrolling and Copy Link still work.
- Take over and Hand back are one button, and ⌘⇧L does the same from the keyboard. Pause is gone, since Take over does what it did.
- The strip and the row say who has the page: "You have this page", with Yours on the row.
- A page of Claude's that you have works like your own tab. Its dialogs, permission prompts and sign-ins come to you, an upload opens the file picker, a download lands in your Downloads folder, and a link outside Claude's allow list opens.
- Hand back wakes Claude, so it carries on without you telling it in the terminal. While Claude waits for the page, the page and its row show an orange dot.
- You can end a task of Claude's with the X on its row or End Task in the row's menu. Hush asks first only while Claude is working, and Claude hears that you ended it.
- When Claude finishes while you have its page open, the page stays and says "Claude is done". Close puts it away. A page you only watched closes when you leave it, and one you took over waits for you, marked Done in the sidebar.
- A task whose Claude session is gone leaves the sidebar after 10 minutes, even one you took over, and a finished task no longer keeps Hush from updating by itself.
- A tab an Ask Claude chat works in ignores your clicks and keys too, until you press Take over on its pill or ⌘⇧L. Claude then waits until you hand the tab back, where before a stray click ended its work there. The tab's row shows an orange dot while Claude waits for you or wants your OK.

### Fixed

- Claude typing in its page no longer moves your keyboard there, so what you type in the Ask panel beside it stays in the panel.
- What you type into a page's prompt box stays there when you leave the tab and come back.
- Claude no longer loses its place in a field when you click away from the page or its page comes into view.
- Claude no longer gives up on a task when its Space takes more than 15 seconds to open on a busy Mac.
- macOS no longer slows Hush down while Claude works in it and you are in another app.
- Claude can empty a field and select all of it with ⌘A. Both failed on every page.
- Claude no longer asks for your OK or your help a second time when you answered after it stopped waiting.
- A shortcut Claude presses no longer runs one of your extensions.
- You can pick a file to upload in a tab you lent to Claude, where the file picker never opened.
- After you hand a page back, its row shows Claude at work only once Claude acts on it.
- Hush no longer freezes for a moment while the Mac checks a site's certificate.
- An extension that locks itself when you leave the Mac, like a password manager, no longer freezes Hush for up to 2 seconds.
- A busy disk no longer freezes Hush while it writes its log.
- Saving a site's icon no longer holds Hush up while the page loads.
- A task no longer stays in the sidebar when the Claude session that asked for it left before its Space opened.
- Claude no longer waits 2 seconds after each click and key in a frame inside a page, such as an embedded editor or form.
- A password stays hidden from Claude in a frame inside a web component too, where Claude could read back what was typed.
- When a chat needs you while you have another of Claude's pages open, that page stays in front and the chat asks in the panel.
- When a page of Claude's crashes while you have it, Hush says so and Claude carries on. The task used to wait for a page that was gone.
- A right click on Back or Forward over a page of Claude's lists that page's history. It listed the history of your own tab behind it.
- ⌘Z in a page still works after you look at another tab and come back. It did nothing there before.
- On a page Claude filled in, ⌘Z takes back one of Claude's edits at a time once you have the page.
- ⌘Z in the address field or the Ask panel no longer undoes what you typed in the page.
- A page that opens its print sheet by itself no longer takes the keyboard from the address field while you type there.
- When a chat wants your OK in one of your tabs, its pill moves out of the way of the button it asks you to press.
- A running chat's Show page link goes as soon as Claude's page is in front, and comes back as soon as you leave it.
- A tab you open, or lend to Claude, just as Hush puts it to sleep no longer goes blank.

## 2026-12-15

### Added

- Hush > What's New in Hush opens this list as a page. The command bar finds it when you type changelog or release notes.
- When an update brings changes you haven't seen, a card above the Space bar names them. See All opens the list, and the close button hides the card until the next update with changes.

### Changed

- An update no longer shows a toast with the build's commit, and an update with nothing new stays quiet.

### Fixed

- An extension that talks to a desktop app, such as a password manager, no longer freezes Hush while that app is slow to start.

## 2026-12-13

### Added

Screen size mode:

- View > Developer > Screen Size (⌃⌘R) shows the page at a device size without changing the page. The list holds Phone (390 × 844), Small phone (375 × 667), Tablet (820 × 1180), Laptop (1280 × 800) and Desktop (1440 × 900), and you can type any width and height.
- The page sees the size you picked: `innerWidth` and media queries match it. The frame fits the window at a zoom the bar shows, or shows at 100% and scrolls.
- You can drag the frame's edges, rotate it, save a size for later and switch on a phone user agent, which reloads the page once.
- Developer Tools dock beside the frame, and Capture takes the shot at the width you picked.
- The mode stays with its tab through tab switches, a sleeping tab and navigation. Turn Off Screen Size, or ⌃⌘R again, ends it.

Extensions:

- An Extensions menu between Spaces and Window holds Manage Extensions, Find Extensions, Add Extension to Hush and a submenu per extension. Each submenu opens the extension, opens its options, shows its toolbar button or turns it off. The command bar finds every item.
- The puzzle button always shows. It opens a list of your extensions, each with a switch that shows or hides its toolbar button.
- The Extensions page (`hush://extensions`) has a list with search, a status line for updates and a page for each extension. That page shows what the extension can do, where it runs, its toolbar button, its shortcut and its options. With no extensions, the page offers Bitwarden and uBlock Origin Lite to add with one click each.
- You can turn an extension off without removing it. Its data and permissions stay.
- On a Chrome Web Store item page, the store's own button reads Add to Hush, counts the download and ends on Added to Hush. A failed add says why and offers Try Again.
- The add question opens under the button you clicked, says which parts of the extension won't work in Hush, and starts with All Spaces on. An extension with such parts reads Limited in Hush.
- After an add, a note points once at the new toolbar button.
- Keep This Version holds an update back until a newer version arrives, and a waiting update lists what it adds.
- Developer options show ids, versions, an unpacked extension's folder with Reload, and the Chrome calls an extension made that Hush lacks.
- Extensions can run in private windows. Run in private windows is a switch on each extension's page, and a private window's puzzle list offers Turn On for the extensions that are off there. A private window uses the same running extension and data as its Space's main window. A permission granted on a private tab is kept in memory only and ends when the last private window closes. An extension's own pages open in the main window, and a private window can't add an extension.

### Changed

- Remove takes an extension out of every Space.
- The Extensions page turns an extension on or off for each group of Spaces, and Add to Spaces you make later decides whether new Spaces get it. The All Spaces items left the toolbar button's menu.
- An extension that is off gets no update until it is on again.

### Fixed

- Claude's clicks, pointer moves and screenshots land in the right place on a zoomed page.
- An extension whose background worker is a module, such as uBlock Origin Lite, no longer stops on a stack overflow.
- An extension's `chrome.tabs.setZoom` changes the site's zoom, so the zoom badge and the site's other tabs follow it, and `chrome.tabs.getZoom` reads that zoom.
- The puzzle button draws at the same size and in the same gray as the toolbar's other icons. It drew larger, darker in light mode and dimmer in dark mode.
- The Downloads button's arrow draws in the label color. It drew dimmer in dark mode.
