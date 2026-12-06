import Foundation

// An answer for https://example.com must never cover http://example.com, which anyone on the network can script, so a site here is a whole origin.
public struct SiteAnswers: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case location, camera, microphone, notifications
        case popups = "pop-ups"
    }

    public enum Answer: String, Sendable {
        case allow, deny
    }

    public enum Verdict: Equatable, Sendable {
        case allow, deny
        case ask([Kind])
    }

    // Kept as text by origin and kind, so an answer a newer Hush wrote stays in the file and only asks here.
    public private(set) var sites: [String: [String: String]]

    public init(sites: [String: [String: String]] = [:]) {
        self.sites = sites
    }

    public static func origin(of url: URL) -> String? {
        origin(scheme: url.scheme ?? "", host: url.host(percentEncoded: false) ?? "", port: url.port)
    }

    public static func origin(scheme: String, host: String, port: Int?) -> String? {
        let scheme = scheme.lowercased()
        guard !scheme.isEmpty, !host.isEmpty else { return nil }
        // Foundation hands an IPv6 host over bare and WebKit in brackets, so a bare one gets them back.
        let host = host.contains(":") && !host.hasPrefix("[") ? "[\(host.lowercased())]" : host.lowercased()
        let standard = ["http": 80, "https": 443][scheme]
        guard let port, port != 0, port != standard else { return "\(scheme)://\(host)" }
        return "\(scheme)://\(host):\(port)"
    }

    // WebKit takes one answer for a camera and microphone ask, so one denied kind denies the whole ask.
    public func verdict(for kinds: [Kind], at origin: String?) -> Verdict {
        guard let origin, let saved = sites[origin] else { return .ask(kinds) }
        let answers = kinds.map { saved[$0.rawValue].flatMap(Answer.init) }
        if answers.contains(.deny) { return .deny }
        let open = zip(kinds, answers).filter { $0.1 == nil }.map(\.0)
        return open.isEmpty ? .allow : .ask(open)
    }

    // WebKit reads a site's notification answer before the page asks, so the engine hands it every kept one up front.
    public func answers(for kind: Kind) -> [String: Bool] {
        sites.compactMapValues { saved in saved[kind.rawValue].flatMap(Answer.init).map { $0 == .allow } }
    }

    public mutating func keep(_ answer: Answer, for kinds: [Kind], at origin: String) {
        for kind in kinds { sites[origin, default: [:]][kind.rawValue] = answer.rawValue }
    }

    public mutating func reset(_ origin: String) -> Int {
        sites.removeValue(forKey: origin)?.count ?? 0
    }

    // The caller says where an unreadable file moved aside.
    public static func read(_ file: URL) -> (answers: SiteAnswers, aside: URL?) {
        let read = JSONFile.read(SiteAnswers.self, from: file)
        return (read.value ?? SiteAnswers(), read.aside)
    }

    public func write(to file: URL) throws {
        try JSONFile.write(self, to: file)
    }
}
