import Foundation

// A decoder recurses once a level and a queue's thread has 512 KB of stack, so text from outside is measured before it is decoded.
public enum JSONNesting {
    public static func depth(_ text: Data) -> Int {
        var deepest = 0
        walk(text) { _, depth, _ in deepest = max(deepest, depth) }
        return deepest
    }

    // JSON escapes a NUL, so a raw one means UTF-16 or UTF-32, which the decoder reads but this scan can't.
    public static func fits(_ text: Data, within limit: Int) -> Bool {
        !text.contains(0) && depth(text) <= limit
    }

    // The outer value with every array and object inside it emptied, so its own fields decode at any depth. Nil for text the scan can't read.
    static func topLevel(_ text: Data) -> Data? {
        guard !text.contains(0) else { return nil }
        var kept = Data()
        walk(text) { byte, depth, bracket in
            if depth <= 1 || (depth == 2 && bracket) { kept.append(byte) }
        }
        return kept
    }

    private enum Place {
        case open, slash, lineComment, blockComment, blockCommentStar
        case string(quote: UInt8), escape(quote: UInt8)
        case bareKey, bareKeySlash, bareKeyEscape, bareKeyReturn
    }

    // A bracket counts as part of the level it opens or closes.
    // It reads JSON5 for every caller, since a plain JSON decoder stops at the first comment, single quote or bare key and never gets to what they hide.
    private static func walk(_ text: Data, _ visit: (_ byte: UInt8, _ depth: Int, _ bracket: Bool) -> Void) {
        text.withUnsafeBytes { bytes in
            var place = Place.open
            var objects: [Bool] = []
            var awaitsKey = false
            for byte in bytes {
                switch place {
                case .string(let quote):
                    if byte == 0x5C { place = .escape(quote: quote) } else if byte == quote { place = .open }
                case .escape(let quote):
                    place = .string(quote: quote)
                case .lineComment:
                    if byte == 0x0A || byte == 0x0D { place = .open }
                case .blockComment, .blockCommentStar:
                    if byte == UInt8(ascii: "*") {
                        place = .blockCommentStar
                    } else if case .blockCommentStar = place, byte == UInt8(ascii: "/") {
                        place = .open
                    } else {
                        place = .blockComment
                    }
                case .slash where byte == UInt8(ascii: "/"), .bareKeySlash where byte == UInt8(ascii: "/"):
                    place = .lineComment
                case .slash where byte == UInt8(ascii: "*"), .bareKeySlash where byte == UInt8(ascii: "*"):
                    place = .blockComment
                // The parser takes any letter in a bare key, brackets, quotes and commas too, until a colon, a space or a comment.
                case .bareKeyReturn where byte == 0x0A:
                    place = .bareKey
                case .bareKey, .bareKeySlash, .bareKeyReturn:
                    switch byte {
                    case UInt8(ascii: ":"), 0x20, 0x09, 0x0A, 0x0D: place = .open
                    case UInt8(ascii: "/"): place = .bareKeySlash
                    case 0x5C: place = .bareKeyEscape
                    default: place = .bareKey
                    }
                // A return and a newline after a backslash are one line end.
                case .bareKeyEscape:
                    place = byte == 0x0D ? .bareKeyReturn : .bareKey
                case .open, .slash:
                    place = .open
                    switch byte {
                    case UInt8(ascii: "["), UInt8(ascii: "{"):
                        awaitsKey = byte == UInt8(ascii: "{")
                        objects.append(awaitsKey)
                        visit(byte, objects.count, true)
                        continue
                    case UInt8(ascii: "]"), UInt8(ascii: "}"):
                        awaitsKey = false
                        visit(byte, objects.count, true)
                        _ = objects.popLast()
                        continue
                    case UInt8(ascii: "\""), UInt8(ascii: "'"):
                        awaitsKey = false
                        place = .string(quote: byte)
                    case UInt8(ascii: ","): awaitsKey = objects.last ?? false
                    case UInt8(ascii: "/"): place = .slash
                    // The parser also skips a vertical tab and a form feed ahead of a key.
                    case 0x20, 0x09...0x0D: break
                    default:
                        if awaitsKey { place = byte == 0x5C ? .bareKeyEscape : .bareKey }
                        awaitsKey = false
                    }
                }
                visit(byte, objects.count, false)
            }
        }
    }
}
