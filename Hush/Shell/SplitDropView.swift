import AppKit

// Where a tab dragged out of the sidebar would land in Split View: the half of the pane under the pointer.
@MainActor
final class SplitDropView: NSView {
    private(set) var target: String?
    private(set) var after = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 2
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ frame: NSRect, target: String, after: Bool) {
        self.frame = frame.insetBy(dx: 6, dy: 6)
        self.target = target
        self.after = after
        isHidden = false
        needsDisplay = true
    }

    func hide() {
        isHidden = true
        target = nil
    }
}
