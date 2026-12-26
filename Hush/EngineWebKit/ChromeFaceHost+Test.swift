import WebKit

extension ChromeFaceHost {
    // The ops only a test instance sends, so a scenario can read and steer what the face does from the page.
    func answerTest(_ op: String, _ asked: [String: Any], face: Face, reply: @escaping (Any?, (any Error)?) -> Void, refuse: (String) -> Void) -> Bool {
        let id = face.id
        switch op {
        case "test.error":
            // A test instance only runs the scenario's own builds and a probe's, so their words may reach the log, cut short.
            let place = (asked["where"] as? String ?? "?").prefix(20)
            let text = String(describing: asked["text"] ?? "").replacingOccurrences(of: "\n", with: " ").prefix(300)
            Log.line("webkit: extension \(id)'s \(place) threw: \(text)")
            reply(nil, nil)
        case "test.background":
            guard let context = (asked["id"] as? String).map({ owner?.context($0) }) ?? face.context else { return reply(nil, nil) == () }
            guard let runs = context.backgroundRuns else { return refuse("WebKit has no background view to read.") == () }
            reply(runs, nil)
        case "test.command":
            guard let command = face.context.commands.first(where: { $0.id == asked["name"] as? String }) else { return reply(false, nil) == () }
            face.context.performCommand(command)
            reply(true, nil)
        case "test.ports":
            reply(face.ports.count, nil)
        case "test.dropWake":
            face.dropWakes = asked["count"] as? Int ?? 1
            face.retryAfter = max((asked["every"] as? NSNumber)?.doubleValue ?? Self.wakeAgainAfter, 0.01)
            reply(nil, nil)
        case "test.armed":
            reply(idle.armed, nil)
        case "test.relay":
            reply(face.relay != nil, nil)
        case "test.relayFails":
            face.failRelay = true
            reply(true, nil)
        case "test.seen":
            reply(face.seen.merging(["queued": face.queued.count]) { $1 }, nil)
        case "test.kill":
            let which = asked["which"] as? String
            reply(which == "relay" ? face.relay?.kill() ?? false : face.offscreen.map { FacePage.kill($0.view) } ?? false, nil)
        case "test.holdFrees":
            owner?.holdFrees = asked["on"] as? Bool == true
            reply(true, nil)
        case "test.allHosts":
            reply(face.context.hasRequestedOptionalAccessToAllHosts, nil)
        case "test.holdLoads":
            owner?.holdLoads = asked["at"] as? String
            reply(true, nil)
        case "test.uninstall":
            // The uninstall can close the page that asked, so it answers first.
            let gone = asked["extension"] as? String ?? id
            reply(true, nil)
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.owner?.uninstall(gone) } }
        case "test.config":
            // FaceRelay sets the content controller of the configuration it reads, so a test checks the read is a copy.
            guard let first = face.context.webViewConfiguration, let second = face.context.webViewConfiguration else { return reply(nil, nil) == () }
            let shared = first.userContentController
            first.userContentController = WKUserContentController()
            reply(["copies": first !== second, "kept": second.userContentController === shared,
                   "again": face.context.webViewConfiguration?.userContentController === shared], nil)
        case "test.idle":
            idle.stand(idle: (asked["idle"] as? NSNumber)?.doubleValue ?? 0, locked: asked["locked"] as? Bool == true)
            lookIdle()
            reply(nil, nil)
        case "test.lock":
            let name = asked["locked"] as? Bool == true ? idle.lockNames.locked : idle.lockNames.unlocked
            DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
            reply(nil, nil)
        default:
            return false
        }
        return true
    }
}
