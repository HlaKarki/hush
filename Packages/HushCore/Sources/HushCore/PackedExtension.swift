import CryptoKit
import Foundation

public enum PackedFailure: Error, Equatable, Sendable {
    case unreadable
    case unknownKind
    case crx2
    case crxVersion(UInt32)
    case truncated
    case badHeader
    case noKey
    case noArchive
    case badArchive
    case zip64
    case tooManyFiles
    case tooLarge
    case unsafeEntry
    case link
    case didntUnpack
    case noManifest
    case badManifest
    case badVersion
    case didntLoad
    case privateWindow
    case unsupported

    // The name a log line and a test use, which never holds a path or a title.
    public var code: String {
        switch self {
        case .crxVersion: "crxVersion"
        default: String(describing: self)
        }
    }

    public var said: String {
        switch self {
        case .unreadable: "That file can't be read"
        case .unknownKind: "That file isn't a CRX or a ZIP"
        case .crx2: "That file uses the old CRX2 format"
        case .crxVersion(let version): "That file is a CRX of version \(version), which Hush can't read"
        case .truncated: "That file is cut short"
        case .badHeader: "That file's CRX header is damaged"
        case .noKey: "That file's CRX header names no key for its extension"
        case .noArchive: "That file holds no archive"
        case .badArchive: "That file's archive is cut short or damaged"
        case .zip64: "That file's archive is a ZIP64, which Hush can't read"
        case .tooManyFiles: "That extension holds too many files"
        case .tooLarge: "That extension is too large"
        case .unsafeEntry: "That file would unpack outside its own folder"
        case .link: "That file holds a link, which Hush won't unpack"
        case .didntUnpack: "That file didn't unpack"
        case .noManifest: "That file has no manifest.json"
        case .badManifest: "That file's manifest.json can't be read"
        case .badVersion: "That file's manifest names no version Chrome would take"
        case .didntLoad: "That extension didn't load"
        case .privateWindow: "A private window takes no extensions"
        case .unsupported: "This build adds extensions from the Chrome Web Store"
        }
    }
}

public struct PackedInstall: Equatable, Sendable {
    public enum Outcome: String, Sendable {
        case installed, updated, same
        // The user removed the extension while its new version was on the way, so the update ends with no failure.
        case removed
    }

    public let id: String
    public let name: String
    public let version: String
    public let outcome: Outcome

    public init(id: String, name: String, version: String, outcome: Outcome) {
        self.id = id
        self.name = name
        self.version = version
        self.outcome = outcome
    }
}

public enum ExtensionID {
    private static let alphabet = Array("abcdefghijklmnop")

    public static func digest(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes).prefix(16)) }

    public static func isID(_ text: String) -> Bool { text.count == 32 && text.allSatisfy(alphabet.contains) }

    public static func letters(_ digest: Data) -> String? {
        guard digest.count == 16 else { return nil }
        return String(digest.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] })
    }

    // Chrome's rule: the first 16 bytes of the SHA-256 of a key, each half byte as a letter from a to p.
    public static func of(_ bytes: Data) -> String { letters(digest(bytes)) ?? "" }

    // Chrome names an unpacked folder by its absolute path with links resolved, so /tmp, a link and a trailing slash all reach one id.
    public static func folder(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path }
        defer { free(real) }
        return String(cString: real)
    }
}

public struct ProtoReader {
    public enum Value: Equatable, Sendable {
        case varint(UInt64)
        case bytes(Data)
        case fixed32(UInt32)
        case fixed64(UInt64)
    }

    public struct Field: Equatable, Sendable {
        public let number: Int
        public let value: Value

        public init(number: Int, value: Value) {
            self.number = number
            self.value = value
        }
    }

    private let data: Data
    private var at: Int

    public init(_ data: Data) {
        self.data = data
        at = data.startIndex
    }

    public mutating func next() throws(PackedFailure) -> Field? {
        guard at < data.endIndex else { return nil }
        let tag = try varint()
        guard tag >> 3 > 0, tag >> 3 <= UInt64(Int32.max) else { throw .badHeader }
        let number = Int(tag >> 3)
        switch tag & 7 {
        case 0:
            return Field(number: number, value: .varint(try varint()))
        case 1:
            return Field(number: number, value: .fixed64(try fixed(8)))
        case 2:
            let length = try varint()
            guard length <= UInt64(data.endIndex - at) else { throw .badHeader }
            let end = at + Int(length)
            defer { at = end }
            return Field(number: number, value: .bytes(data.subdata(in: at..<end)))
        case 5:
            return Field(number: number, value: .fixed32(UInt32(try fixed(4))))
        default:
            throw .badHeader
        }
    }

    private mutating func varint() throws(PackedFailure) -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: 70, by: 7) {
            guard at < data.endIndex else { throw .badHeader }
            let byte = data[at]
            at += 1
            value |= UInt64(byte & 0x7f) << UInt64(shift)
            if byte & 0x80 == 0 { return value }
        }
        throw .badHeader
    }

    private mutating func fixed(_ count: Int) throws(PackedFailure) -> UInt64 {
        guard data.endIndex - at >= count else { throw .badHeader }
        defer { at += count }
        return (0..<count).reduce(UInt64(0)) { $0 | UInt64(data[at + $1]) << UInt64($1 * 8) }
    }
}

public enum PackedFile {
    private static let crxMagic = Array("Cr24".utf8)

    // The user picked the file from disk, so nothing here checks a CRX's signature and the id is only what its header names.
    public static func read(_ data: Data) throws(PackedFailure) -> (id: String?, archive: Range<Int>) {
        let bytes = Bytes(data)
        if bytes.starts(with: [0x50, 0x4b], at: 0) { return (nil, 0..<data.count) }
        guard bytes.starts(with: crxMagic, at: 0) else { throw .unknownKind }
        guard let version = bytes.le32(4), let length = bytes.le32(8) else { throw .truncated }
        guard version != 2 else { throw .crx2 }
        guard version == 3 else { throw .crxVersion(version) }
        guard UInt64(length) <= UInt64(data.count - 12) else { throw .truncated }
        let start = 12 + Int(length)
        let id = try id(header: data.subdata(in: (data.startIndex + 12)..<(data.startIndex + start)))
        guard bytes.starts(with: [0x50, 0x4b, 0x03, 0x04], at: start) || bytes.starts(with: [0x50, 0x4b, 0x05, 0x06], at: start) else {
            throw .noArchive
        }
        return (id, start..<data.count)
    }

    // Chrome takes the id the signed header declares, so a key listed first can belong to the store and not the extension.
    private static func id(header: Data) throws(PackedFailure) -> String {
        var rsa: [Data] = [], others: [Data] = [], declared: Data?
        var reader = ProtoReader(header)
        while let field = try reader.next() {
            guard case .bytes(let body) = field.value else { continue }
            switch field.number {
            case 2: if let key = try bytes(1, in: body) { rsa.append(key) }
            case 3: if let key = try bytes(1, in: body) { others.append(key) }
            case 10000:
                guard let id = try bytes(1, in: body) else { continue }
                guard id.count == 16 else { throw .badHeader }
                declared = id
            default: continue
            }
        }
        guard let declared else {
            guard let first = rsa.first else { throw .noKey }
            return ExtensionID.of(first)
        }
        guard (rsa + others).contains(where: { ExtensionID.digest($0) == declared }), let id = ExtensionID.letters(declared) else { throw .noKey }
        return id
    }

    private static func bytes(_ number: Int, in message: Data) throws(PackedFailure) -> Data? {
        var reader = ProtoReader(message)
        while let field = try reader.next() {
            if field.number == number, case .bytes(let body) = field.value, !body.isEmpty { return body }
        }
        return nil
    }
}

// Reads little-endian numbers by offset from the data's start, since a slice keeps its parent's indices.
struct Bytes {
    let data: Data

    init(_ data: Data) { self.data = data }

    var count: Int { data.count }

    func starts(with prefix: [UInt8], at offset: Int) -> Bool {
        guard offset >= 0, count - offset >= prefix.count else { return false }
        return prefix.indices.allSatisfy { data[data.startIndex + offset + $0] == prefix[$0] }
    }

    func le16(_ offset: Int) -> Int? {
        guard offset >= 0, count - offset >= 2 else { return nil }
        let base = data.startIndex + offset
        return Int(data[base]) | Int(data[base + 1]) << 8
    }

    func le32(_ offset: Int) -> UInt32? {
        guard offset >= 0, count - offset >= 4 else { return nil }
        let base = data.startIndex + offset
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[base + $1]) << UInt32($1 * 8) }
    }

    func text(_ offset: Int, _ length: Int) -> String? {
        guard offset >= 0, length >= 0, count - offset >= length else { return nil }
        let base = data.startIndex + offset
        return String(decoding: data[base..<(base + length)], as: UTF8.self)
    }
}

public struct PackedEntry: Equatable, Sendable {
    public let name: String
    public let size: UInt64
    public let link: Bool

    public init(name: String, size: UInt64, link: Bool) {
        self.name = name
        self.size = size
        self.link = link
    }
}

public enum ZipListing {
    // What the archive's central directory says it holds, read before anything unpacks.
    public static func entries(of data: Data, in archive: Range<Int>) throws(PackedFailure) -> [PackedEntry] {
        guard archive.lowerBound >= 0, archive.upperBound <= data.count, archive.count >= 22 else { throw .badArchive }
        let bytes = Bytes(data.subdata(in: (data.startIndex + archive.lowerBound)..<(data.startIndex + archive.upperBound)))
        // The end record sits before a comment of at most 65,535 bytes, so the search starts from the back.
        let last = bytes.count - 22
        guard let end = stride(from: last, through: max(0, last - 0xffff), by: -1).first(where: {
            bytes.starts(with: [0x50, 0x4b, 0x05, 0x06], at: $0) && bytes.le16($0 + 20) == bytes.count - $0 - 22
        }), let total = bytes.le16(end + 10), let size = bytes.le32(end + 12), let offset = bytes.le32(end + 16) else { throw .badArchive }
        guard total != 0xffff, size != 0xffff_ffff, offset != 0xffff_ffff else { throw .zip64 }
        guard UInt64(offset) + UInt64(size) <= UInt64(end) else { throw .badArchive }
        var at = end - Int(size)
        var entries: [PackedEntry] = []
        for _ in 0..<total {
            guard at + 46 <= end, bytes.starts(with: [0x50, 0x4b, 0x01, 0x02], at: at), let unpacked = bytes.le32(at + 24),
                  let nameLength = bytes.le16(at + 28), let extra = bytes.le16(at + 30), let comment = bytes.le16(at + 32),
                  let attributes = bytes.le32(at + 38), at + 46 + nameLength + extra + comment <= end,
                  let name = bytes.text(at + 46, nameLength) else { throw .badArchive }
            guard unpacked != 0xffff_ffff else { throw .zip64 }
            entries.append(PackedEntry(name: name, size: UInt64(unpacked), link: attributes >> 16 & 0o170000 == 0o120000))
            at += 46 + nameLength + extra + comment
        }
        return entries
    }
}

public struct UnpackLimits: Sendable {
    public var bytes: UInt64
    public var files: Int

    public init(bytes: UInt64 = 200 * 1024 * 1024, files: Int = 20000) {
        self.bytes = bytes
        self.files = files
    }

    // The same check runs on the archive's own list and again on the unpacked tree, since a list can lie.
    public func check(_ entries: [PackedEntry]) -> PackedFailure? {
        guard entries.count <= files else { return .tooManyFiles }
        var total: UInt64 = 0
        for entry in entries {
            // The unpacker reads a backslash from a Windows archive as a slash, so the check does too.
            let name = entry.name.replacingOccurrences(of: "\\", with: "/")
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\u{0}"), !parts.contains("..") else { return .unsafeEntry }
            guard !entry.link else { return .link }
            let (sum, overflow) = total.addingReportingOverflow(entry.size)
            guard !overflow, sum <= bytes else { return .tooLarge }
            total = sum
        }
        return nil
    }
}

public struct PackedManifest: Equatable, Sendable {
    public let name: String
    public let version: String
    public let key: Data?
    // The message a name like __MSG_extName__ points at, and the folder of the locale that holds it.
    public let messageKey: String?
    public let locale: String?

    // A real manifest nests about 4 levels, so this refuses only a file made to run the parser out of stack.
    public static let maxDepth = 64

    // Chrome reads a manifest with comments in it, so this does too.
    private static func fields(_ json: Data) -> [String: Any]? {
        guard JSONNesting.fits(json, within: maxDepth) else { return nil }
        return (try? JSONSerialization.jsonObject(with: json, options: .json5Allowed)) as? [String: Any]
    }

    public init(json: Data) throws(PackedFailure) {
        guard let fields = Self.fields(json), let name = fields["name"] as? String,
              !name.isEmpty else { throw .badManifest }
        guard let version = fields["version"] as? String, Self.usable(version) else { throw .badVersion }
        self.name = name
        self.version = version
        key = (fields["key"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }.flatMap { $0.isEmpty ? nil : $0 }
        let message = name.hasPrefix("__MSG_") && name.hasSuffix("__") && name.count > 8 ? String(name.dropFirst(6).dropLast(2)) : nil
        messageKey = message
        let named = fields["default_locale"] as? String
        locale = message == nil ? nil : named.flatMap { locale in
            !locale.isEmpty && locale.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") } ? locale : nil
        }
    }

    // The version names the copy's folder, so only Chrome's one to four numbers pass.
    private static func usable(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.count <= 9 && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    public static func same(_ one: String, _ other: String) -> Bool {
        func numbers(_ version: String) -> [Int] {
            var parts = version.split(separator: ".").map { Int($0) ?? -1 }
            while parts.last == 0 { parts.removeLast() }
            return parts
        }
        return numbers(one) == numbers(other)
    }

    public func shownName(messages: Data?) -> String {
        guard let messageKey, let messages, let all = Self.fields(messages),
              let found = all.first(where: { $0.key.caseInsensitiveCompare(messageKey) == .orderedSame })?.value as? [String: Any],
              let message = found["message"] as? String, !message.isEmpty else { return name }
        return message
    }

    // A zip with no key is named by its name, so a new version takes the old one's place and every Space gives it one id.
    public func id(crx: String?, messages: Data?) -> String {
        if let crx { return crx }
        if let key { return ExtensionID.of(key) }
        return ExtensionID.of(Data("zip:\(shownName(messages: messages))".utf8))
    }
}

public enum PackedCopy {
    public static let folder = "Extensions"

    public static func version(at path: String, id: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count >= 3, parts[parts.count - 3] == folder, parts[parts.count - 2] == id else { return nil }
        return String(parts[parts.count - 1])
    }
}
