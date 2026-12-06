import AppKit

// The engine files a page it shows under the browser of the window the page sits in, so each Space's browser gets a window that never shows.
final class HomeWindow: NSWindow {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
    }

    // The engine calls the browser whose window is key the one the user uses, so this window reads as key while its Space shows in the key main window.
    var isFront = false {
        didSet {
            guard isFront != oldValue else { return }
            let center = NotificationCenter.default
            if isFront {
                center.post(name: NSWindow.didBecomeMainNotification, object: self)
                center.post(name: NSWindow.didBecomeKeyNotification, object: self)
            } else {
                center.post(name: NSWindow.didResignKeyNotification, object: self)
                center.post(name: NSWindow.didResignMainNotification, object: self)
            }
        }
    }

    override var isKeyWindow: Bool { isFront }
    override var isMainWindow: Bool { isFront }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // The engine orders a browser's window front when one of its pages opens a popup.
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    override func orderFrontRegardless() {}
    override func makeKeyAndOrderFront(_ sender: Any?) {}
}
