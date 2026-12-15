import AppKit
import HushCore

@MainActor
final class WhatsNewCard: RaisedCard {
    private let title = NSTextField(labelWithString: "What's new in Hush")
    private let more = NSTextField(labelWithString: "")
    private var lines: [NSTextField] = []
    let seeAll = DialogButton(title: "See All", role: .primary, compact: true)
    let close = FirstClickButton.icon("xmark", "Close", tip: "Close", point: 9, weight: .semibold, measured: false)
    var onSeeAll: (() -> Void)?
    var onClose: (() -> Void)?
    private(set) var headlines: [String] = []
    private(set) var rest = 0
    private static let pad: CGFloat = 12
    private static let gap: CGFloat = 3

    init() {
        super.init(radius: 10)
        isHidden = true
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        more.font = .systemFont(ofSize: 12)
        more.textColor = .tertiaryLabelColor
        seeAll.onClick = { [weak self] in self?.onSeeAll?() }
        close.target = self
        close.action = #selector(closed)
        for view in [title, more, seeAll, close] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    @objc private func closed() { onClose?() }

    func fill(_ result: WhatsNew.Result) {
        headlines = result.headlines
        rest = result.more
        for line in lines { line.removeFromSuperview() }
        lines = result.headlines.map { text in
            let label = NSTextField(wrappingLabelWithString: text)
            label.isSelectable = false
            label.font = .systemFont(ofSize: 12)
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
            label.textColor = .secondaryLabelColor
            addSubview(label)
            return label
        }
        more.stringValue = result.more > 0 ? "and \(result.more) more" : ""
        more.isHidden = result.more == 0
        more.sizeToFit()
    }

    func fit(width: CGFloat) -> CGFloat {
        let inner = width - 2 * Self.pad
        title.sizeToFit()
        title.frame = NSRect(x: Self.pad, y: 10, width: inner - 24, height: title.frame.height)
        close.frame = NSRect(x: width - Self.pad - 16, y: 7, width: 20, height: 20)
        var y = title.frame.maxY + 6
        for line in lines {
            let fits = line.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude)).height ?? 0
            let height = ceil(min(fits, 2 * (line.font?.boundingRectForFont.height ?? 15)))
            line.frame = NSRect(x: Self.pad, y: y, width: inner, height: height)
            y += height + Self.gap
        }
        if !more.isHidden {
            more.frame = NSRect(x: Self.pad, y: y, width: inner, height: ceil(more.frame.height))
            y = more.frame.maxY + Self.gap
        }
        let button = seeAll.intrinsicContentSize
        seeAll.frame = NSRect(x: Self.pad - 6, y: y + 4, width: button.width, height: button.height)
        return seeAll.frame.maxY + 8
    }

    override func mouseDown(with event: NSEvent) {}
}
