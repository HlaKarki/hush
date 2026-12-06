import AppKit
import HushCore

// A small note at the top center of the page card, like "Copied URL", that fades out on its own, placed as in Dia.
@MainActor
final class Toast: HoverView {
    // What a toast is about, which picks the icon before its words.
    enum Kind {
        case copied, removed, moved, opened, pinned, done, downloaded, note, problem, reads, acts

        var symbol: String {
            switch self {
            case .copied: "doc.on.doc"
            case .removed: "minus.circle"
            case .moved: "arrow.right.circle"
            case .opened: "plus.circle"
            case .pinned: "pin"
            case .done: "checkmark.circle"
            case .downloaded: "arrow.down.circle"
            case .note: "info.circle"
            case .problem: "exclamationmark.triangle"
            case .reads: "eye"
            case .acts: "hand.point.up.left"
            }
        }
    }

    let icon = NSImageView()
    private(set) var symbol = ""
    let label = NSTextField(labelWithString: "")
    let button = DialogButton(title: "", role: .primary, compact: true)
    private let stack = NSStackView()
    private var perform: (() -> Void)?
    var willAct: (() -> Void)?
    // Each show bumps this, so the fade from an older show can't hide a newer one.
    private var shows = 0
    // A pointer exit can push the toast's time out, so a check that wakes before this does nothing.
    private var due = DispatchTime.now()
    // A prompt or the find bar can sit at the top of the page, so the window says how far down a toast of this size starts.
    var top: NSLayoutConstraint?
    var drop: ((NSSize) -> CGFloat)?

    init() {
        super.init(frame: .zero)
        isHidden = true
        RaisedCard.raise(self, radius: 16)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        icon.contentTintColor = .labelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        // A toast that names a tab can outgrow the card, so its words give way and its button stays whole.
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.cornerRadius = 12
        button.onClick = { [weak self] in self?.act() }
        button.isHidden = true
        stack.setViews([icon, label, button], in: .leading)
        stack.spacing = 10
        stack.setCustomSpacing(6, after: icon)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    // The toast sits over the page, so only its button takes a click and the rest goes through to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !button.isHidden, let hit = super.hitTest(point), hit === button || hit.isDescendant(of: button) else { return nil }
        return hit
    }

    override func updateLayer() { RaisedCard.paint(self) }

    // A toast with a button stays longer, so the user has time to reach it.
    func show(_ text: String, _ kind: Kind, action: String? = nil, seconds: TimeInterval? = nil, perform: (() -> Void)? = nil) {
        shows += 1
        let show = shows
        symbol = kind.symbol
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        label.stringValue = text
        button.title = action ?? ""
        button.isHidden = action == nil
        self.perform = action == nil ? nil : perform
        stack.edgeInsets.right = action == nil ? 16 : 4
        let entering = isHidden
        layer?.removeAnimation(forKey: "hush.exit")
        alphaValue = 1
        isHidden = false
        settle(fresh: entering)
        if entering { Motion.enter(self, name: "toast", scale: 0.95, duration: 0.18) }
        due = .now() + (seconds ?? (action == nil ? 1.5 : 6))
        leave(show: show)
    }

    // A held toast skips this check, so hoverChanged arms the next one when the pointer leaves.
    private func leave(show: Int) {
        DispatchQueue.main.asyncAfter(deadline: due) { [weak self] in
            guard let self, self.shows == show, !self.isHidden, self.alphaValue > 0, !self.hovered, DispatchTime.now() >= self.due else { return }
            Motion.exit(self, name: "toast", duration: 0.15) { [weak self] in
                guard let self, self.shows == show else { return }
                self.isHidden = true
            }
        }
    }

    // Sonner gives a toast its time back once the pointer leaves, so Hush waits 1.5 s, or the toast's own time if that is later.
    override func hoverChanged() {
        guard !hovered, !isHidden else { return }
        let later = DispatchTime.now() + 1.5
        guard later > due else { return }
        due = later
        leave(show: shows)
    }

    // A prompt that comes up under a showing toast calls this too, so the toast steps down at once and never back up.
    func settle(fresh: Bool = false) {
        guard !isHidden, let top else { return }
        let place = drop?(NSSize(width: stack.fittingSize.width, height: 32)) ?? ToastPlacement.margin
        top.constant = fresh ? place : max(top.constant, place)
    }

    // card's top left is the origin, and each view in the way counts only while it shows.
    static func top(_ size: NSSize, in card: NSView, under views: [NSView?]) -> CGFloat {
        card.superview?.layoutSubtreeIfNeeded()
        let taken = views.compactMap { view -> CGRect? in
            guard let view, !view.isHidden else { return nil }
            let frame = view.convert(view.bounds, to: card)
            return card.isFlipped ? frame : CGRect(x: frame.minX, y: card.bounds.height - frame.maxY, width: frame.width, height: frame.height)
        }
        let toast = CGSize(width: min(size.width, card.bounds.width - 32), height: size.height)
        return ToastPlacement.top(toast: toast, card: card.bounds.size, taken: taken)
    }

    func hide() {
        shows += 1
        perform = nil
        layer?.removeAllAnimations()
        alphaValue = 0
        isHidden = true
    }

    private func act() {
        guard let run = perform else { return }
        perform = nil
        willAct?()
        run()
    }
}
