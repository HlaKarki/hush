import Foundation
import Testing
@testable import HushCore

// An extension's files may use JSON5, so the scan has to agree with the parser on what hides a bracket and what only looks like it does.
@Suite struct JSONNestingTests {
    private func parsed(_ text: String) throws -> Int {
        func depth(_ value: Any) -> Int {
            if let array = value as? [Any] { return 1 + (array.map(depth).max() ?? 0) }
            if let object = value as? [String: Any] { return 1 + (object.values.map(depth).max() ?? 0) }
            return 0
        }
        return depth(try JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed))
    }

    @Test(arguments: [
        ("a line comment", "[1, // [[[ \" '\n[2]]", 2),
        ("a line comment a return ends", "[1, // [[[ \"\r[2]]", 2),
        ("a line comment only a newline or a return ends", "[1, // \u{2028} [[[ \u{0B} [[[\n[2]]", 2),
        ("a block comment", "[1, /* [[[ \" ' // \n */ [2]]", 2),
        ("a block comment with stars", "[1, /*** [[[ ***/ [2]]", 2),
        ("a block comment that opens with its own end", "[1, /*/ [[[ */ [2]]", 2),
        ("a block comment holding another's start", "[1, /* /* [[[ */ [2]]", 2),
        ("a block mark in a line comment", "[1, // /* \n[2]]", 2),
        ("a comment before the value", "/* [[[ */ // [[[\n[2]", 1),
        ("a comment after the value", "[2] // [[[", 1),
        ("a comment right after a number", "[1/*[[[*/,2//[[[\n]", 1),
        ("a single quoted string", "['[[[', [2]]", 2),
        ("a double quote in single quotes", "['\"', [[2]]]", 3),
        ("a single quote in double quotes", "[\"'\", [[2]]]", 3),
        ("an escaped single quote", "['\\'[[[', [2]]", 2),
        ("an escaped backslash before the end", "['\\\\', [[2]]]", 3),
        ("a comment mark in either string", "['/* //', \"/* //\", [[2]]]", 3),
        ("a string that goes on over a line", "['a\\\n[[[', [2]]", 2),
        ("a bare key", "{a: {b_$1: [2]}}", 3),
        ("a quote inside a bare key", "{a': {b\": [2]}}", 3),
        ("brackets inside a bare key", "{a[[[[: {b]}]},: [2]}}", 3),
        ("a slash inside a bare key", "{a/[[[: {b/]]]: [2]}}", 3),
        ("an escape inside a bare key", "{a\\/*: {\\//]\\\r\n]]: [2]}}", 3),
        ("a bare key after a comma and odd spaces", "{a: [1], \u{0B}\u{0C}b'[[[: {c: [2]}}", 3),
        ("a comment that ends a bare key", "{a/*[[[*/: {b//[[[\n: [2]}}", 3),
        ("a trailing comma", "[[2,],]", 2),
        ("numbers JSON has no form for", "[0x1F, +1, .5, 5., Infinity, -NaN, [2]]", 2),
    ])
    func theScanAgreesWithTheParser(form: String, text: String, depth: Int) throws {
        #expect(try parsed(text) == depth, "the parser on \(form)")
        #expect(JSONNesting.depth(Data(text.utf8)) == depth, "the scan on \(form)")
    }
}
