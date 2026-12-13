import Foundation

public enum StoreFailure: Error, Equatable, Sendable {
    case notALink
    case badID
    case notTheStore
    case noExtension
    case notFound
    case noVersion
    case status(Int)
    case notPacked
    case tooLarge
    case insecure
    case timedOut
    case failed
    case wrongExtension
    case busy
    case lent
    case testing
    case badAnswer
    case file(PackedFailure)

    // The name a log line and a test use, which never holds what the user typed.
    public var code: String {
        switch self {
        case .status(let status): "status\(status)"
        case .file(let failure): failure.code
        default: String(describing: self)
        }
    }

    public var said: String {
        switch self {
        case .notALink: "That isn't a Web Store link or an extension ID"
        case .badID: "An extension ID is 32 letters from a to p"
        case .notTheStore: "That link isn't to the Chrome Web Store"
        case .noExtension: "That link names no extension"
        case .notFound: "The Chrome Web Store has no extension with that ID"
        case .noVersion: "The Chrome Web Store has no version of that extension for this browser"
        case .status(let status): "The Chrome Web Store answered with error \(status)"
        case .notPacked: "The Chrome Web Store sent something that isn't an extension"
        case .tooLarge: "That extension is too large"
        case .insecure: "The download left its secure connection"
        case .timedOut: "The download took too long"
        case .failed: "The download failed"
        case .wrongExtension: "The Chrome Web Store sent another extension"
        case .busy: "Another extension is still being added"
        case .lent: "A tab lent to Claude adds no extensions"
        case .testing: "A test instance downloads nothing from the Chrome Web Store"
        case .badAnswer: "The Chrome Web Store sent an answer Hush can't read"
        case .file(let failure): failure.said
        }
    }
}

public enum StoreLink {
    public static func id(in text: String) throws(StoreFailure) -> String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = typed.lowercased()
        if lower.count == 32, lower.allSatisfy({ $0.isASCII && $0.isLetter }) {
            guard ExtensionID.isID(lower) else { throw .badID }
            return lower
        }
        // A link pasted from the middle of an address has no scheme, so a host and a path alone count as https.
        let link = typed.contains("://") ? typed : typed.contains("/") ? "https://" + typed : nil
        guard let link, !typed.contains(where: \.isWhitespace), let parts = URLComponents(string: link) else { throw .notALink }
        guard let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http" else { throw .notTheStore }
        guard let host = parts.host?.lowercased(), !host.isEmpty else { throw .notALink }
        var path = parts.path.split(separator: "/").map(String.init)
        switch host {
        case "chromewebstore.google.com": break
        case "chrome.google.com":
            guard path.first == "webstore" else { throw .notTheStore }
            path.removeFirst()
        default: throw .notTheStore
        }
        guard let id = item(in: path) else { throw .noExtension }
        return id
    }

    // The id follows the extension's name, and the store's older links leave the name out.
    static func item(in path: [String]) -> String? {
        path.first == "detail" ? path.dropFirst().prefix(2).first(where: ExtensionID.isID) : nil
    }
}

public struct StoreEndpoint: Sendable {
    // Google sends no file for an extension whose minimum Chrome is above this, so it names a current Chrome.
    public static let prodversion = "157.0.0.0"
    private static let google = URL(string: "https://clients2.google.com/service/update2/")!
    private static let magic = Data("Cr24".utf8)

    private let base: URL?

    public init(base: URL? = nil) {
        self.base = base
    }

    public func url(for id: String) -> URL {
        address("crx?response=redirect&prodversion=\(Self.prodversion)&acceptformat=crx3&x=id%3D\(id)%26uc")
    }

    func address(_ query: String) -> URL {
        var prefix = (base ?? Self.google).absoluteString
        if !prefix.hasSuffix("/") { prefix += "/" }
        return URL(string: prefix + query) ?? Self.google
    }

    // The store's own list of extensions, which a test serves from its stand-in so no run links to Google.
    public var home: URL {
        base == nil ? URL(string: "https://chromewebstore.google.com/category/extensions")! : address("category/extensions")
    }

    // Any page of the store's host, since the store opens another item in the page it already has.
    public func isStore(_ page: URL) -> Bool {
        let scheme = page.scheme?.lowercased(), host = page.host()?.lowercased()
        guard let base else {
            guard scheme == "https" else { return false }
            return host == "chromewebstore.google.com" || (host == "chrome.google.com" && (page.path == "/webstore" || page.path.hasPrefix("/webstore/")))
        }
        return scheme == base.scheme?.lowercased() && host == base.host()?.lowercased() && page.port == base.port
    }

    // The id of the extension a page shows, or nil for any page but one of the store's item pages.
    public func item(on page: URL) -> String? {
        guard let base else {
            guard page.scheme?.lowercased() == "https" else { return nil }
            return try? StoreLink.id(in: page.absoluteString)
        }
        guard page.scheme?.lowercased() == base.scheme?.lowercased(), page.host()?.lowercased() == base.host()?.lowercased(),
              page.port == base.port else { return nil }
        let under = base.path.split(separator: "/").map(String.init)
        let path = page.path.split(separator: "/").map(String.init)
        guard path.count > under.count, Array(path.prefix(under.count)) == under else { return nil }
        return StoreLink.item(in: Array(path.dropFirst(under.count)))
    }

    // A test's base is plain http on its own port, so with one the whole download stays on that server.
    public func allows(_ url: URL) -> Bool {
        guard let base else { return url.scheme?.lowercased() == "https" }
        return url.scheme?.lowercased() == base.scheme?.lowercased() && url.host()?.lowercased() == base.host()?.lowercased() && url.port == base.port
    }

    public static func failure(status: Int) -> StoreFailure? {
        switch status {
        case 200: nil
        case 204: .noVersion
        case 404: .notFound
        default: .status(status)
        }
    }

    public static func packed(_ head: Data) -> Bool { head.starts(with: magic) }
}

public struct PackedPreview: Equatable, Sendable {
    public let id: String
    public let name: String
    public let version: String
    public let lines: [String]
    // The lines the profile's own copy wasn't allowed yet, which is every line while it holds none.
    public let added: [String]
    public let limits: [String]

    public init(id: String, name: String, version: String, lines: [String], added: [String]? = nil, limits: [String] = []) {
        self.id = id
        self.name = name
        self.version = version
        self.lines = lines
        self.added = added ?? lines
        self.limits = limits
    }
}

public enum StoreAsk {
    // An extension can name hundreds of sites, so the prompt shows three and counts the rest.
    public static func lines(hosts: [String], everywhere: Bool, permissions: [String]) -> [String] {
        var lines: [String] = []
        // A file:// pattern has an empty host and Chrome names no site for it, so it makes no line.
        let sites = Array(Set(hosts.filter { !$0.isEmpty })).sorted()
        if everywhere {
            lines.append("Read and change all your data on all websites")
        } else if sites.count > 4 {
            lines += sites.prefix(3).map { "Read and change your data on \($0)" }
            lines.append("Read and change your data on \(sites.count - 3) more sites")
        } else {
            lines += sites.map { "Read and change your data on \($0)" }
        }
        for line in PermissionWarnings.lines(permissions, everywhere: everywhere) where !lines.contains(line) { lines.append(line) }
        return lines
    }
}

// Chrome's permission message rules (chrome_permission_message_rules.cc), for the manifest names an extension can hold.
public enum PermissionWarnings {
    private struct Rule {
        let line: String
        let needs: Set<String>
        let absorbs: Set<String>

        init(_ line: String, _ needs: Set<String>, absorbs: Set<String> = []) {
            self.line = line
            self.needs = needs
            self.absorbs = absorbs
        }
    }

    private static let history = "Read your browsing history"
    // The all sites line already says these, so Chrome names nothing else for them.
    private static let underAllSites: Set<String> = [
        "declarativeWebRequest", "declarativeNetRequestFeedback", "favicon", "processes", "tabs", "topSites", "webNavigation", "declarativeNetRequest",
    ]

    // Chrome walks its rules in this order, and a rule that fires takes what it needs and absorbs, so a later rule never names them again.
    private static let rules: [Rule] = [
        Rule("Detect your physical location", ["geolocation"]),
        Rule("Read and change your browsing history on all your signed-in devices", ["history"],
             absorbs: ["declarativeNetRequestFeedback", "favicon", "processes", "tabs", "topSites", "webNavigation"]),
        Rule("Read your browsing history on all your signed-in devices", ["tabs", "sessions"],
             absorbs: ["declarativeNetRequestFeedback", "favicon", "processes", "topSites", "webNavigation"]),
        Rule(history, ["tabs"], absorbs: ["declarativeNetRequestFeedback", "favicon", "processes", "topSites", "webNavigation"]),
        Rule(history, ["processes"], absorbs: ["declarativeNetRequestFeedback", "favicon", "topSites", "webNavigation"]),
        Rule(history, ["webNavigation"], absorbs: ["declarativeNetRequestFeedback", "favicon", "topSites"]),
        Rule(history, ["declarativeNetRequestFeedback"], absorbs: ["favicon", "topSites"]),
        Rule("Read the icons of the websites you visit", ["favicon"]),
        Rule("Read a list of your most frequently visited websites", ["topSites"]),
        Rule("Access your printers", ["printing"]),
        Rule("Block parts of web pages", ["declarativeWebRequest"]),
        Rule("Block content on any page", ["declarativeNetRequest"]),
        Rule("Display notifications", ["notifications"]),
        Rule("Read and change your bookmarks", ["bookmarks"]),
        Rule("Read and change entries in the reading list", ["readingList"]),
        Rule("Read and modify data you copy and paste", ["clipboardRead", "clipboardWrite"]),
        Rule("Read data you copy and paste", ["clipboardRead"]),
        Rule("Modify data you copy and paste", ["clipboardWrite"]),
        Rule("Capture content of your screen", ["desktopCapture"]),
        Rule("Manage your downloads", ["downloads"]),
        Rule("Open downloaded files", ["downloads.open"]),
        Rule("Know your email address", ["identity.email"]),
        Rule("Change and grant access to features such as geolocation, microphone, camera, cookies, etc., for all your websites and extensions, including this extension.",
             ["contentSettings"]),
        Rule("Manage your apps, extensions, and themes", ["management"]),
        Rule("Communicate with cooperating native applications", ["nativeMessaging"]),
        Rule("Change your privacy-related settings", ["privacy"]),
        Rule("View and manage your tab groups", ["tabGroups"]),
        Rule("Read all text spoken using synthesized speech", ["ttsEngine"]),
    ]

    public static func lines(_ permissions: some Sequence<String>, everywhere: Bool) -> [String] {
        var left = Set(permissions)
        if everywhere { left.subtract(underAllSites) }
        var lines: [String] = []
        for rule in rules where rule.needs.isSubset(of: left) {
            left.subtract(rule.needs.union(rule.absorbs))
            if !lines.contains(rule.line) { lines.append(rule.line) }
        }
        return lines
    }

    // Chrome's permissions.request warns on the newly asked names alone with hosts left out, and grants with no ask when they make no line.
    public static func request(_ asked: some Sequence<String>, holding held: some Sequence<String>) -> [String] {
        lines(Set(asked).subtracting(held), everywhere: false)
    }

    // Chrome's update compares the lines of the whole old and new sets with hosts left out, so a name another line already covers asks nothing.
    public static func added(_ asked: some Sequence<String>, to held: some Sequence<String>) -> [String] {
        let before = lines(held, everywhere: false)
        return lines(Set(held).union(asked), everywhere: false).filter { !before.contains($0) }
    }
}

// What the toolbar offers on a store item page.
public struct StoreOffer: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable {
        case add, busy, added, privateWindow

        public var title: String {
            switch self {
            case .added: "Added to Hush"
            case .privateWindow: "Add From a Main Window"
            case .add, .busy: "Add to Hush"
            }
        }
        public var acts: Bool { self == .add }
        public var tip: String {
            switch self {
            case .add: "Add this extension to Hush"
            case .busy: "Hush is adding an extension"
            case .added: "This extension is already in this Space"
            case .privateWindow: "A private window can't add an extension"
            }
        }
    }

    public let id: String
    public let state: State

    public init(id: String, installed: Bool, busy: Bool, inPrivate: Bool = false) {
        self.id = id
        state = inPrivate ? .privateWindow : installed ? .added : busy ? .busy : .add
    }
}
