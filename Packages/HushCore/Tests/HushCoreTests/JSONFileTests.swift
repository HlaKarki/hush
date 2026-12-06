import Foundation
import Testing
@testable import HushCore

@Suite struct JSONFileTests {
    struct Doc: Codable, Equatable {
        var b = 2
        var a = 1
    }

    @Test func aMissingFileReadsAsNothingAndLeavesNoAside() throws {
        let dir = try folder()
        let read = JSONFile.read(Doc.self, from: dir.appending(path: "doc.json"))
        #expect(read.value == nil && read.aside == nil && read.error == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func aWrittenFileRoundTripsPrettyAndSorted() throws {
        let file = try folder().appending(path: "doc.json")
        try JSONFile.write(Doc(), to: file)
        #expect(JSONFile.read(Doc.self, from: file).value == Doc())
        #expect(try String(contentsOf: file, encoding: .utf8) == "{\n  \"a\" : 1,\n  \"b\" : 2\n}")
    }

    @Test func anUnreadableFileMovesAsideOverAnOlderOneAndSaysWhy() throws {
        let dir = try folder()
        let file = dir.appending(path: "doc.json")
        let aside = dir.appending(path: "doc.broken.json")
        try Data("an older broken file".utf8).write(to: aside)
        try Data(#"{"a": "one"}"#.utf8).write(to: file)
        let read = JSONFile.read(Doc.self, from: file)
        #expect(read.value == nil && read.error != nil)
        #expect(read.aside == aside)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: aside, encoding: .utf8) == #"{"a": "one"}"#)
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "jsonfile-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
