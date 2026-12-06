import AppKit

struct SidebarMedia: Equatable {
    let tab: String
    let space: String
    let title: String
    let icon: NSImage?
    let playing: Bool
    let previous: Bool
    let next: Bool
}

enum MediaCommand {
    case show
    case control(MediaControl)
}

// Arc's player above the Space buttons, for the tab that plays out of sight.
@MainActor
final class MediaBarView: HoverView {
    static let height: CGFloat = 40

    var onCommand: ((MediaCommand) -> Void)?
    private(set) var media: SidebarMedia?
    private let icon = NSImageView()
    private let title = FadingLabel(labelWithString: "")
    let previous = FirstClickButton()
    let play = FirstClickButton()
    let next = FirstClickButton()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        isHidden = true
        icon.imageScaling = .scaleProportionallyDown
        title.font = .systemFont(ofSize: 12)
        title.lineBreakMode = .byClipping
        for button in [previous, play, next] {
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.contentTintColor = .labelColor
            button.hoverFill = true
            button.target = self
            button.action = #selector(press(_:))
        }
        Self.set(previous, "backward.fill", "Previous Track")
        Self.set(next, "forward.fill", "Next Track")
        Self.set(play, "pause.fill", "Pause")
        for view in [icon, title, previous, play, next] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    // A click on the bar shows its tab, so the whole bar lights under the pointer the way a tab row does.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.12 : 0.07).cgColor
    }

    func update(_ media: SidebarMedia?) {
        guard media != self.media else { return }
        self.media = media
        isHidden = media == nil
        guard let media else { return }
        icon.image = media.icon ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        icon.contentTintColor = media.icon == nil ? .secondaryLabelColor : nil
        title.stringValue = media.title.isEmpty ? "Untitled" : media.title
        Self.set(play, media.playing ? "pause.fill" : "play.fill", media.playing ? "Pause" : "Play")
        previous.isHidden = !media.previous
        next.isHidden = !media.next
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let size: CGFloat = 26
        var x = bounds.width - 6
        for button in [next, play, previous] where !button.isHidden {
            x -= size
            button.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        }
        icon.frame = NSRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let height = title.intrinsicContentSize.height
        title.frame = NSRect(x: 34, y: (bounds.height - height) / 2, width: max(0, x - 38), height: height)
        toolTip = title.fades ? title.stringValue : nil
    }

    // The label would swallow the click, so everything but the buttons hit-tests as the bar.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        return [previous, play, next].first { !$0.isHidden && $0.frame.contains(local) } ?? self
    }

    // A test window is never key, so AppKit drops the click without this.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { if media != nil { onCommand?(.show) } }

    @objc private func press(_ sender: NSButton) {
        guard let media else { return }
        if sender === previous {
            onCommand?(.control(.previous))
        } else if sender === next {
            onCommand?(.control(.next))
        } else {
            onCommand?(.control(media.playing ? .pause : .play))
        }
    }

    private static func set(_ button: NSButton, _ symbol: String, _ label: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.toolTip = label
    }
}
