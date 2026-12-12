import AppKit
import HushCore

extension BrowserWindow {
    // A Little window in front acts first, then Claude's page, then the user's tab.
    func inWindow(_ act: (HushPage) -> Void) -> Bool { app.inLittle(act) || inClaudeCard(act) }

    // Reload, Back and Forward change the agent's page under it, so the user takes the task over first, like a click.
    func inClaudeCard(_ act: (HushPage) -> Void) -> Bool {
        guard let name = claudeTask, let task = agents.live[name], let shown = task.window.shown else { return false }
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
        guard claudeTask != nil else { return }
        leaveClaudePage()
    }
}
