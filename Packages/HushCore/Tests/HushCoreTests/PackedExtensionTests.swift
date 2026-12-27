import Foundation
import Testing
import HushCore

@Suite struct PackedExtensionTests {
    // MARK: Fixtures

    private func varint(_ value: UInt64) -> [UInt8] {
        var left = value, out: [UInt8] = []
        repeat {
            let byte = UInt8(left & 0x7f)
            left >>= 7
            out.append(left == 0 ? byte : byte | 0x80)
        } while left != 0
        return out
    }

    private func field(_ number: Int, _ bytes: [UInt8]) -> [UInt8] {
        varint(UInt64(number << 3 | 2)) + varint(UInt64(bytes.count)) + bytes
    }

    private func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
    private func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> ($0 * 8) & 0xff) } }

    private struct File {
        var name: String
        var size: UInt32 = 3
        var mode: UInt32 = 0o100644
    }

    // A stored zip whose central directory says what each test needs, with no real file data behind the sizes.
    private func zip(_ files: [File], count: Int? = nil) -> [UInt8] {
        var local: [UInt8] = [], central: [UInt8] = []
        for file in files {
            let name = Array(file.name.utf8)
            let offset = UInt32(local.count)
            local += [0x50, 0x4b, 0x03, 0x04] + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0) + le32(0)
                + le16(name.count) + le16(0) + name
            central += [0x50, 0x4b, 0x01, 0x02] + le16(0x031e) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0)
                + le32(file.size) + le32(file.size) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(file.mode << 16) + le32(offset) + name
        }
        let end: [UInt8] = [0x50, 0x4b, 0x05, 0x06] + le16(0) + le16(0) + le16(count ?? files.count) + le16(count ?? files.count)
            + le32(UInt32(central.count)) + le32(UInt32(local.count)) + le16(0)
        return local + central + end
    }

    private let plain = [File(name: "manifest.json"), File(name: "icons/"), File(name: "icons/16.png")]
    private let key: [UInt8] = Array("a throwaway public key".utf8)
    private let other: [UInt8] = Array("the store's own key".utf8)

    private func crx(header: [UInt8], version: UInt32 = 3, zip payload: [UInt8]? = nil) -> Data {
        Data(Array("Cr24".utf8) + le32(version) + le32(UInt32(header.count)) + header + (payload ?? zip(plain)))
    }

    private func proof(_ key: [UInt8]) -> [UInt8] { field(1, key) + field(2, Array("signature".utf8)) }

    private func failure(_ data: Data) -> PackedFailure? {
        do {
            _ = try PackedFile.read(data)
            return nil
        } catch { return error }
    }

    private func listed(_ bytes: [UInt8]) -> PackedFailure? {
        let data = Data(bytes)
        do {
            return UnpackLimits().check(try ZipListing.entries(of: data, in: 0..<data.count))
        } catch { return error }
    }

    // MARK: Ids

    @Test func anIdIsTheFirstSixteenBytesOfTheHashInChromesLetters() {
        #expect(ExtensionID.of(Data()) == "odlameecjipmbmbejkplpemijjgpljce")
        #expect(ExtensionID.letters(Data(repeating: 0x1f, count: 16)) == String(repeating: "bp", count: 16))
        #expect(ExtensionID.letters(Data(repeating: 0, count: 15)) == nil)
    }

    @Test func anUnpackedFolderIsNamedByItsRealPathHoweverItIsGiven() throws {
        let made = FileManager.default.temporaryDirectory.appending(path: "hush-id-\(UUID().uuidString)")
        let folder = made.appending(path: "ext"), link = made.appending(path: "link")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let real = ExtensionID.folder(folder.path)
        // The temporary folder sits under /var, a link to /private/var, so even the plain path resolves.
        #expect(real.hasPrefix("/private/var/") && real.hasSuffix("/ext"))
        #expect([link.path, folder.path + "/", link.path + "/"].map(ExtensionID.folder) == [real, real, real])
        #expect(ExtensionID.folder("/tmp") == "/private/tmp")
        // A missing folder has no real path, so it keeps its own without the slash.
        #expect(ExtensionID.folder("/nowhere/hush/ext/") == "/nowhere/hush/ext")
    }

    // MARK: Protobuf

    @Test func theReaderWalksVarintsBytesAndFixedFieldsAndRefusesACutOne() throws {
        var reader = ProtoReader(Data(varint(1 << 3) + varint(300) + field(2, [7, 8]) + [UInt8(3 << 3 | 5), 1, 0, 0, 0] + [UInt8(4 << 3 | 1)] + [UInt8](repeating: 2, count: 8)))
        #expect(try reader.next() == ProtoReader.Field(number: 1, value: .varint(300)))
        #expect(try reader.next() == ProtoReader.Field(number: 2, value: .bytes(Data([7, 8]))))
        #expect(try reader.next() == ProtoReader.Field(number: 3, value: .fixed32(1)))
        #expect(try reader.next() == ProtoReader.Field(number: 4, value: .fixed64(0x0202020202020202)))
        #expect(try reader.next() == nil)

        var cut = ProtoReader(Data(varint(UInt64(2 << 3 | 2)) + varint(9) + [1, 2]))
        #expect(throws: PackedFailure.badHeader) { try cut.next() }
        var endless = ProtoReader(Data([UInt8](repeating: 0x80, count: 11)))
        #expect(throws: PackedFailure.badHeader) { try endless.next() }
        var group = ProtoReader(Data([UInt8(1 << 3 | 3)]))
        #expect(throws: PackedFailure.badHeader) { try group.next() }
    }

    // MARK: CRX

    @Test func aCRX3NamesItsFirstRSAKeyAndWhereItsArchiveStarts() throws {
        let header = field(2, proof(key)) + field(2, proof(other)) + field(3, proof(Array("an ecdsa key".utf8)))
        let read = try PackedFile.read(crx(header: header))
        #expect(read.id == ExtensionID.of(Data(key)))
        #expect(read.archive == (12 + header.count)..<(12 + header.count + zip(plain).count))
    }

    // Chrome names an extension by the id its signed header declares, which the store's key can come before.
    @Test func aCRX3WithASignedIdTakesTheKeyThatMatchesIt() throws {
        let declared = Array(ExtensionID.digest(Data(key)))
        let signed = field(10000, field(1, declared))
        let read = try PackedFile.read(crx(header: field(2, proof(other)) + field(2, proof(key)) + signed))
        #expect(read.id == ExtensionID.of(Data(key)))
        #expect(failure(crx(header: field(2, proof(other)) + signed)) == .noKey)
        #expect(failure(crx(header: field(2, proof(key)) + field(10000, field(1, [1, 2, 3])))) == .badHeader)
    }

    @Test func aCRX2AnUnknownVersionAndACutFileEachFailWithTheirReason() {
        let header = field(2, proof(key))
        #expect(failure(crx(header: header, version: 2)) == .crx2)
        #expect(failure(crx(header: header, version: 4)) == .crxVersion(4))
        #expect(failure(Data("Cr24".utf8) + Data([3, 0])) == .truncated)
        #expect(failure(crx(header: header).prefix(20)) == .truncated)
        #expect(failure(crx(header: header).prefix(12 + header.count)) == .noArchive)
        #expect(failure(crx(header: header, zip: Array("not a zip".utf8))) == .noArchive)
        #expect(failure(crx(header: [0xff, 0xff])) == .badHeader)
        #expect(failure(crx(header: field(3, proof(key)))) == .noKey)
        #expect(failure(crx(header: field(2, field(2, [1])))) == .noKey)
        #expect(failure(Data("<html>".utf8)) == .unknownKind)
        #expect(failure(Data()) == .unknownKind)
    }

    @Test func aPlainZipHasNoIdOfItsOwn() throws {
        let bytes = zip(plain)
        let read = try PackedFile.read(Data(bytes))
        #expect(read.id == nil)
        #expect(read.archive == 0..<bytes.count)
    }

    // A slice keeps its parent's indices, so every read has to count from the slice's start.
    @Test func aFileReadFromASliceParsesTheSame() throws {
        let header = field(2, proof(key))
        let whole = Data([9, 9, 9]) + crx(header: header)
        let read = try PackedFile.read(whole.dropFirst(3))
        #expect(read.id == ExtensionID.of(Data(key)))
        let entries = try ZipListing.entries(of: whole.dropFirst(3), in: read.archive)
        #expect(entries.map(\.name) == ["manifest.json", "icons/", "icons/16.png"])
    }

    // MARK: The archive's list

    @Test func theListNamesEachEntryWithItsSizeAndKind() throws {
        let bytes = zip([File(name: "manifest.json", size: 120), File(name: "icons/", size: 0, mode: 0o040755), File(name: "run", mode: 0o120777)])
        let entries = try ZipListing.entries(of: Data(bytes), in: 0..<bytes.count)
        #expect(entries == [
            PackedEntry(name: "manifest.json", size: 120, link: false),
            PackedEntry(name: "icons/", size: 0, link: false),
            PackedEntry(name: "run", size: 3, link: true),
        ])
    }

    @Test func aCutOrLyingArchiveIsRefused() {
        let bytes = zip(plain)
        #expect(listed(Array(bytes.prefix(bytes.count - 30))) == .badArchive)
        #expect(listed(Array(bytes.prefix(40))) == .badArchive)
        #expect(listed(zip(plain, count: 9)) == .badArchive)
        #expect(listed(zip(plain, count: 0xffff)) == .zip64)
        #expect(listed(zip([File(name: "big", size: 0xffff_ffff)])) == .zip64)
        #expect(listed(bytes) == nil)
        // A comment after the end record still leaves the record findable.
        #expect(listed(Array(bytes.dropLast(2)) + le16(5) + Array("hello".utf8)) == nil)
    }

    @Test func entriesThatWouldLeaveTheFolderAndLinksAreRefused() {
        #expect(listed(zip([File(name: "../evil.js")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "a/../../evil.js")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "/etc/evil")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "a\u{0}b")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "a\\..\\..\\evil.js")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "\\evil.js")])) == .unsafeEntry)
        #expect(listed(zip([File(name: "a..b/c..js")])) == nil)
        #expect(listed(zip([File(name: "manifest.json"), File(name: "link", mode: 0o120777)])) == .link)
    }

    @Test func theLimitsCapTheFileCountAndTheUnpackedSize() {
        let limits = UnpackLimits(bytes: 100, files: 3)
        let small = PackedEntry(name: "a", size: 40, link: false)
        #expect(limits.check([small, small]) == nil)
        #expect(limits.check([small, small, small]) == .tooLarge)
        #expect(limits.check([PackedEntry](repeating: PackedEntry(name: "a", size: 1, link: false), count: 4)) == .tooManyFiles)
        // Sizes near the top of the range can't wrap the sum back under the cap.
        let huge = PackedEntry(name: "a", size: .max, link: false)
        #expect(limits.check([huge, huge]) == .tooLarge)
        #expect(UnpackLimits().bytes == 200 * 1024 * 1024)
    }

    // MARK: The manifest

    private func manifest(_ fields: String) throws -> PackedManifest {
        try PackedManifest(json: Data("{\(fields)}".utf8))
    }

    @Test func aManifestGivesItsNameAndVersion() throws {
        let read = try manifest(#""manifest_version": 3, "name": "Hush Verify", "version": "1.0.2""#)
        #expect(read.name == "Hush Verify")
        #expect(read.version == "1.0.2")
        #expect(read.key == nil)
        #expect(read.messageKey == nil)
        let commented = try PackedManifest(json: Data("{\n// Chrome allows this\n\"name\": \"A\", \"version\": \"3\"\n}".utf8))
        #expect(commented.version == "3")
    }

    @Test func aManifestThatCantBeReadOrHasNoUsableVersionIsRefused() {
        #expect(throws: PackedFailure.badManifest) { try PackedManifest(json: Data("not json".utf8)) }
        #expect(throws: PackedFailure.badManifest) { try PackedManifest(json: Data("[1]".utf8)) }
        #expect(throws: PackedFailure.badManifest) { try manifest(#""version": "1""#) }
        #expect(throws: PackedFailure.badVersion) { try manifest(#""name": "A""#) }
        // The version names a folder, so only Chrome's one to four numbers pass.
        for bad in ["", "1.", ".1", "1..2", "1.2.3.4.5", "1.0-beta", "../1", "1/2", " 1", "1234567890"] {
            #expect(throws: PackedFailure.badVersion) { try manifest(#""name": "A", "version": "\#(bad)""#) }
        }
        #expect(throws: PackedFailure.badVersion) { try manifest(#""name": "A", "version": 2"#) }
    }

    @Test func aManifestNestedPastTheLimitIsRefusedLikeOneThatCantBeRead() throws {
        func nested(_ depth: Int) -> String { String(repeating: "[", count: depth) + String(repeating: "]", count: depth) }
        let most = PackedManifest.maxDepth
        #expect(try manifest(#""name": "A", "version": "1", "x": \#(nested(most - 1))"#).name == "A")
        #expect(throws: PackedFailure.badManifest) { try manifest(#""name": "A", "version": "1", "x": \#(nested(most))"#) }
        // A comment or a string full of brackets is no nesting.
        #expect(try manifest("/* \(nested(most).dropLast(most)) */ 'name': '\(nested(most))', \"version\": \"1\"").name == nested(most))
    }

    @Test func versionsThatDifferOnlyInTrailingZerosAreTheSame() {
        #expect(PackedManifest.same("1.0", "1"))
        #expect(PackedManifest.same("1.0.0.0", "1.0"))
        #expect(PackedManifest.same("1.02", "1.2"))
        #expect(!PackedManifest.same("1.0", "1.0.1"))
        #expect(!PackedManifest.same("2.0", "1.0"))
    }

    @Test func theIdComesFromTheFilesKeyThenTheManifestsKeyThenTheName() throws {
        let der = Data("a throwaway public key".utf8)
        let keyed = try manifest(#""name": "A", "version": "1", "key": "\#(der.base64EncodedString())""#)
        #expect(keyed.key == der)
        #expect(keyed.id(crx: "abcd", messages: nil) == "abcd")
        #expect(keyed.id(crx: nil, messages: nil) == ExtensionID.of(der))
        // A key that isn't base64 counts as no key.
        let broken = try manifest(#""name": "A", "version": "1", "key": "***""#)
        #expect(broken.key == nil)

        let named = try manifest(#""name": "Hush Verify", "version": "1""#)
        #expect(named.id(crx: nil, messages: nil) == ExtensionID.of(Data("zip:Hush Verify".utf8)))
        // The same extension at another version keeps its id, so the new one takes the old one's place.
        #expect(try manifest(#""name": "Hush Verify", "version": "2""#).id(crx: nil, messages: nil) == named.id(crx: nil, messages: nil))
        #expect(try manifest(#""name": "Other", "version": "1""#).id(crx: nil, messages: nil) != named.id(crx: nil, messages: nil))
    }

    // Many extensions name themselves __MSG_extName__, so the id reads the name from the default locale.
    @Test func aLocalizedNameIsReadFromTheDefaultLocale() throws {
        let read = try manifest(#""name": "__MSG_extName__", "version": "1", "default_locale": "en_US""#)
        #expect(read.messageKey == "extName")
        #expect(read.locale == "en_US")
        let messages = Data(#"{"EXTNAME": {"message": "Dark Reader"}, "other": {"message": "x"}}"#.utf8)
        #expect(read.shownName(messages: messages) == "Dark Reader")
        #expect(read.id(crx: nil, messages: messages) == ExtensionID.of(Data("zip:Dark Reader".utf8)))
        #expect(read.shownName(messages: nil) == "__MSG_extName__")
        #expect(read.shownName(messages: Data("{}".utf8)) == "__MSG_extName__")
        let deep = String(repeating: "[", count: PackedManifest.maxDepth) + String(repeating: "]", count: PackedManifest.maxDepth)
        #expect(read.shownName(messages: Data(#"{"extName": {"message": "Dark Reader"}, "x": \#(deep)}"#.utf8)) == "__MSG_extName__")
        // The locale names a folder, so one with a slash or dots is dropped.
        #expect(try manifest(#""name": "__MSG_a__", "version": "1", "default_locale": "../x""#).locale == nil)
        #expect(try manifest(#""name": "A", "version": "1", "default_locale": "en""#).messageKey == nil)
    }

    // MARK: Hush's copy

    @Test func aCopySitsUnderExtensionsThenItsIdThenItsVersion() {
        #expect(PackedCopy.version(at: "/p/Extensions/abcd/1.2", id: "abcd") == "1.2")
        #expect(PackedCopy.version(at: "/p/Extensions/abcd/1.2/", id: "abcd") == "1.2")
        #expect(PackedCopy.version(at: "/p/Extensions/other/1.2", id: "abcd") == nil)
        #expect(PackedCopy.version(at: "/p/Stuff/abcd/1.2", id: "abcd") == nil)
        #expect(PackedCopy.version(at: "/Users/sam/dev/extension", id: "abcd") == nil)
        #expect(PackedCopy.version(at: "/abcd/1.2", id: "abcd") == nil)
    }

    @Test func everyFailureSaysWhyInItsOwnWords() {
        let all: [PackedFailure] = [.unreadable, .unknownKind, .crx2, .crxVersion(4), .truncated, .badHeader, .noKey, .noArchive, .badArchive,
                                    .zip64, .tooManyFiles, .tooLarge, .unsafeEntry, .link, .didntUnpack, .noManifest, .badManifest,
                                    .badVersion, .didntLoad, .privateWindow, .unsupported]
        #expect(Set(all.map(\.code)).count == all.count)
        #expect(Set(all.map(\.said)).count == all.count)
        #expect(PackedFailure.crx2.code == "crx2")
        #expect(PackedFailure.crxVersion(4).code == "crxVersion")
    }
}
