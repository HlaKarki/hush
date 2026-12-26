import AppKit
import HushCore

extension BrowserWindow {
    // A Little window in front acts first, then Claude's page, then a tab Claude works in, then the user's tab.
    func inWindow(_ what: String, _ act: (HushPage) -> Void) -> Bool { app.inLittle(act) || inClaudeCard(what, act) || inDrivenTab(what) }

    func inDrivenTab(_ what: String) -> Bool {
        guard let lend = page.flatMap({ agents.lends.lend(for: $0) }), lend.drive == .driving else { return false }
        driveHint(lend.name, what)
        return true
    }

    func driveHint(_ name: String, _ what: String) {
        guard stage?.driveViews.first(where: { $0.lend == name })?.view.pill.hint(what) == true else { return }
        Log.line("claude page: \(what) held back, since Claude has \(name)")
    }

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

    // A page the user has asks over that page alone, so Hand back in the strip stays in reach.
    func claudeDialogs() -> CardDialog? {
        if let claudeDialog { return claudeDialog }
        guard let window, let area = stage?.claudeView.pageArea else { return nil }
        let dialogs = CardDialog(window: window)
        area.addSubview(dialogs.view)
        dialogs.view.pin(to: area)
        dialogs.onAnswered = { [weak self] in self?.focusPage() }
        dialogs.keyboardTaken = { [weak self] in self?.appAsk?.showing != nil }
        dialogs.view.onShown = { [weak self] in self?.toast?.settle() }
        claudeDialog = dialogs
        return dialogs
    }

    func coverPrompt() {
        let task = claudeTask.flatMap(agents.listed)
        let theirs = task?.usersHave == true
        permissionPrompt?.cover(with: theirs ? task?.window.shown : nil, suppressed: claudeTask != nil && !theirs)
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
