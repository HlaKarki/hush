import Foundation

// A Chrome version is one to four dotted numbers, and a missing number counts as 0.
public struct ChromeVersion: Comparable, Sendable {
    public let numbers: [UInt32]

    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [UInt32] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt32(part) else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers + Array(repeating: 0, count: 4 - numbers.count)
    }

    public static func < (one: ChromeVersion, other: ChromeVersion) -> Bool { one.numbers.lexicographicallyPrecedes(other.numbers) }

    // A version Hush can't read is never newer, so an odd answer installs nothing.
    public static func newer(_ one: String, than other: String) -> Bool {
        guard let one = ChromeVersion(one), let other = ChromeVersion(other) else { return false }
        return one > other
    }
}

// One profile's copy of an extension.
public struct StoreCopy: Equatable, Sendable {
    private static let address = "https://clients2.google.com/service/update2/crx"

    public let id: String
    public let version: String
    // Hush added it from the store.
    public let marked: Bool
    public let updateURL: String?

    public init(id: String, version: String, marked: Bool, updateURL: String?) {
        self.id = id
        self.version = version
        self.marked = marked
        self.updateURL = updateURL
    }

    // The store writes its own update address into each manifest it serves, so a store file the user installed by hand counts too.
    public var fromStore: Bool { marked || updateURL?.lowercased() == Self.address }
}

public struct UpdateAsk: Equatable, Sendable {
    public let id: String
    public let version: String

    public init(id: String, version: String) {
        self.id = id
        self.version = version
    }
}

public enum UpdateAnswer: Equatable, Sendable {
    case current
    case newer(String)
    case unknown(String)
}

public enum UpdateAnswers {
    public static let cap = 1 << 20

    // A captive portal answers 200 with a web page, so only the store's own XML counts as an answer.
    public static func parse(_ data: Data) -> [String: UpdateAnswer]? {
        guard !data.isEmpty, data.count <= cap else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.rooted else { return nil }
        return reader.answers
    }

    // The store's words go into a log line, so only letters, digits and dashes of them do.
    static func code(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }.prefix(40).map(Character.init))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var answers: [String: UpdateAnswer] = [:]
        var rooted = false
        private var depth = 0
        private var app: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            if depth == 1 {
                rooted = name == "gupdate"
                if !rooted { parser.abortParsing() }
            } else if depth == 2, name == "app" {
                guard let id = attributes["appid"], ExtensionID.isID(id) else { return }
                let status = attributes["status"] ?? ""
                app = status == "ok" ? id : nil
                answers[id] = .unknown(status == "ok" ? "noAnswer" : UpdateAnswers.code(status))
            } else if depth == 3, name == "updatecheck", let app {
                switch attributes["status"] ?? "" {
                case "noupdate": answers[app] = .current
                case "ok": answers[app] = attributes["version"].flatMap { ChromeVersion($0) == nil ? nil : .newer($0) } ?? .unknown("badVersion")
                case let other: answers[app] = .unknown(UpdateAnswers.code(other))
                }
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if depth == 2 { app = nil }
            depth -= 1
        }
    }
}

// extension-updates.json: when Hush last asked the store, and the updates that wait for the user.
public struct UpdateState: Codable, Equatable, Sendable {
    public var checked: Date?
    // Failed checks in a row.
    public var failures: Int
    // The version the store has of each extension whose update asks for more than the user allowed.
    public var waiting: [String: String]
    // The version of each kept packed file an update put there, so a Space that opens later takes it from the file.
    public var kept: [String: String]
    // The newest version the user said yes to, which every Space that holds the extension may take.
    public var approved: [String: String]
    // The version the user chose to stay below, which holds until a newer one arrives.
    public var declined: [String: String]
    // What each waiting version asks for beyond what the extension holds, so the page can say it after a relaunch.
    public var added: [String: [String]]

    public init(checked: Date? = nil, failures: Int = 0, waiting: [String: String] = [:], kept: [String: String] = [:],
                approved: [String: String] = [:], declined: [String: String] = [:], added: [String: [String]] = [:]) {
        self.checked = checked
        self.failures = failures
        self.waiting = waiting
        self.kept = kept
        self.approved = approved
        self.declined = declined
        self.added = added
    }

    private enum Keys: String, CodingKey { case checked, failures, waiting, kept, approved, declined, added }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        checked = try values.decodeIfPresent(Date.self, forKey: .checked)
        failures = try values.decodeIfPresent(Int.self, forKey: .failures) ?? 0
        waiting = try values.decodeIfPresent([String: String].self, forKey: .waiting) ?? [:]
        kept = try values.decodeIfPresent([String: String].self, forKey: .kept) ?? [:]
        approved = try values.decodeIfPresent([String: String].self, forKey: .approved) ?? [:]
        declined = try values.decodeIfPresent([String: String].self, forKey: .declined) ?? [:]
        added = try values.decodeIfPresent([String: [String]].self, forKey: .added) ?? [:]
    }

    public func only(_ ids: Set<String>) -> UpdateState {
        var next = self
        next.waiting = waiting.filter { ids.contains($0.key) }
        next.kept = kept.filter { ids.contains($0.key) }
        next.approved = approved.filter { ids.contains($0.key) }
        next.declined = declined.filter { ids.contains($0.key) }
        next.added = added.filter { ids.contains($0.key) }
        return next
    }

    public static func read(_ data: Data) throws -> UpdateState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(UpdateState.self, from: data)
    }

    public func written() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

public enum UpdatePlan {
    public static let every: TimeInterval = 24 * 60 * 60
    public static let retry: TimeInterval = 60 * 60

    public enum Step: Equatable, Sendable {
        case current, apply, ask
    }

    // A check that failed is still owed, so the next one comes sooner than a day, and later after each failure in a row.
    public static func nextCheck(_ state: UpdateState, now: Date) -> Date {
        guard let checked = state.checked, checked <= now else { return now }
        guard state.failures > 0 else { return checked + every }
        return checked + min(every, retry * pow(2, Double(min(state.failures, 16) - 1)))
    }


    // Two Spaces can hold two versions of one extension, so the store hears the older one and both get the answer.
    public static func asks(_ copies: [StoreCopy]) -> [UpdateAsk] {
        var oldest: [String: (text: String, version: ChromeVersion)] = [:]
        for copy in copies where copy.fromStore && ExtensionID.isID(copy.id) {
            guard let version = ChromeVersion(copy.version) else { continue }
            if let known = oldest[copy.id], known.version <= version { continue }
            oldest[copy.id] = (copy.version, version)
        }
        return oldest.map { UpdateAsk(id: $0.key, version: $0.value.text) }.sorted { $0.id < $1.id }
    }

    // A load grants everything a manifest asks for, so a version that asks for more waits for the user.
    public static func step(installed: String, found: String, more: [String], approved: String? = nil, declined: String? = nil) -> Step {
        guard ChromeVersion.newer(found, than: installed), let found = ChromeVersion(found) else { return .current }
        if let approved = approved.flatMap(ChromeVersion.init), found <= approved { return .apply }
        if let declined = declined.flatMap(ChromeVersion.init), found <= declined { return .current }
        return more.isEmpty ? .apply : .ask
    }
}

// The line the Extensions page shows under its title.
public enum UpdateLine: Equatable, Sendable {
    case never, current(Date), waiting(Int), failed

    public init(_ state: UpdateState) {
        if !state.waiting.isEmpty {
            self = .waiting(state.waiting.count)
        } else if state.failures > 0 {
            self = .failed
        } else if let checked = state.checked {
            self = .current(checked)
        } else {
            self = .never
        }
    }
}

extension StoreEndpoint {
    public func updateCheck(_ asks: [UpdateAsk]) -> URL {
        let each = asks.map { "&x=id%3D\($0.id)%26v%3D\($0.version)%26uc" }.joined()
        return address("crx?response=updatecheck&prodversion=\(Self.prodversion)&acceptformat=crx3" + each)
    }
}

// What a check the user asked for did.
public struct UpdateReport: Equatable, Sendable {
    public struct Updated: Equatable, Sendable {
        public let name: String
        public let version: String

        public init(name: String, version: String) {
            self.name = name
            self.version = version
        }
    }

    public enum Kind: Equatable, Sendable {
        case done, note
    }

    public var updated: [Updated]
    public var waiting: Int

    public init(updated: [Updated] = [], waiting: Int = 0) {
        self.updated = updated
        self.waiting = waiting
    }

    public var kind: Kind { updated.isEmpty ? .note : .done }

    public var said: String {
        let did: String? = switch updated.count {
        case 0: nil
        case 1: "Updated \(updated[0].name) to \(updated[0].version)"
        default: "Updated \(updated.count) extensions"
        }
        guard waiting > 0 else { return did ?? "Every extension is up to date" }
        guard let did else {
            return waiting == 1 ? "1 extension has an update that needs your OK" : "\(waiting) extensions have an update that needs your OK"
        }
        return "\(did), and \(waiting) more \(waiting == 1 ? "needs" : "need") your OK"
    }
}
