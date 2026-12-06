import Foundation

public enum AnswerBlock: Hashable, Sendable {
    case heading(level: Int, text: String)
    case item(marker: String, depth: Int, text: String)
    case code(String, language: String?)
    case quote(String)
    case rule
    case paragraph(String)
    case table(header: [String], rows: [[String]])
}

// AttributedString parses block Markdown into intents that NSAttributedString drops, so the card reads Claude's block
// marks here and leaves only the inline marks to AttributedString.
public enum AnswerMarkdown {
    public static func blocks(_ markdown: String) -> [AnswerBlock] {
        var reader = Reader()
        for line in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) { reader.read(String(line)) }
        return reader.end()
    }

    // AppKit's table layout splits a table's width evenly, so the card sets each column's width from this.
    public static func columnWidths(natural: [Double], available: Double) -> [Double] {
        guard natural.reduce(0, +) > available else { return natural }
        var kept = [Double?](repeating: nil, count: natural.count)
        while true {
            let open = natural.indices.filter { kept[$0] == nil }
            let share = (available - kept.compactMap { $0 }.reduce(0, +)) / Double(open.count)
            let narrow = open.filter { natural[$0] <= share }
            if narrow.isEmpty { return natural.indices.map { kept[$0] ?? share } }
            for index in narrow { kept[index] = natural[index] }
        }
    }

    public static func words(_ inline: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: inline, options: options)).map { String($0.characters) } ?? inline
    }

    private enum Open {
        case paragraph([String])
        case quote([String])
        case item(marker: String, depth: Int, lines: [String])
        case table(header: [String], rows: [[String]])
    }

    private struct Fence {
        let mark: String
        let indent: Int
        let language: String?
        var lines: [String] = []
    }

    private struct Reader {
        var blocks: [AnswerBlock] = []
        var open: Open?
        var fence: Fence?
        var indents: [Int] = []
        var blank = false

        mutating func read(_ line: String) {
            let indent = Self.indent(line)
            let body = line.drop { $0 == " " || $0 == "\t" }.trimmingCharacters(in: .whitespaces)
            if var code = fence {
                if body.hasPrefix(code.mark), body.allSatisfy({ $0 == code.mark.first }) {
                    blocks.append(.code(code.lines.joined(separator: "\n"), language: code.language))
                    fence = nil
                } else {
                    code.lines.append(Self.dropIndent(line, upTo: code.indent))
                    fence = code
                }
                return
            }
            guard !body.isEmpty else {
                if case .item? = open {} else { finish() }
                blank = true
                return
            }
            defer { blank = false }
            if case .table(let header, let rows)? = open {
                guard !body.contains("|") else {
                    let cells = Self.cells(body)
                    let row = Array(cells.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - cells.count))
                    open = .table(header: header, rows: rows + [row])
                    return
                }
                finish()
            }
            if case .paragraph(var lines)? = open, let last = lines.last, last.contains("|"), let count = Self.delimiterCount(body),
               Self.cells(last).count == count {
                lines.removeLast()
                open = lines.isEmpty ? nil : .paragraph(lines)
                finish()
                indents = []
                open = .table(header: Self.cells(last), rows: [])
            } else if let mark = Self.fenceMark(body) {
                finish()
                let info = body.dropFirst(mark.count).split(whereSeparator: \.isWhitespace).first
                fence = Fence(mark: mark, indent: indent, language: info.map(String.init))
            } else if let heading = Self.heading(body) {
                finish()
                indents = []
                blocks.append(heading)
            } else if Self.isRule(body) {
                finish()
                indents = []
                blocks.append(.rule)
            } else if let (marker, text) = Self.item(body) {
                finish()
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                open = .item(marker: marker, depth: indents.count - 1, lines: [text])
            } else if body.hasPrefix(">") {
                let text = String(body.dropFirst().drop { $0 == " " })
                if case .quote(let lines) = open, !blank {
                    open = .quote(lines + [text])
                } else {
                    finish()
                    indents = []
                    open = .quote([text])
                }
            } else {
                switch open {
                case .item(let marker, let depth, let lines) where !blank || indent > 0:
                    open = .item(marker: marker, depth: depth, lines: lines + [body])
                case .paragraph(let lines) where !blank:
                    open = .paragraph(lines + [body])
                case .quote(let lines) where !blank:
                    open = .quote(lines + [body])
                default:
                    finish()
                    indents = []
                    open = .paragraph([body])
                }
            }
        }

        mutating func end() -> [AnswerBlock] {
            if let code = fence { blocks.append(.code(code.lines.joined(separator: "\n"), language: code.language)) }
            fence = nil
            finish()
            return blocks
        }

        mutating func finish() {
            switch open {
            case .paragraph(let lines): blocks.append(.paragraph(lines.joined(separator: "\n")))
            case .quote(let lines): blocks.append(.quote(lines.joined(separator: "\n")))
            case .item(let marker, let depth, let lines): blocks.append(.item(marker: marker, depth: depth, text: lines.joined(separator: "\n")))
            case .table(let header, let rows): blocks.append(.table(header: header, rows: rows))
            case nil: break
            }
            open = nil
        }

        static func indent(_ line: String) -> Int {
            var width = 0
            for char in line {
                if char == " " { width += 1 } else if char == "\t" { width += 4 } else { break }
            }
            return width
        }

        static func dropIndent(_ line: String, upTo width: Int) -> String {
            var dropped = 0
            return String(line.drop { char in
                guard char == " ", dropped < width else { return false }
                dropped += 1
                return true
            })
        }

        // An escaped pipe stays in its cell, so the inline pass shows it as a pipe.
        static func cells(_ line: String) -> [String] {
            var text = Substring(line.trimmingCharacters(in: .whitespaces))
            if text.hasPrefix("|") { text = text.dropFirst() }
            if text.hasSuffix("|"), !text.hasSuffix("\\|") { text = text.dropLast() }
            var cells: [String] = []
            var cell = ""
            var escaped = false
            for char in text {
                if char == "|", !escaped {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    cell = ""
                } else {
                    cell.append(char)
                }
                escaped = char == "\\" && !escaped
            }
            cells.append(cell.trimmingCharacters(in: .whitespaces))
            return cells
        }

        static func delimiterCount(_ body: String) -> Int? {
            guard body.contains("|") else { return nil }
            let cells = cells(body)
            let valid = cells.allSatisfy { cell in
                let dashes = cell.drop { $0 == ":" }.reversed().drop { $0 == ":" }
                return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
            }
            return valid ? cells.count : nil
        }

        static func fenceMark(_ body: String) -> String? {
            for mark in ["```", "~~~"] where body.hasPrefix(mark) {
                return String(body.prefix { $0 == mark.first })
            }
            return nil
        }

        static func heading(_ body: String) -> AnswerBlock? {
            let level = body.prefix { $0 == "#" }.count
            guard (1...6).contains(level) else { return nil }
            let rest = body.dropFirst(level)
            guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
            var text = rest.trimmingCharacters(in: .whitespaces)
            let closing = text.reversed().prefix { $0 == "#" }.count
            if closing > 0, closing == text.count || text.dropLast(closing).last == " " {
                text = String(text.dropLast(closing)).trimmingCharacters(in: .whitespaces)
            }
            return .heading(level: level, text: text)
        }

        static func isRule(_ body: String) -> Bool {
            let marks = body.filter { $0 != " " && $0 != "\t" }
            guard let first = marks.first, "-*_".contains(first), marks.count >= 3 else { return false }
            return marks.allSatisfy { $0 == first }
        }

        static func item(_ body: String) -> (marker: String, text: String)? {
            if let first = body.first, "-*+".contains(first) {
                let rest = body.dropFirst()
                guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
                return ("•", rest.trimmingCharacters(in: .whitespaces))
            }
            let digits = body.prefix(while: \.isASCIIDigit)
            guard (1...9).contains(digits.count) else { return nil }
            let rest = body.dropFirst(digits.count)
            guard let close = rest.first, close == "." || close == ")" else { return nil }
            let after = rest.dropFirst()
            guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
            return ("\(digits).", after.trimmingCharacters(in: .whitespaces))
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
