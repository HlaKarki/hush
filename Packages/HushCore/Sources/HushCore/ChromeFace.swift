import CryptoKit
import Foundation

// A Chrome Web Store build expects Chrome, so Hush on WebKit loads its stand-ins first and keeps what the build shipped untouched but the manifest.
public enum ChromeFace {
    // The stand-ins reach Hush through native messaging to this name, which no helper manifest can claim since Hush answers it first.
    public static let host = "dev.hla.hush.face"
    // Goes before the helper's name a worker connects to, and no helper's name holds a colon.
    public static let workerMark = "worker:"
    public static let folder = "hush-face"
    public static let workerName = "hush-face-worker.js"
    // WebKit's lookups need the worker's global chrome, so the build reads the stand-in through a global binding this file declares.
    public static let scopeName = "scope.js"
    public static let scopeSource = "let chrome = globalThis[Symbol.for('hush.face.chrome')] || globalThis.chrome;\n"
    // WebKit delivers a command to a running worker and wakes a stopped one for it, so Hush reaches a resting worker through this one.
    public static let wakeCommand = "hush-face-wake"
    // An extension's page reads its config from the manifest WebKit loaded, under this key, so no page reads a file the build could ship.
    public static let pageField = "hush_face"
    // A face from an older Hush is made again at the next load, so a change to the stand-ins reaches every extension.
    public static let version = 2
    // Chrome 157's own agent on a Mac, so a build that reads its platform from the agent takes its Chrome path.
    public static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36"
    static let native = "nativeMessaging"

    public enum Refusal: Error, Equatable {
        case unreadable
        // The build already ships a file where the face goes, so it loads as it came.
        case taken
    }

    public struct Worker: Equatable, Sendable {
        public let path: String
        public let source: String
    }

    public struct Face {
        public let manifest: Data
        public let worker: Worker?
        public let added: [String]
        // The worker has no synchronous fetch, so it reads the config as a script, and a page reads the same object as JSON.
        public let config: String
        public let stamp: Data
        // Only a classic worker shares its global bindings with the build's script, so only one gets the scope.
        public let scoped: Bool
        // A worker Hush couldn't read leaves its answer out of the mark, so the next load scans it again.
        public let mark: Mark
    }

    // A global binding beside the build's own declaration of chrome would stop its script, so such a build reads WebKit's chrome.
    public static func declaresChrome(_ data: Data) -> Bool {
        data.withUnsafeBytes { text in
            func named(_ word: [UInt8], at i: Int) -> Bool {
                i + word.count <= text.count && word.indices.allSatisfy { text[i + $0] == word[$0] }
            }
            func spaces(from i: Int) -> Int {
                var i = i
                while i < text.count, space(text[i]) { i += 1 }
                return i
            }
            func chrome(at i: Int) -> Bool { named(chromeName, at: i) && (i + chromeName.count == text.count || !word(text[i + chromeName.count])) }
            for i in 0..<text.count {
                let c = text[i]
                if c == UInt8(ascii: ",") {
                    let at = spaces(from: i + 1)
                    guard named(chromeName, at: at) else { continue }
                    let sign = spaces(from: at + chromeName.count)
                    if sign + 1 < text.count, text[sign] == UInt8(ascii: "="), text[sign + 1] != UInt8(ascii: "=") { return true }
                    continue
                }
                guard declarerStarts.contains(c), i == 0 || !(word(text[i - 1]) || text[i - 1] == UInt8(ascii: ".")),
                      let declarer = declarers.first(where: { named($0, at: i) }) else { continue }
                var end = i + declarer.count
                var star = false
                if declarer == declarers.last {
                    let at = spaces(from: end)
                    if at < text.count, text[at] == UInt8(ascii: "*") { (end, star) = (at + 1, true) }
                }
                let at = spaces(from: end)
                if at > end || star, chrome(at: at) { return true }
            }
            return false
        }
    }

    // importScripts runs every file in the worker's one global scope, so a declaration in any file it names counts. Nil when Hush can't read the worker.
    static func declaresChrome(worker path: String, read: (String) -> Data?) -> Bool? {
        guard let entry = read(path) else { return nil }
        let base = (path as NSString).deletingLastPathComponent
        var seen: Set<String> = [path]
        var next = [entry]
        while let data = next.popLast() {
            if declaresChrome(data) { return true }
            for named in imports(data, base: base) where seen.count < 500 && seen.insert(named).inserted {
                if let more = read(named) { next.append(more) }
            }
        }
        return false
    }

    // Only an argument written as a plain string names a file Hush can read.
    static func imports(_ data: Data, base: String) -> [String] {
        data.withUnsafeBytes { text in
            var found: [String] = []
            var at = 0
            while at + importName.count <= text.count {
                guard text[at] == importName[0], importName.indices.allSatisfy({ text[at + $0] == importName[$0] }), at == 0 || !word(text[at - 1]) else {
                    at += 1
                    continue
                }
                var i = at + importName.count
                at = i
                while i < text.count, space(text[i]) { i += 1 }
                guard i < text.count, text[i] == UInt8(ascii: "(") else { continue }
                i += 1
                var args: [Range<Int>] = []
                // A comment can hold a bracket or a quote, so an argument runs from its first to its last byte outside spaces and comments.
                var first: Int?
                var last = i
                var depth = 0
                var quote: UInt8?
                var closed = false
                // A slash after an operator, an open bracket or a keyword starts a regex literal, so the scan keeps the last byte outside spaces and comments.
                var before = UInt8(ascii: "(")
                // A template's substitution is code that can hold its own templates, so each keeps the depth it opened at.
                var substitutions: [Int] = []
                while i < text.count, !closed {
                    let c = text[i]
                    if let open = quote {
                        if c == UInt8(ascii: "\\"), i + 1 < text.count {
                            i += 1
                        } else if open == UInt8(ascii: "`"), c == UInt8(ascii: "$"), i + 1 < text.count, text[i + 1] == UInt8(ascii: "{") {
                            substitutions.append(depth)
                            quote = nil
                            depth += 1
                            i += 1
                            before = UInt8(ascii: "{")
                        } else if c == open { quote = nil; before = c }
                        last = i + 1
                    } else if c == UInt8(ascii: "}"), substitutions.last == depth - 1 {
                        substitutions.removeLast()
                        depth -= 1
                        quote = UInt8(ascii: "`")
                        last = i + 1
                    } else if c == UInt8(ascii: "/"), let after = commentEnd(text, from: i) {
                        i = after
                        continue
                    } else if c == UInt8(ascii: "/"), startsRegex(text, after: before, end: last) {
                        if first == nil { first = i }
                        i = regexEnd(text, from: i)
                        last = i
                        before = c
                        continue
                    } else if depth == 0, c == UInt8(ascii: ")") || c == UInt8(ascii: ",") {
                        args.append(first.map { $0..<last } ?? i..<i)
                        first = nil
                        closed = c == UInt8(ascii: ")")
                        before = c
                    } else {
                        if !space(c) {
                            if first == nil { first = i }
                            last = i + 1
                            before = c
                        }
                        switch c {
                        case UInt8(ascii: "'"), UInt8(ascii: "\""), UInt8(ascii: "`"): quote = c
                        case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
                        case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
                        default: break
                        }
                    }
                    i += 1
                }
                // A call that never closes leaves the scan just past its name, so a later call still counts.
                guard closed else { continue }
                at = i
                for arg in args {
                    let lower = arg.lowerBound, upper = arg.upperBound
                    // Only a quoted argument can name a file, so a long expression is never copied out.
                    guard upper - lower >= 2, quotes.contains(text[lower]), text[upper - 1] == text[lower] else { continue }
                    let written = String(decoding: UnsafeRawBufferPointer(rebasing: text[lower..<upper]), as: UTF8.self)
                    if let file = literal(written).flatMap({ resolve($0, against: base) }) { found.append(file) }
                }
            }
            return found
        }
    }

    // A line comment ends before its newline, so the scan still reads the newline as a space.
    private static func commentEnd(_ text: UnsafeRawBufferPointer, from i: Int) -> Int? {
        guard i + 1 < text.count else { return nil }
        var j = i + 2
        if text[i + 1] == UInt8(ascii: "/") {
            while j < text.count, text[j] != 0x0A { j += 1 }
            return j
        }
        guard text[i + 1] == UInt8(ascii: "*") else { return nil }
        while j + 1 < text.count, !(text[j] == UInt8(ascii: "*") && text[j + 1] == UInt8(ascii: "/")) { j += 1 }
        return min(j + 2, text.count)
    }

    // A regex literal can't span lines, so one with no closing slash ends at its newline.
    private static func regexEnd(_ text: UnsafeRawBufferPointer, from i: Int) -> Int {
        var j = i + 1
        var inClass = false
        while j < text.count {
            let c = text[j]
            if c == 0x0A { return j }
            if c == UInt8(ascii: "\\") { j += 2; continue }
            if inClass { if c == UInt8(ascii: "]") { inClass = false } }
            else if c == UInt8(ascii: "[") { inClass = true }
            else if c == UInt8(ascii: "/") { return j + 1 }
            j += 1
        }
        return text.count
    }

    // A ++ or -- ends a value and a keyword read as a property name is a value too, so a slash after either divides.
    private static func startsRegex(_ text: UnsafeRawBufferPointer, after before: UInt8, end: Int) -> Bool {
        if before == UInt8(ascii: "+") || before == UInt8(ascii: "-") { return end < 2 || text[end - 2] != before }
        if beforeRegex.contains(before) { return true }
        guard word(before) else { return false }
        var start = end
        while start > 0, word(text[start - 1]) { start -= 1 }
        guard start < end, start == 0 || text[start - 1] != UInt8(ascii: ".") else { return false }
        return regexKeywords.contains(Array(text[start..<end]))
    }

    // A closing brace mostly ends an object or a function inside an argument, so a slash after it divides.
    private static let beforeRegex = Set("(,=:[!&|?{;+-*%<>~^".utf8)
    private static let regexKeywords = Set(["return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else",
                                            "yield", "await"].map { Array($0.utf8) })
    private static let importName = Array("importScripts".utf8)
    private static let chromeName = Array("chrome".utf8)
    private static let declarers = ["var", "let", "const", "class", "function"].map { Array($0.utf8) }
    private static let declarerStarts = Set(declarers.map { $0[0] })
    private static let quotes: Set<UInt8> = [UInt8(ascii: "'"), UInt8(ascii: "\""), UInt8(ascii: "`")]

    // A byte past ASCII is part of a character the scan doesn't sort, so it counts as a space and as no word, which errs toward finding a declaration.
    private static func space(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) || c >= 0x80 }

    private static func word(_ c: UInt8) -> Bool {
        c == UInt8(ascii: "_") || c == UInt8(ascii: "$") || (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c)
    }

    private static func literal(_ arg: String) -> String? {
        let text = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = text.first, ["'", "\"", "`"].contains(open), text.count >= 2, text.last == open else { return nil }
        let inner = text.dropFirst().dropLast()
        guard !inner.contains(open), !inner.contains("\\"), open != "`" || !inner.contains("$") else { return nil }
        return String(inner)
    }

    // WebKit resolves every importScripts name against the worker's own folder, whichever file holds the call, and a name past the root stays at the root.
    private static func resolve(_ named: String, against base: String) -> String? {
        var ref = Substring(named)
        if let cut = ref.firstIndex(where: { $0 == "?" || $0 == "#" }) { ref = ref[..<cut] }
        if let scheme = ref.range(of: "://") {
            guard ref[..<scheme.lowerBound] == "chrome-extension", let slash = ref[scheme.upperBound...].firstIndex(of: "/") else { return nil }
            ref = ref[slash...]
        }
        guard !ref.contains(":") else { return nil }
        var parts = ref.hasPrefix("/") ? [] : base.split(separator: "/").map(String.init)
        for part in ref.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    // The page key lives outside every copy, so a build's own manifest can't claim the face on its pages.
    public static func make(_ json: Data, test: Bool = false, pageKey: String? = nil, scoped known: Bool? = nil,
                            read: (String) -> Data? = { _ in nil }) throws(Refusal) -> Face {
        guard var manifest = (try? JSONSerialization.jsonObject(with: json, options: .json5Allowed)) as? [String: Any] else { throw .unreadable }
        let original = manifest
        let front = ["\(folder)/config.js", "\(folder)/face.js"]

        var worker: Worker?
        var scoped = false
        var scan: Bool? = false
        if var background = manifest["background"] as? [String: Any] {
            if let script = background["service_worker"] as? String {
                let path = clean(script)
                guard !taken(path) else { throw .taken }
                let dir = (path as NSString).deletingLastPathComponent
                let wrapper = dir.isEmpty ? workerName : "\(dir)/\(workerName)"
                let module = background["type"] as? String == "module"
                if !module { scan = known ?? declaresChrome(worker: path, read: read).map(!) }
                scoped = scan == true
                let loads = front.map { "/" + $0 } + (scoped ? ["/\(folder)/\(scopeName)"] : []) + ["/" + path]
                let source = module
                    ? loads.map { "import \(quoted($0));\n" }.joined()
                    : "importScripts(\(loads.map(quoted).joined(separator: ", ")));\n"
                worker = Worker(path: wrapper, source: source)
                background["service_worker"] = wrapper
            }
            if let scripts = background["scripts"] as? [String] {
                guard !scripts.map(clean).contains(where: taken) else { throw .taken }
                background["scripts"] = front + scripts
            }
            manifest["background"] = background
            var commands = manifest["commands"] as? [String: Any] ?? [:]
            if commands[wakeCommand] == nil {
                commands[wakeCommand] = ["description": "Hush"]
                manifest["commands"] = commands
            }
        }

        if let scripts = manifest["content_scripts"] as? [[String: Any]] {
            manifest["content_scripts"] = try scripts.map { (script: [String: Any]) throws(Refusal) -> [String: Any] in
                guard let js = script["js"] as? [String] else { return script }
                guard !js.map(clean).contains(where: taken) else { throw .taken }
                // A script in the page's own world shares the page's globals, so the face stays out of it.
                guard (script["world"] as? String)?.uppercased() != "MAIN" else { return script }
                var made = script
                made["js"] = front + js
                return made
            }
        }

        var added: [String] = []
        var permissions = manifest["permissions"] as? [Any] ?? []
        if !permissions.contains(where: { $0 as? String == native }) {
            permissions.append(native)
            added.append(native)
        }
        manifest["permissions"] = permissions

        var config: [String: Any] = ["hush": version, "host": host, "workerMark": workerMark, "agent": agent, "original": original]
        if test { config["test"] = true }
        if scoped { config["scoped"] = true }
        if (manifest["commands"] as? [String: Any])?[wakeCommand] != nil { config["wake"] = wakeCommand }
        if let pageKey { manifest[pageField] = config.merging(["key": pageKey]) { $1 } }
        guard let out = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let stamp = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]) else { throw .unreadable }
        return Face(manifest: out, worker: worker, added: added,
                    config: "globalThis.__hushFace = \(String(decoding: stamp, as: UTF8.self));\n", stamp: stamp, scoped: scoped,
                    mark: Mark(shipped: json, scoped: scan))
    }

    // What the face wrote into a copy, kept in Hush's own list, since a build can ship any file in its own folder.
    public struct Mark: Codable, Equatable, Sendable {
        public let version: Int
        public let shipped: String
        public let scoped: Bool?

        public init(version: Int = ChromeFace.version, shipped: Data, scoped: Bool? = nil) {
            self.version = version
            self.shipped = Self.digest(shipped)
            self.scoped = scoped
        }

        // Only this Hush's own scan made the answer, so a mark from another face version scans again.
        public var known: Bool? { version == ChromeFace.version ? scoped : nil }

        public func names(_ manifest: Data) -> Bool { Self.digest(manifest) == shipped }

        private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    }

    public enum Shipped: Equatable, Sendable {
        case manifest(Data)
        // The build brought a folder where the face goes, so it loads as it came.
        case ownFolder
        // Neither manifest in the copy is the one Hush faced, so something else wrote the copy.
        case changed
    }

    // The manifest the build shipped, trusting only Hush's mark and never a stamp inside the copy.
    public static func shipped(mark: Mark?, root: Data?, kept: Data?, folderInCopy: Bool) -> Shipped? {
        guard let mark else {
            if folderInCopy { return .ownFolder }
            return root.map { .manifest($0) }
        }
        // The kept manifest goes in before the root one changes, so a copy cut off between the two still has the shipped one at the root.
        for candidate in [kept, root] {
            if let candidate, mark.names(candidate) { return .manifest(candidate) }
        }
        return .changed
    }

    static func clean(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." && !part.isEmpty {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    private static func taken(_ path: String) -> Bool {
        path.split(separator: "/").first == Substring(folder) || (path as NSString).lastPathComponent == workerName
    }

    private static func quoted(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes)
        return data.map { String(String(decoding: $0, as: UTF8.self).dropFirst().dropLast()) } ?? "\"\(text)\""
    }
}

// What chrome.permissions answers once the face added a permission the build never asked for.
public struct FacePermissions: Equatable, Sendable {
    public static let notInManifest = "Only permissions specified in the manifest may be requested."

    public enum Request: Equatable, Sendable {
        // `face` names a permission the face holds already, so only the user's yes is needed, and `rest` goes to WebKit.
        case ask(face: [String], rest: [String])
        case refuse(String)
    }

    // WebKit has no such permission and the face answers for each, so Hush itself keeps the user's grant of an optional one.
    public static let served: Set<String> = ["notifications", "idle", "offscreen", "clipboardRead", "privacy"]

    public let required: Set<String>
    public let optional: Set<String>
    public let added: Set<String>
    public private(set) var revealed: Set<String>

    public init(original: Data, revealed: Set<String>) {
        let fields = (try? JSONSerialization.jsonObject(with: original, options: .json5Allowed)) as? [String: Any] ?? [:]
        func names(_ key: String) -> Set<String> {
            // A Manifest V2 list mixes sites in with the permissions, and a site has a slash or is <all_urls>.
            Set((fields[key] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.contains("/") && $0 != "<all_urls>" })
        }
        required = names("permissions")
        optional = names("optional_permissions")
        added = required.contains(ChromeFace.native) ? [] : [ChromeFace.native]
        self.revealed = revealed.intersection(added.union(optional.intersection(Self.served).subtracting(required)))
    }

    public var hidden: Set<String> { added.subtracting(revealed) }

    private var grantable: Set<String> { added.union(optional.intersection(Self.served).subtracting(required)) }

    public func holds(_ name: String) -> Bool { !hidden.contains(name) && (required.contains(name) || revealed.contains(name)) }

    // Chrome gives native messaging only to a build that asked for it, so the face's own name is all a faced build may reach otherwise.
    public func reaches(native name: String) -> Bool { name == ChromeFace.host || !hidden.contains(ChromeFace.native) }

    // Chrome answers true for what the manifest asked for even where WebKit has no such permission, and false for a name it doesn't know.
    public func contains(_ names: [String], granted: Set<String>) -> Bool {
        names.allSatisfy { !hidden.contains($0) && (granted.contains($0) || required.contains($0) || revealed.contains($0)) }
    }

    public func all(granted: Set<String>) -> [String] {
        granted.union(required).union(revealed).subtracting(hidden).sorted()
    }

    public func request(_ names: [String]) -> Request {
        let served = names.filter(Self.served.contains)
        let face = names.filter { hidden.contains($0) } + served.filter { !holds($0) }
        guard face.allSatisfy(optional.contains) else { return .refuse(Self.notInManifest) }
        return .ask(face: face, rest: names.filter { !hidden.contains($0) && !Self.served.contains($0) })
    }

    // The face still needs an added permission, so a remove only hides it again and WebKit keeps it.
    public mutating func remove(_ names: [String]) -> [String] {
        revealed.subtract(names)
        return names.filter { !added.contains($0) && !Self.served.contains($0) }
    }

    public mutating func reveal(_ names: [String]) {
        revealed.formUnion(grantable.intersection(names))
    }
}

public enum IdleState: String, Sendable {
    case active, idle, locked
}

// chrome.idle's answers from the Mac's idle time and screen lock.
public struct IdleWatch: Sendable {
    // Chrome's own bounds for setDetectionInterval and its default.
    public static let shortest: Double = 15
    public static let longest: Double = 4 * 60 * 60
    public static let standard: Double = 60

    public var threshold: Double
    public private(set) var last: IdleState = .active

    public init(threshold: Double = IdleWatch.standard) { self.threshold = threshold }

    public static func threshold(_ seconds: Double?) -> Double {
        guard let seconds, seconds.isFinite else { return standard }
        return min(max(seconds.rounded(.down), shortest), longest)
    }

    public static func state(idleFor: Double, threshold: Double, locked: Bool) -> IdleState {
        locked ? .locked : idleFor >= threshold ? .idle : .active
    }

    // How long until an active Mac turns idle, so one timer waits that long and nothing polls.
    public static func turnsIdle(idleFor: Double, threshold: Double) -> Double? {
        idleFor < threshold ? threshold - idleFor : nil
    }

    public mutating func see(idleFor: Double, locked: Bool) -> IdleState? {
        let now = Self.state(idleFor: idleFor, threshold: threshold, locked: locked)
        guard now != last else { return nil }
        last = now
        return now
    }
}

// chrome.declarativeNetRequest.getAvailableStaticRuleCount, which WebKit leaves out.
public enum StaticRules {
    // WebCore refuses a rule list longer than this (ContentExtensionParser.cpp, maxRuleCount), and WebKit has no limit of Chrome's own.
    public static let limit = 150_000

    public static func available(enabled count: Int) -> Int { max(0, limit - count) }

    // The ids come from the extension, so only a ruleset its manifest declares names a file.
    public static func paths(in manifest: [String: Any], enabled: [String]) -> [String] {
        let declared = (manifest["declarative_net_request"] as? [String: Any])?["rule_resources"] as? [[String: Any]] ?? []
        var paths: [String] = []
        for id in Set(enabled) {
            guard let path = declared.first(where: { $0["id"] as? String == id })?["path"] as? String, !paths.contains(path) else { continue }
            paths.append(path)
        }
        return paths.sorted()
    }

    // A ruleset can run to tens of MB, so the count walks the bytes for the top level array's commas and never builds the rules.
    public static func count(_ data: Data) -> Int? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int? in
            var depth = 0
            var inString = false
            var escaped = false
            var commas = 0
            var any = false
            for byte in bytes {
                if inString {
                    if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                    continue
                }
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0D:
                    continue
                case 0x5B, 0x7B:
                    if depth == 0 && byte != 0x5B { return nil }
                    if depth == 1 { any = true }
                    depth += 1
                case 0x5D, 0x7D:
                    depth -= 1
                    if depth == 0 { return any ? commas + 1 : 0 }
                    if depth < 0 { return nil }
                case 0x2C:
                    if depth == 1 { commas += 1 }
                case 0x22:
                    if depth == 0 { return nil }
                    if depth == 1 { any = true }
                    inString = true
                default:
                    if depth == 0 { return nil }
                    if depth == 1 { any = true }
                }
            }
            return nil
        }
    }
}
