import AppKit

// Dims a page while its print preview shows over it, centered at the size the preview asks for, and keeps clicks
// and scrolls off the page below, the way Chrome holds a tab under its preview.
@MainActor
final class WebDialogOverlay: NSView {
    static let margin: CGFloat = 24
    private(set) var dialog: PageWebDialog?
    // A preview whose view leaves the window can be dropped without a word, so each preview keeps its box here,
    // hidden while another tab shows.
    private var held: [(dialog: PageWebDialog, box: NSView)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("no coder") }

    func show(_ next: PageWebDialog?) {
        if let next, !held.contains(where: { $0.dialog === next }) { held.append((next, box(for: next))) }
        dialog = next
        for entry in held { entry.box.isHidden = entry.dialog !== next }
        isHidden = next == nil
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // The dialog asks for focus when it changes, and gets it only while the window has none, so a key typed elsewhere stays put.
    func present(_ next: PageWebDialog, over page: NSView, in window: NSWindow) {
        next.onChange = { [weak self, weak next, weak window] in
            guard let self, let next, let window, dialog === next, window.firstResponder === window else { return }
            window.focusPage(in: next.hostView)
        }
        let responder = window.firstResponder
        let free = responder === window || ((responder as? NSView)?.isDescendant(of: page) ?? false)
        show(next)
        if next.asked || free { window.focusPage(in: next.hostView) }
    }

    // AppKit hands focus to the window once the dialog's view leaves it, so the page takes it back.
    func dismiss(_ gone: PageWebDialog, giving page: NSView, in window: NSWindow, onlyIfFocused: Bool) {
        let responder = window.firstResponder
        let hadFocus = responder === window || ((responder as? NSView)?.isDescendant(of: self) ?? false)
        remove(gone)
        if hadFocus || !onlyIfFocused { window.focusPage(in: page) }
    }

    func remove(_ gone: PageWebDialog) {
        guard let index = held.firstIndex(where: { $0.dialog === gone }) else { return }
        held.remove(at: index).box.removeFromSuperview()
        if dialog === gone { show(nil) }
    }

    private func box(for dialog: PageWebDialog) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.masksToBounds = true
        dialog.hostView.translatesAutoresizingMaskIntoConstraints = true
        dialog.hostView.autoresizingMask = [.width, .height]
        box.addSubview(dialog.hostView)
        addSubview(box)
        return box
    }

    override func layout() {
        super.layout()
        let room = bounds.insetBy(dx: Self.margin, dy: Self.margin)
        for (dialog, box) in held {
            let size = NSSize(width: min(dialog.preferredSize.width, room.width), height: min(dialog.preferredSize.height, room.height))
            box.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                               width: size.width, height: size.height).integral
            dialog.hostView.frame = box.bounds
        }
    }

    // A drawn dim fills a backing store as big as the window, about 195 ms a show, so the layer's own color dims.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
