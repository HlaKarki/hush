import AppKit
import HushCore

final class HushApplication: NSApplication {
    weak var testKeyWindow: NSWindow?

    override var keyWindow: NSWindow? { testKeyWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { testKeyWindow ?? super.mainWindow }

    private(set) var accessibility = AccessibilityAsk()
    var onAccessibility: ((Bool) -> Void)?

    // AppKit's protocol methods have no setter for an attribute it doesn't define, so this keeps the old one, as Chromium does.
    @available(macOS, deprecated: 10.10)
    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        if let on = accessibility.set(attribute.rawValue, (value as? NSNumber)?.boolValue ?? false) {
            Log.line("page accessibility \(on ? "on" : "off") from \(attribute.rawValue)")
            onAccessibility?(on)
        }
        super.accessibilitySetValue(value, forAttribute: attribute)
    }

    var onAction: ((Selector) -> Void)?

    // A menu item and a button both send through here, whether a key or a click ran them.
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if sender is NSMenuItem || sender is NSButton { onAction?(action) }
        return super.sendAction(action, to: target, from: sender)
    }

    var onFlagsChanged: ((NSEvent) -> Void)?
    // A page hands a key it didn't use back through sendEvent, which drops keys while a test instance is inactive, so the shell looks first.
    var onKeyBack: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        // A key of Claude's that its page didn't use comes back here too, where it would run the user's shortcuts or land in the user's field.
        if event.type == .keyDown, HushPage.sentByAgent(event) { return }
        Tracer.input(event)
        if event.type == .flagsChanged { onFlagsChanged?(event) }
        if event.type == .keyDown, onKeyBack?(event) == true { return }
        super.sendEvent(event)
    }
}
