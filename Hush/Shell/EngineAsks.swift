import AppKit

// Web Inspector would open on the user's screen, so a test instance keeps which page asked for which panel here, and a gone page's record stays so a leak shows.
@MainActor
enum InspectorAsks {
    struct Ask {
        weak var page: HushPage?
        let id: Int
        var panel: String
    }

    private(set) static var open: [Ask] = []

    static func show(_ page: HushPage, _ panel: String) {
        if let at = open.firstIndex(where: { $0.id == page.sessionID }) { return open[at].panel = panel }
        open.append(Ask(page: page, id: page.sessionID, panel: panel))
    }

    static func close(_ page: HushPage) { open.removeAll { $0.id == page.sessionID } }

    static func shows(_ page: HushPage) -> Bool { open.contains { $0.id == page.sessionID } }
}

// Every real reason WebKit turns a float down lasts for the page, so a test arms one to reach a turn-down followed by a float Hush takes.
@MainActor
enum PiPTurnDowns {
    static var armed = 0
}
