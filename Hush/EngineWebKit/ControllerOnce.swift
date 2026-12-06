import WebKit

// A page a task's page opens shares its controller, and adding a handler name twice throws, so each controller is set up once.
@MainActor
final class ControllerOnce {
    private let seen = NSHashTable<WKUserContentController>.weakObjects()
    private var lent: [ObjectIdentifier: Int] = [:]

    func has(_ controller: WKUserContentController) -> Bool { seen.contains(controller) }

    func first(_ controller: WKUserContentController) -> Bool {
        guard !seen.contains(controller) else { return false }
        seen.add(controller)
        return true
    }

    func lend(_ controller: WKUserContentController) -> Bool {
        let key = ObjectIdentifier(controller)
        lent[key, default: 0] += 1
        return lent[key] == 1
    }

    func release(_ controller: WKUserContentController) -> Bool {
        let key = ObjectIdentifier(controller)
        guard let count = lent[key] else { return false }
        guard count == 1 else { lent[key] = count - 1; return false }
        lent[key] = nil
        return true
    }
}
