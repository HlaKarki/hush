import AppKit
import HushCore

extension BrowserWindow {
    // A Little window in front acts first, then Claude's page, then the user's tab.
    func inWindow(_ what: String, _ act: (HushPage) -> Void) -> Bool { app.inLittle(act) || inClaudeCard(what, act) }

    // Reload, Back and Forward would change the page under Claude, so they work once the user has taken it over, like a click.
    func inClaudeCard(_ what: String, _ act: (HushPage) -> Void) -> Bool {
        guard let task = claudeTask.flatMap(agents.listed), let shown = task.window.shown else { return false }
        if task.isUsers { act(shown) } else { claudeHint(what) }
        return true
    }

    func claudeHint(_ what: String) {
        guard let name = claudeTask, stage?.claudeBar.hint(what) == true else { return }
        Log.line("claude page: \(what) held back, since Claude has \(name)")
    }

    // Ctrl+Tab lists Claude's page among the recent tabs, under a key no tab id can take.
    static func recentKey(task name: String) -> String { "claude:" + name }

    static func recentTask(_ key: String) -> String? {
        key.hasPrefix("claude:") ? String(key.dropFirst("claude:".count)) : nil
    }

    // Cmd+L and Cmd+T are about the user's own browsing, so Claude's page goes back to its tab first.
    func endPeek() {
        guard claudeTask != nil else { return }
        leaveClaudePage()
    }
}
