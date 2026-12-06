import AppKit

extension NSWindow {
    // Copy and paste only reach the page when the engine's innermost view is first responder.
    @discardableResult
    func focusPage(in host: NSView) -> NSView? {
        guard let target = host.innermostFocusable else { return nil }
        let window = self as? HushWindow
        window?.shellFocuses = true
        defer { window?.shellFocuses = false }
        makeFirstResponder(target)
        return target
    }
}

private extension NSView {
    var innermostFocusable: NSView? {
        for sub in subviews {
            if let found = sub.innermostFocusable { return found }
        }
        return acceptsFirstResponder ? self : nil
    }
}
