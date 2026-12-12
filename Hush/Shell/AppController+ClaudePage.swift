import AppKit
import HushCore

extension AppController {
    // A Little window in front acts first, then Claude's page, then the user's tab.
    func inWindow(_ act: (HushPage) -> Void) -> Bool { inLittle(act) || inClaudeCard(act) }

    // Reload, Back and Forward change the agent's page under it, so the user takes the task over first, like a click.
    func inClaudeCard(_ act: (HushPage) -> Void) -> Bool {
        guard let name = main.claudeTask, let task = agents.live[name], let shown = task.window.shown else { return false }
        agents.touch(task)
        act(shown)
        return true
    }

    // Ctrl+Tab lists Claude's page among the recent tabs, under a key no tab id can take.
    static func recentKey(task name: String) -> String { "claude:" + name }

    static func recentTask(_ key: String) -> String? {
        key.hasPrefix("claude:") ? String(key.dropFirst("claude:".count)) : nil
    }

    // Cmd+L and Cmd+T are about the user's own browsing, so Claude's page goes back to its tab first.
    func endPeek() {
        guard main.claudeTask != nil else { return }
        leaveClaudePage()
    }

    // A second press can come seconds after the first, so the ask and its note last long enough to notice, read and press.
    static let quitAsk: TimeInterval = 4

    // Cmd+Q sits next to Cmd+W and ends agent tasks and downloads, so the key asks for a second press the way Chrome's Warn Before Quitting does.
    func quitKey(_ event: NSEvent, toast: Toast?) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "q",
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, let toast else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= quitArmed else { return false }
        quitArmed = now + Self.quitAsk
        toast.show("Press ⌘Q again to quit", .note, seconds: Self.quitAsk)
        Log.line("quit asks for a second press")
        return true
    }
}
