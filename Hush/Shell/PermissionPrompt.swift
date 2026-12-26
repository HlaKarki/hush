import AppKit

// What Claude asks the user before it deletes a Space or removes sidebar items.
struct ClaudeAsk: Equatable {
    static let title = "Claude wants to"
    static let deny = "Don't Allow"

    let lines: [(symbol: String, text: String)]
    let button: String
    // The Ask Claude chat that asked, or nil for an ask from outside Hush.
    var run: String?

    static func == (a: ClaudeAsk, b: ClaudeAsk) -> Bool {
        a.button == b.button && a.run == b.run && a.lines.map(\.symbol) == b.lines.map(\.symbol) && a.lines.map(\.text) == b.lines.map(\.text)
    }
}

// Arc's permission prompt: a small panel at the top left of the page card that asks for the shown tab only.
// Claude's own ask is about the user's Spaces, not a page, so it shows over any tab and before a page's ask.
// The chat that asked shows it instead while the user can see that chat, so the controller says when it shows here.
@MainActor
final class PermissionPrompt: RaisedCard, PagePermissionPresenter {
    private struct Waiting {
        weak var page: HushPage?
        let ask: PermissionAsk
        let reply: (PermissionAnswer) -> Void
    }

    private(set) lazy var title = NSTextField(labelWithString: "")
    private(set) lazy var lines = NSStackView()
    private(set) lazy var allow = DialogButton(title: "Allow", role: .primary)
    private(set) lazy var deny = DialogButton(title: "Don't Allow", role: .plain)
    // Shown only for an extension add or remove that can reach every Space.
    private(set) lazy var everywhere = NSSwitch()
    private var everywhereRow: NSStackView!
    // Pages hold the prompt from launch, so only its contents wait for the first ask.
    private(set) var built = false
    private(set) var close: FirstClickButton!
    private var waiting: [ObjectIdentifier: Waiting] = [:]
    private weak var shownPage: HushPage?
    private weak var claudePage: HushPage?
    private var asking: HushPage? { claudePage ?? shownPage }
    private(set) var claudeAsk: ClaudeAsk?
    var onClaudeAnswer: ((Bool) -> Void)?
    // The owner places the prompt, beside the page's last click when a page comes with the call.
    var onPlace: ((HushPage?, CGRect?) -> Void)?
    var onShown: (() -> Void)?
    private var placed: ObjectIdentifier?
    private var switched: ObjectIdentifier?
    private var suppressed = false

    var shown: PermissionAsk? { asking.flatMap { waiting[ObjectIdentifier($0)]?.ask } }
    var asks: [(page: HushPage, ask: PermissionAsk)] { waiting.values.compactMap { w in w.page.map { ($0, w.ask) } } }
    var lineTexts: [String] {
        lines.arrangedSubviews.compactMap { (($0 as? NSStackView)?.arrangedSubviews.last as? NSTextField)?.stringValue }
    }

    init() {
        super.init(radius: 10)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        guard !built else { return }
        built = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 6
        close = FirstClickButton.icon("xmark", "Close", bezel: .accessoryBarAction, target: self, action: #selector(dismiss))
        close.widthAnchor.constraint(equalToConstant: 20).isActive = true
        // No key answers, so a Return typed into the page can't answer for the user.
        allow.onClick = { [weak self] in
            guard let self else { return }
            answer(shown?.everywhere != nil && everywhere.state == .on ? .everywhere : .allow)
        }
        deny.onClick = { [weak self] in self?.denyAsk() }
        let header = NSStackView(views: [title, close])
        header.distribution = .fill
        let buttons = NSStackView(views: [NSView(), deny, allow])
        buttons.spacing = 6
        everywhere.controlSize = .small
        everywhere.setAccessibilityLabel("All Spaces")
        everywhereRow = NSStackView(views: [Self.line("square.grid.2x2", "All Spaces"), NSView(), everywhere])
        let stack = NSStackView(views: [header, lines, everywhereRow, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(14, after: lines)
        stack.setCustomSpacing(14, after: everywhereRow)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
            buttons.widthAnchor.constraint(equalTo: header.widthAnchor),
            everywhereRow.widthAnchor.constraint(equalTo: header.widthAnchor, constant: -4),
        ])
    }

    func show(for page: HushPage?) {
        shownPage = page
        refresh()
    }

    // MARK: PagePermissionPresenter

    func ask(_ ask: PermissionAsk, from page: HushPage, reply: @escaping (PermissionAnswer) -> Void) {
        waiting[ObjectIdentifier(page)] = Waiting(page: page, ask: ask, reply: reply)
        refresh()
    }

    func dropAsk(from page: HushPage) {
        waiting[ObjectIdentifier(page)] = nil
        refresh()
    }

    func show(claude ask: ClaudeAsk?) {
        guard ask != claudeAsk else { return }
        claudeAsk = ask
        refresh()
    }

    // MARK: Answers

    private func denyAsk() { answer(shown.map { $0.popups && $0.remembers } == true ? .always : .deny) }
    @objc private func dismiss() { answer(.dismiss) }

    // The engine closes the ask from inside the reply, so the entry goes first.
    private func answer(_ answer: PermissionAnswer) {
        if claudeAsk != nil {
            onClaudeAnswer?(answer == .allow)
            return
        }
        guard let page = asking, let entry = waiting.removeValue(forKey: ObjectIdentifier(page)) else { return }
        refresh()
        entry.reply(answer)
    }

    // Claude's page covers the tab, so the tab's asks wait until the user goes back. One the user has asks in the tab's place.
    func cover(with page: HushPage?, suppressed on: Bool) {
        guard claudePage !== page || suppressed != on else { return }
        claudePage = page
        suppressed = on
        placed = nil
        refresh()
    }

    private func refresh() {
        waiting = waiting.filter { $0.value.page != nil }
        guard !suppressed else {
            isHidden = true
            switched = nil
            return
        }
        if let claudeAsk { return present(claudeAsk) }
        guard let ask = shown else {
            isHidden = true
            switched = nil
            return
        }
        build()
        title.stringValue = ask.extensionName.map { name in
            switch ask.verb {
            case .add: "Add “\(name)”?"
            case .remove: "Remove “\(name)”?"
            case .grant: "“\(name)” wants to"
            case .update: "Update “\(name)”?"
            }
        } ?? "\(ask.site) wants to"
        title.toolTip = ask.extensionName ?? ask.site
        lines.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if ask.extensionName != nil {
            for message in ask.kinds { lines.addArrangedSubview(Self.line("puzzlepiece.extension", message, wraps: true)) }
            for limit in ask.limits { lines.addArrangedSubview(Self.line("exclamationmark.triangle", limit, wraps: true)) }
        } else if let app = ask.app {
            lines.addArrangedSubview(Self.line("arrow.up.forward.app", "Open \(app)"))
        } else {
            for kind in ask.kinds {
                let (symbol, text) = Self.words[kind] ?? ("lock", "Use \(kind)")
                lines.addArrangedSubview(Self.line(symbol, text))
            }
        }
        // A remove ask has no lines, and the stack only drops a hidden view's spacing.
        lines.isHidden = lines.arrangedSubviews.isEmpty
        everywhereRow.isHidden = ask.everywhere == nil
        // A refresh for another tab's ask must not undo the user's flip, so the switch resets only when the shown ask changes.
        let key = asking.map(ObjectIdentifier.init)
        if key != switched {
            switched = key
            everywhere.state = ask.everywhere == true ? .on : .off
        }
        let plain = ask.app == nil && (ask.extensionName == nil || ask.verb == .grant)
        deny.title = ask.popups && ask.remembers ? "Always Allow" : plain ? "Don't Allow" : "Cancel"
        allow.title = switch (ask.extensionName, ask.verb) {
        case (.some, .add): "Add Extension"
        case (.some, .remove): "Remove"
        case (.some, .update): "Update"
        default: ask.app == nil && !ask.popups ? "Allow" : "Open"
        }
        // Add and Remove answer a button the user just clicked in the page, so only those two follow the click.
        grow(beside: ask.extensionName != nil && ask.verb != .grant ? asking : nil, under: ask.under)
    }

    private func present(_ ask: ClaudeAsk) {
        build()
        everywhereRow.isHidden = true
        switched = nil
        title.stringValue = ClaudeAsk.title
        title.toolTip = nil
        lines.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for line in ask.lines { lines.addArrangedSubview(Self.line(line.symbol, line.text, wraps: true)) }
        lines.isHidden = ask.lines.isEmpty
        deny.title = ClaudeAsk.deny
        allow.title = ask.button
        grow(beside: nil, under: nil)
    }

    // A second ask takes the shown one's place, so only a prompt that was hidden grows in.
    private func grow(beside page: HushPage?, under: CGRect?) {
        let entering = isHidden
        let key = claudeAsk != nil ? ObjectIdentifier(self) : asking.map(ObjectIdentifier.init)
        // A prompt the user is reading stays put, so it moves only when it enters or changes whose ask it shows.
        if entering || key != placed {
            placed = key
            onPlace?(page, under)
        }
        isHidden = false
        onShown?()
        if entering { Motion.enter(self, name: "permission", scale: 0.97, duration: 0.18) }
    }

    // An extension's permission messages run longer than the prompt is wide, so those wrap.
    static func line(_ symbol: String, _ text: String, wraps: Bool = false) -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "lock", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13)
        if wraps { label.preferredMaxLayoutWidth = 240 }
        let row = NSStackView(views: [icon, label])
        row.spacing = 8
        return row
    }

    static let words: [String: (symbol: String, text: String)] = [
        "camera": ("video", "Use your camera"),
        "microphone": ("mic", "Use your microphone"),
        "location": ("location", "Know your location"),
        "notifications": ("bell", "Show notifications"),
        "clipboard": ("doc.on.clipboard", "See text and images you copy"),
        "multiple downloads": ("arrow.down.circle", "Download multiple files"),
        "MIDI": ("pianokeys", "Use your MIDI devices"),
        "sensors": ("gyroscope", "Use your motion sensors"),
        "local fonts": ("textformat", "Use the fonts on this Mac"),
        "window management": ("macwindow.on.rectangle", "Manage windows on your displays"),
        "storage access": ("externaldrive", "Use cookies across sites"),
        "file system access": ("folder", "Edit files on this Mac"),
        "identity provider sign-in": ("person.crop.circle", "Sign you in with another site"),
        "pop-ups": ("macwindow.badge.plus", "Open a pop-up window"),
    ]
}
