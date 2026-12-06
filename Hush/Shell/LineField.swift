import AppKit
import HushCore

// A pasted block of lines draws as several lines in a one-line field, so the field joins them before its delegate hears of the change.
final class LineField: NSTextField {
    override func textDidChange(_ notification: Notification) {
        let text = stringValue
        let joined = OneLine.join(text)
        if joined != text {
            let caret = currentEditor().map { OneLine.caret($0.selectedRange.location, in: text) }
            stringValue = joined
            if let caret { currentEditor()?.selectedRange = NSRange(location: caret, length: 0) }
        }
        super.textDidChange(notification)
    }
}
