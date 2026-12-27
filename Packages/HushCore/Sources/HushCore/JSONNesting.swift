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

    // A bracket counts as part of the level it opens or closes.
    private static func walk(_ text: Data, _ visit: (_ byte: UInt8, _ depth: Int, _ bracket: Bool) -> Void) {
        text.withUnsafeBytes { bytes in
            var depth = 0
            var inString = false
            var escaped = false
            for byte in bytes {
                if inString {
                    visit(byte, depth, false)
                    if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { inString = false }
                    continue
                }
                switch byte {
                case 0x5B, 0x7B:
                    depth += 1
                    visit(byte, depth, true)
                case 0x5D, 0x7D:
                    visit(byte, depth, true)
                    depth = max(0, depth - 1)
                default:
                    inString = byte == 0x22
                    visit(byte, depth, false)
                }
            }
        }
    }
}
