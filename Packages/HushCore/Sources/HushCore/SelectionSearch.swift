import CoreFoundation
import Foundation

// WebKit's own selection item opens Safari, so the page menu shows Chromium's item in its words and cut, opened by the command bar's rule.
public enum SelectionSearch {
    static let length = 50
    // AutocompleteInput::kInvalidChars, autocomplete_input.cc 39-42.
    private static let invalid: Set<Unicode.Scalar> = ["\n", "\r", "\t", "\u{2028}", "\u{2029}"]

    // A selection that reads as an address goes there, except the link the menu is for, which has its own items.
    public static func item(_ selection: String, link: URL? = nil) -> (title: String, url: URL)? {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = String(String.UnicodeScalarView(trimmed.unicodeScalars.map { invalid.contains($0) ? " " : $0 }))
        guard let parsed = AddressInput.parse(query) else { return nil }
        if parsed.search { return ("Search \(AddressInput.engine.name) for “\(truncated(query))”", parsed.url) }
        guard ["http", "https"].contains(parsed.url.scheme?.lowercased() ?? ""), parsed.url != link else { return nil }
        return ("Go to \(truncated(query))", parsed.url)
    }

    static func truncated(_ text: String) -> String {
        let units = Array(text.utf16)
        guard units.count > length else { return text }
        var index = length - 1
        if let boundary = wordBoundary(text, before: length), boundary > 0 { index = boundary }
        var end = index
        while end > 0 {
            if let scalar = Unicode.Scalar(UInt32(units[end - 1])), skips(scalar) {
                end -= 1
                continue
            }
            return cut(units, at: end) + "…"
        }
        return index == length - 1 ? "…" : cut(units, at: length - 1) + "…"
    }

    // CFStringTokenizer's word boundary unit runs ICU's word iterator, as Chromium's cut does.
    private static func wordBoundary(_ text: String, before offset: Int) -> Int? {
        let string = text as CFString
        let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: CFStringGetLength(string)),
                                                kCFStringTokenizerUnitWordBoundary, nil)
        var best: Int?
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            for boundary in [range.location, range.location + range.length] where boundary < offset { best = max(best ?? 0, boundary) }
        }
        return best
    }

    // u_isspace, U_CONTROL_CHAR and U_NON_SPACING_MARK on one UTF-16 unit, where a lone surrogate is none of them.
    private static func skips(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || [.control, .nonspacingMark].contains(scalar.properties.generalCategory)
    }

    // A cut can land inside a surrogate pair, so it steps back to keep the string whole.
    private static func cut(_ units: [UInt16], at index: Int) -> String {
        var end = index
        if end < units.count, end > 0, UTF16.isTrailSurrogate(units[end]) { end -= 1 }
        return String(decoding: units[..<end], as: UTF16.self)
    }
}
