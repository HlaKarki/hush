import HushCore
import WebKit

extension ChromeFaceHost {
    final class Port {
        let port: WKWebExtension.MessagePort
        var listening: Set<String> = []
        var worker = false
        init(_ port: WKWebExtension.MessagePort) { self.port = port }
    }

    // A context's id and its document's id live on one entry that holds the page weakly, so a freed page's ids go with it.
    final class Named {
        weak var object: AnyObject?
        let id = UUID().uuidString
        private var document: (url: String, id: String)?

        init(_ object: AnyObject?) { self.object = object }

        func document(at url: URL) -> String {
            if let document, document.url == url.absoluteString { return document.id }
            let made = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            document = (url.absoluteString, made)
            return made
        }
    }

    final class Logs {
        var missed: Set<String> = []
        var misses = LogCap(ChromeFaceHost.logMost)
        var fails = LogCap(ChromeFaceHost.logMost)
        var drops = LogCap(ChromeFaceHost.logMost)
        var forgets = LogCap(ChromeFaceHost.logMost)
        var rules = LogCap(ChromeFaceHost.logMost)
        var timed = LogCap(ChromeFaceHost.logMost)
        // AdGuard sends about ten calls that change nothing each time it sets up, so those get a cap of their own and a real change still logs.
        var same = LogCap(ChromeFaceHost.logMost)
        var late = LogCap(ChromeFaceHost.logMost)
    }

    final class Face {
        let id: String
        let context: WKWebExtensionContext
        let original: [String: Any]
        var permissions: FacePermissions
        var ports: [ObjectIdentifier: Port] = [:]
        var queued: [(event: String, args: [Any], at: TimeInterval)] = []
        var notes: [String: [String: Any]] = [:]
        var noteOrder: [String] = []
        var idle = IdleWatch()
        var offscreen: FacePage?
        var relay: FaceRelay?
        var failRelay = false
        var sockets: [Int: (port: ObjectIdentifier, sid: Int)] = [:]
        let logs: Logs
        private var named: [ObjectIdentifier: Named] = [:]
        let background = Named(nil)
        // The worker lets its port go when idle, so what it listens to outlives the port and decides whether an event wakes it.
        var listening: Set<String> = []
        var learned = false
        // What the worker last said it listens to at a wake, nil until it answers one of the current burst's wakes.
        var said: Set<String>?
        var wokeAt: TimeInterval = -.infinity
        private var wakes = 0
        private var wakeAgain: DispatchWorkItem?
        var dropWakes = 0
        var retryAfter = ChromeFaceHost.wakeAgainAfter
        var rest: DispatchWorkItem?
        // A test reads what the extension asked for, since WebKit says nothing of what keeps a worker running.
        var seen: [String: Int] = [:]

        init(id: String, context: WKWebExtensionContext, original: Data, revealed: Set<String>, logs: Logs) {
            self.id = id
            self.context = context
            self.logs = logs
            let fields = (try? JSONSerialization.jsonObject(with: original, options: .json5Allowed)) as? [String: Any] ?? [:]
            self.original = fields
            permissions = FacePermissions(original: original, revealed: revealed)
        }

        func listens(_ event: String) -> Bool { listening.contains(event) || ports.values.contains { $0.listening.contains(event) } }

        // One wake covers a burst of events, since the worker takes every queued one once it says what it listens to.
        @MainActor func wake() {
            // WebKit says nothing of a command that never reached the worker, so events still waiting later bring another wake.
            if wakeAgain == nil {
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.tryAgain() } }
                wakeAgain = work
                DispatchQueue.main.asyncAfter(deadline: .now() + retryAfter, execute: work)
            }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - wokeAt > 2 else { return }
            wokeAt = now
            if dropWakes > 0 {
                dropWakes -= 1
                seen["wake dropped", default: 0] += 1
                return
            }
            seen["wake", default: 0] += 1
            // WebKit starts a stopped worker for a command only while it counts a command listener there, so a stopped worker is loaded outright.
            if context.backgroundRuns != false, let command = context.commands.first(where: { $0.id == ChromeFace.wakeCommand }) { return context.performCommand(command) }
            context.loadBackgroundContent { [id] error in
                if let error { Log.line("extension \(id) didn't start its background for an event: \((error as NSError).code)") }
            }
        }

        @MainActor private func tryAgain() {
            wakeAgain = nil
            let now = ProcessInfo.processInfo.systemUptime
            queued.removeAll { now - $0.at >= ChromeFaceHost.queueFor }
            guard !queued.isEmpty else {
                wakes = 0
                said = nil
                return
            }
            guard wakes < ChromeFaceHost.wakeTries else {
                forgetUnheard()
                defer { (queued, wakes, said) = ([], 0, nil) }
                guard !queued.isEmpty else { return }
                seen["drop", default: 0] += 1
                // A worker that never wakes drops an event every 20 s, so each extension logs only so many.
                logs.drops.say("webkit: extension \(id)'s worker didn't wake for \(queued.count) events, so they're dropped",
                               last: "webkit: extension \(id)'s worker dropped events \(ChromeFaceHost.logMost) times, so Hush logs no more of its drops this launch")
                return
            }
            wakes += 1
            wokeAt = -.infinity
            wake()
        }

        // A worker that listens only on demand starts without those listeners, so Hush stops waking it for a name it leaves out.
        @MainActor private func forgetUnheard() {
            guard let said else { return }
            for name in Set(queued.map(\.event)).subtracting(said).sorted() {
                queued.removeAll { $0.event == name }
                guard listening.remove(name) != nil, name.allSatisfy({ $0.isLetter || $0 == "." }) else { continue }
                logs.forgets.say("webkit: extension \(id)'s worker no longer listens to \(name), so Hush wakes it for that no more",
                                 last: "webkit: extension \(id)'s worker stopped listening \(ChromeFaceHost.logMost) times, so Hush logs no more of that this launch")
            }
        }

        func answered() {
            learned = true
            wokeAt = -.infinity
        }

        func settled() {
            wakes = 0
            said = nil
            wakeAgain?.cancel()
            wakeAgain = nil
        }

        func end() {
            rest?.cancel()
            wakeAgain?.cancel()
        }

        func name(of object: AnyObject) -> Named {
            named = named.filter { $0.value.object != nil }
            if let known = named[ObjectIdentifier(object)], known.object === object { return known }
            let made = Named(object)
            named[ObjectIdentifier(object)] = made
            return made
        }
    }
}

extension LogCap {
    @discardableResult
    mutating func say(_ text: @autoclosure () -> String, last: @autoclosure () -> String) -> Bool {
        say(text(), last: last(), to: { Log.line($0) })
    }
}
