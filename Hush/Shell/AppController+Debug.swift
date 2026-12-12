import AppKit
import HushCore

extension AppController {
    func tabs(holding id: String) -> SpaceTabs? {
        spaceTabs.values.first { $0.list.tab(id) != nil }
    }

    func profile(holding id: String) -> HushProfile? {
        tabs(holding: id)?.browser.profile
    }

    // The sleep timer runs an hour or more, so a scenario puts a hidden tab to sleep itself.
    func debugSleep(_ id: String) async -> Bool {
        guard let page = tabs(holding: id)?.pages[id] else { return false }
        return await withCheckedContinuation { continuation in page.discard { continuation.resume(returning: $0) } }
    }

    func debugPressure(_ level: SleepPolicy.Pressure) { tabSleep.pressure(level) }

    func debugHiddenFor(_ id: String, seconds: TimeInterval) -> Bool {
        guard let page = tabs(holding: id)?.pages[id] else { return false }
        tabSleep.debugAge(page, by: seconds)
        return true
    }

    // Only the page's own worlds can show that a lent tab went back to the user with nothing of the agent left on it.
    func debugAgentLeft(_ id: String) async throws -> JSON {
        guard let page = tabs(holding: id)?.pages[id] else { throw ControlFailure("no_page", "tab \(id) has no page") }
        return await driven(page).agentLeftovers()
    }

    // A SIGKILL is what a real crash looks like to WebKit, where the shell's chrome://kill ends the process through WebKit's own call.
    func debugKill(_ id: String) throws -> Int32 {
        guard let page = tabs(holding: id)?.pages[id] else { throw ControlFailure("no_page", "tab \(id) has no page") }
        return try debugKill(page, named: "tab \(id)")
    }

    // A task's pages sit in no Space's tabs, so a test names the task and the kill takes the page it shows, else its newest.
    func debugKill(task name: String) throws -> Int32 {
        guard let task = agents.live[name], let page = task.window.shown ?? task.window.pages.last else {
            throw ControlFailure("no_page", "task \(name) has no page")
        }
        return try debugKill(page, named: "task \(name)'s page")
    }

    // The report leaves the content process running, so a reload after it loads in that same process.
    func debugProcessEnd(tab: String?, task: String?, reason: Int) throws {
        let page: HushPage?
        if let task {
            page = agents.live[task].flatMap { $0.window.shown ?? $0.window.pages.last }
        } else if let tab {
            page = tabs(holding: tab)?.pages[tab]
        } else {
            throw ControlFailure("bad_args", "args needs a tab or a task")
        }
        guard let page else { throw ControlFailure("no_page", "\(task.map { "task \($0)" } ?? "tab \(tab ?? "")") has no page") }
        driven(page).reportProcessEnd(reason: reason)
    }

    func debugKill(_ page: HushPage, named name: String) throws -> Int32 {
        let pid = driven(page).contentProcess
        guard pid > 0, pid != getpid() else { throw ControlFailure("no_process", "\(name) has no content process") }
        // WebKit can run two same-site pages in one content process, so a kill that would crash another page refuses instead.
        if let other = pages(in: pid, besides: page).first {
            throw ControlFailure("shared_process", "\(name)'s content process \(pid) also runs \(other)")
        }
        kill(pid, SIGKILL)
        return pid
    }

    // The engine holds every page whatever shows it, a Peek's included, so the check reads its list and no kind slips past.
    func pages(in pid: Int32, besides page: HushPage) -> [String] {
        engine.pages.filter { $0 !== page && driven($0).contentProcess == pid }.map { other in
            if let tab = tabID(of: other) { return "tab \(tab)" }
            return other.address?.host().map { "a page at \($0)" } ?? "a blank page"
        }
    }
}
