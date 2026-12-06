public enum FrameName {
    public static func line(image: String, symbol: String?, offset: UInt) -> String {
        symbol.map { "\(image) \($0) + \(offset)" } ?? "\(image) + \(offset)"
    }

    // Xcode's Debug build runs the app's code from Hush.debug.dylib, so that image reads as the app.
    public static func image(_ path: String) -> String {
        let file = path.split(separator: "/").last.map(String.init) ?? path
        return file.hasSuffix(".debug.dylib") ? String(file.dropLast(".debug.dylib".count)) : file
    }

    // A non-leaf function's stale lr names the pc's own function again, so frame 1 goes when it repeats frame 0's symbol.
    public static func fold(_ frames: [String]) -> [String] {
        guard frames.count > 1, symbol(frames[0]) == symbol(frames[1]) else { return frames }
        return [frames[0]] + frames.dropFirst(2)
    }

    // AppKit lays out and draws from a run loop source on macOS 27, between the same checkpoints as other work, so the stack tells drawing apart.
    public static func drawing(_ samples: [[String]]) -> Bool {
        samples.filter { $0.contains(where: display) }.count * 2 > samples.count
    }

    public static func short(_ symbol: String, own module: String = "Hush") -> String {
        shortened(symbol, own: module) ?? symbol
    }

    private static let makes = [
        "type metadata ", "__swift_", "outlined ", "reabstraction thunk helper ", "partial apply forwarder for reabstraction thunk helper ",
        "lazy protocol witness table ",
    ]

    // A frame with no symbol or one the compiler made names nothing a reader knows, so a stall's place skips it.
    public static func made(_ frame: String) -> Bool {
        let symbol = symbol(frame)
        guard let space = symbol.firstIndex(of: " ") else { return true }
        let name = symbol[symbol.index(after: space)...]
        return makes.contains { name.hasPrefix($0) }
    }

    // Every main thread stack ends in the run loop that boot started, so a stall's place is looked for above the innermost one.
    static func runLoop(_ frame: String) -> Bool {
        let symbol = symbol(frame)
        guard let space = symbol.firstIndex(of: " ") else { return false }
        return symbol[symbol.index(after: space)...].drop { $0 == "_" }.hasPrefix("CFRunLoopRun")
    }

    static func named(_ frame: String) -> Bool { symbol(frame).contains(" ") }

    static func display(_ frame: String) -> Bool {
        let symbol = symbol(frame)
        return symbol.hasSuffix(" NSDisplayCycleFlush") || symbol.hasSuffix(" CA::Transaction::commit()")
    }

    static func symbol(_ frame: String) -> Substring {
        frame.range(of: " + ", options: .backwards).map { frame[..<$0.lowerBound] } ?? frame[...]
    }

    private static let words = ["static ", "@objc ", "merged ", "partial apply forwarder for ", "partial apply for "]
    private static let resumes = [") suspend resume partial function for ", ") await resume partial function for "]

    // Swift's Regex took most of a millisecond per symbol, so this reads the demangled text by hand.
    private static func shortened(_ symbol: String, own: String) -> String? {
        var rest = unprivate(symbol)[...]
        if let suffix = rest.range(of: " with unmangled suffix \""), rest.hasSuffix("\"") { rest = rest[..<suffix.lowerBound] }
        var lead = ""
        while true {
            if let word = words.first(where: { rest.hasPrefix($0) }) {
                lead += word
                rest = rest.dropFirst(word.count)
            } else if rest.first == "(", case let digits = rest.dropFirst().prefix(while: \.isNumber), !digits.isEmpty,
                      let tail = resumes.first(where: { rest[digits.endIndex...].hasPrefix($0) }) {
                let end = rest.index(digits.endIndex, offsetBy: tail.count)
                lead += rest[..<end]
                rest = rest[end...]
            } else if let after = closure(rest) {
                guard let end = find(rest[after...], [" in "]) else { return nil }
                lead += rest[..<after] + "in "
                rest = rest[rest.index(end, offsetBy: 4)...]
            } else if rest.hasPrefix("generic specialization <") || rest.hasPrefix("function signature specialization <") {
                guard let open = rest.firstIndex(of: "<"), let close = closing(rest, from: open),
                      rest[rest.index(after: close)...].hasPrefix(" of ") else { return nil }
                rest = rest[rest.index(close, offsetBy: 5)...]
            } else {
                break
            }
        }
        if rest.hasPrefix("(extension in "), let close = rest.firstIndex(of: ")"), rest[close...].hasPrefix("):") {
            rest = rest[rest.index(close, offsetBy: 2)...]
        }
        if rest.hasPrefix("__C.") { rest = rest.dropFirst(4) }
        // A closure in main.swift's top-level code sits in the module itself.
        if !lead.isEmpty, !rest.isEmpty, rest.allSatisfy(word) { return lead + rest }

        guard let split = find(rest, ["(", " : "]) else { return nil }
        var name = ""
        var at = rest.startIndex
        while let open = rest[at..<split].firstIndex(of: "<") {
            guard let close = closing(rest, from: open), close < split else { return nil }
            name += rest[at..<open]
            at = rest.index(after: close)
        }
        name += rest[at..<split]
        guard !name.isEmpty, name.allSatisfy({ word($0) || $0 == "$" || $0 == "." }) else { return nil }
        if name.hasPrefix(own + ".") { name.removeFirst(own.count + 1) }
        guard rest[split] == "(" else { return lead + name }

        guard let close = closing(rest, from: split), effects(rest[rest.index(after: close)...]) else { return nil }
        var labels = ""
        var params = rest[rest.index(after: split)..<close]
        while !params.isEmpty {
            let end = find(params, [", "]) ?? params.endIndex
            let label = params.prefix(while: word)
            labels += (!label.isEmpty && params[label.endIndex...].hasPrefix(": ") ? String(label) : "_") + ":"
            params = end == params.endIndex ? params[end...] : params[params.index(end, offsetBy: 2)...]
        }
        return "\(lead)\(name)(\(labels))"
    }

    private static func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    // "(name in _5A3F...)" is how a private declaration demangles, and it reads as the bare name.
    private static func unprivate(_ text: String) -> String {
        var out = ""
        var rest = text[...]
        while let mark = rest.range(of: " in _") {
            let before = rest[..<mark.lowerBound]
            if let open = before.lastIndex(of: "("), before.index(after: open) < mark.lowerBound, before[before.index(after: open)...].allSatisfy(word),
               let close = rest[mark.upperBound...].firstIndex(of: ")"), mark.upperBound < close, rest[mark.upperBound..<close].allSatisfy(\.isHexDigit) {
                out += rest[..<open] + rest[rest.index(after: open)..<mark.lowerBound]
                rest = rest[rest.index(after: close)...]
            } else {
                out += rest[..<mark.upperBound]
                rest = rest[mark.upperBound...]
            }
        }
        return out + rest
    }

    // The end of a leading "closure #N " or "implicit closure #N ", where its signature starts.
    private static func closure(_ text: Substring) -> Substring.Index? {
        let body = text.hasPrefix("implicit ") ? text.dropFirst(9) : text
        guard body.hasPrefix("closure #") else { return nil }
        let digits = body.dropFirst(9).prefix(while: \.isNumber)
        guard !digits.isEmpty, body[digits.endIndex...].first == " " else { return nil }
        return body.index(after: digits.endIndex)
    }

    // What may follow a parameter list: async, throws with an optional type, rethrows, then a return type.
    private static func effects(_ text: Substring) -> Bool {
        var tail = text
        if tail.hasPrefix(" async") { tail = tail.dropFirst(6) }
        if tail.hasPrefix(" throws") {
            tail = tail.dropFirst(7)
            if tail.first == "(" {
                guard let end = closing(tail, from: tail.startIndex) else { return false }
                tail = tail[tail.index(after: end)...]
            }
        } else if tail.hasPrefix(" rethrows") {
            tail = tail.dropFirst(9)
        }
        return tail.isEmpty || (tail.hasPrefix(" -> ") && tail.count > 4)
    }

    // The first needle outside brackets, reading "->" as an arrow rather than a closing bracket.
    private static func find(_ text: Substring, _ needles: [String]) -> Substring.Index? {
        var depth = 0
        var at = text.startIndex
        while at < text.endIndex {
            if depth == 0, needles.contains(where: { $0.first == text[at] && text[at...].hasPrefix($0) }) { return at }
            if text[at] == "-", text[at...].hasPrefix("->") {
                at = text.index(at, offsetBy: 2)
                continue
            }
            if "([<".contains(text[at]) { depth += 1 } else if ")]>".contains(text[at]) { depth -= 1 }
            if depth < 0 { return nil }
            at = text.index(after: at)
        }
        return nil
    }

    private static func closing(_ text: Substring, from open: Substring.Index) -> Substring.Index? {
        var depth = 0
        var at = open
        while at < text.endIndex {
            if text[at] == "-", text[at...].hasPrefix("->") {
                at = text.index(at, offsetBy: 2)
                continue
            }
            if "([<".contains(text[at]) { depth += 1 } else if ")]>".contains(text[at]) {
                depth -= 1
                if depth == 0 { return at }
            }
            at = text.index(after: at)
        }
        return nil
    }
}
