import AppKit

// The drawer at the right of the page card where the user writes a site's Boost. Its CSS restyles the site while the user types,
// and its JavaScript runs in each page of the site when the page loads.
@MainActor
final class BoostDrawer: RaisedCard, NSTextViewDelegate {
    static let width: CGFloat = 340
    static let cssHint = "CSS for every tab of the site, like\nbody { font-size: 18px }"
    static let jsHint = "JavaScript for the site's pages, like\ndocument.querySelector(\"video\")?.pause()"
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let toggle = NSSwitch()
    let done = DialogButton(title: "Done", role: .primary, compact: true)
    let mode = NSSegmentedControl(labels: ["CSS", "JavaScript"], trackingMode: .selectOne, target: nil, action: nil)
    let note = NSTextField(wrappingLabelWithString: "Runs when a page of the site loads, so reload to try a change.")
    let cssEditor: NSTextView
    let jsEditor: NSTextView
    let placeholder = Hint(labelWithString: BoostDrawer.cssHint)
    private let cssScroll: NSScrollView
    private let jsScroll: NSScrollView
    // Each editor keeps its own undo, so Cmd+Z in the script never takes back a CSS edit.
    private let cssUndo = UndoManager()
    private let jsUndo = UndoManager()
    var onChange: ((String, String, Bool) -> Void)?
    var onDone: (() -> Void)?

    var scripting: Bool { mode.selectedSegment == 1 }
    var editor: NSTextView { scripting ? jsEditor : cssEditor }

    init() {
        cssScroll = NSTextView.scrollableTextView()
        cssEditor = cssScroll.documentView as! NSTextView
        jsScroll = NSTextView.scrollableTextView()
        jsEditor = jsScroll.documentView as! NSTextView
        super.init(radius: 12)
        isHidden = true
        icon.image = NSImage(systemSymbolName: "paintbrush.pointed", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(switched)
        toggle.toolTip = "Turn the Boost off without losing it"
        // No key presses it, so Return stays a new line in the editor.
        done.onClick = { [weak self] in self?.onDone?() }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [icon, title, spacer, toggle, done])
        header.spacing = 8
        mode.controlSize = .small
        mode.segmentDistribution = .fillEqually
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(picked)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.isHidden = true
        for (scroll, editor) in [(cssScroll, cssEditor), (jsScroll, jsEditor)] {
            editor.delegate = self
            editor.isRichText = false
            editor.importsGraphics = false
            editor.allowsUndo = true
            editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            editor.textContainerInset = NSSize(width: 4, height: 6)
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isGrammarCheckingEnabled = false
            scroll.borderType = .noBorder
            scroll.drawsBackground = false
            editor.drawsBackground = false
        }
        jsScroll.isHidden = true
        let box = NSView()
        for view in [cssScroll, jsScroll] as [NSView] + [placeholder] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        let stack = NSStackView(views: [header, mode, note, box])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        placeholder.font = cssEditor.font
        placeholder.textColor = .tertiaryLabelColor
        let inset = cssEditor.textContainerInset
        var pins: [NSLayoutConstraint] = [
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -22),
            mode.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -22),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -22),
            box.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -22),
            placeholder.topAnchor.constraint(equalTo: box.topAnchor, constant: inset.height),
            placeholder.leadingAnchor.constraint(equalTo: box.leadingAnchor,
                                                 constant: inset.width + (cssEditor.textContainer?.lineFragmentPadding ?? 0)),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor),
        ]
        for scroll in [cssScroll, jsScroll] {
            pins += [scroll.topAnchor.constraint(equalTo: box.topAnchor),
                     scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
                     scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                     scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor)]
        }
        NSLayoutConstraint.activate(pins)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(site: String, css: String, js: String, on: Bool) {
        title.stringValue = "Boost \(site)"
        title.toolTip = "CSS and JavaScript for every tab of \(site)"
        cssEditor.string = css
        jsEditor.string = js
        cssUndo.removeAllActions()
        jsUndo.removeAllActions()
        toggle.state = on ? .on : .off
        mode.selectedSegment = 0
        showMode()
        isHidden = false
    }

    func stop() {
        isHidden = true
        onChange = nil
        onDone = nil
    }

    func has(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view.isDescendant(of: self)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { view === jsEditor ? jsUndo : cssUndo }

    func textDidChange(_ notification: Notification) {
        placeholder.isHidden = !editor.string.isEmpty
        changed()
    }

    // NSTextView answers Escape with its completion list, a real panel, so Escape closes the drawer instead.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            onDone?()
            return true
        }
        return selector == #selector(NSTextView.complete(_:))
    }

    @objc private func switched() { changed() }

    @objc private func picked() {
        showMode()
        window?.makeFirstResponder(editor)
    }

    private func showMode() {
        cssScroll.isHidden = scripting
        jsScroll.isHidden = !scripting
        note.isHidden = !scripting
        placeholder.stringValue = scripting ? Self.jsHint : Self.cssHint
        placeholder.isHidden = !editor.string.isEmpty
    }

    private func changed() { onChange?(cssEditor.string, jsEditor.string, toggle.state == .on) }

    override func mouseDown(with event: NSEvent) {}

    // The hint sits over the editor, so clicks fall through to it.
    final class Hint: NSTextField {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
