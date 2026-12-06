import AppKit
import HushCore

// New Space's choices under the name: the Space whose profile it shares, or a new profile, and whether it starts with that Space's pinned tabs.
@MainActor
final class NewSpaceForm: NSView {
    struct Source {
        let id: String
        let name: String
        // The other Spaces already on this Space's profile.
        let sharing: [String]
    }

    let source = MenuButton()
    let pinned = NSSwitch()
    let pinnedLabel = NSTextField(labelWithString: "")
    let line = NSTextField(labelWithString: "")
    private let sources: [Source]
    // nil starts the Space on a new profile.
    private(set) var from: String?
    var copiesPinned: Bool { from != nil && pinned.state == .on }

    init(sources: [Source], from: String?) {
        self.sources = sources
        super.init(frame: .zero)
        let title = NSTextField(labelWithString: "Start From")
        title.font = .systemFont(ofSize: 13)
        pinnedLabel.font = .systemFont(ofSize: 13)
        pinnedLabel.lineBreakMode = .byTruncatingTail
        pinnedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pinned.controlSize = .small
        line.font = .systemFont(ofSize: 12)
        line.textColor = .secondaryLabelColor
        line.lineBreakMode = .byTruncatingTail
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        source.setAccessibilityLabel("Start From")
        source.items.addItem(ClosureItem("New Profile") { [weak self] in self?.pick(nil) })
        source.items.addItem(.separator())
        for each in sources {
            source.items.addItem(ClosureItem(each.name) { [weak self] in self?.pick(each.id) })
        }
        let top = NSStackView(views: [title, NSView(), source])
        let middle = NSStackView(views: [pinnedLabel, NSView(), pinned])
        let stack = NSStackView(views: [top, middle, line])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor),
            middle.widthAnchor.constraint(equalTo: stack.widthAnchor),
            line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            source.heightAnchor.constraint(equalToConstant: 24),
        ])
        pick(sources.contains { $0.id == from } ? from : nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The switch only means something with a Space to copy from, so it stays in place, off and dim, for a new profile.
    private func pick(_ id: String?) {
        from = id
        let picked = sources.first { $0.id == id }
        source.title = picked?.name ?? "New Profile"
        pinned.isEnabled = picked != nil
        // AppKit draws an off switch the same whether it's enabled or not, so the form dims it.
        pinned.alphaValue = picked == nil ? 0.5 : 1
        if picked == nil { pinned.state = .off }
        pinnedLabel.stringValue = picked.map { "Copy \($0.name)'s Pinned Tabs" } ?? "Copy Pinned Tabs"
        pinnedLabel.textColor = picked == nil ? .tertiaryLabelColor : .labelColor
        line.stringValue = picked.map { picked in
            let all = [picked.name] + picked.sharing
            return "Shares sign-ins, history and extensions with \(Prose.and(all))."
        } ?? "Starts with no sign-ins, history or extensions."
        needsLayout = true
    }
}
