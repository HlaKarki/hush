import AppKit
import HushCore

// Delete Browsing Data's choices: how far back, which kinds go, and the Spaces whose profile loses them.
@MainActor
final class DeleteDataForm: NSView {
    let range = MenuButton()
    let history = NSSwitch()
    let cookies = NSSwitch()
    let cache = NSSwitch()
    let line = NSTextField(labelWithString: "")
    private(set) var pick = DataDelete()
    var onChange: (() -> Void)?

    init(spaces: [String]) {
        super.init(frame: .zero)
        range.setAccessibilityLabel("Time Range")
        for each in DataDelete.Range.allCases {
            range.items.addItem(ClosureItem(each.title) { [weak self] in
                self?.pick.range = each
                self?.changed()
            })
        }
        let top = row("Time Range", range)
        let rows = [top] + [("Browsing History", history), ("Cookies and Site Data", cookies), ("Cached Files", cache)].map { title, toggle in
            toggle.controlSize = .small
            toggle.target = self
            toggle.action = #selector(flipped(_:))
            toggle.setAccessibilityLabel(title)
            return row(title, toggle)
        }
        line.font = .systemFont(ofSize: 12)
        line.textColor = .secondaryLabelColor
        line.lineBreakMode = .byTruncatingTail
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.stringValue = DataDelete.scope(spaces)
        line.toolTip = line.stringValue
        let stack = NSStackView(views: rows + [line])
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
            line.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            range.heightAnchor.constraint(equalToConstant: 24),
        ] + rows.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        show()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func row(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        return NSStackView(views: [label, NSView(), control])
    }

    @objc private func flipped(_ sender: NSSwitch) {
        pick.history = history.state == .on
        pick.cookies = cookies.state == .on
        pick.cache = cache.state == .on
        changed()
    }

    private func changed() {
        show()
        onChange?()
    }

    private func show() {
        range.title = pick.range.title
        history.state = pick.history ? .on : .off
        cookies.state = pick.cookies ? .on : .off
        cache.state = pick.cache ? .on : .off
        needsLayout = true
    }
}
