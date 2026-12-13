import AppKit

// Arc's Developer Mode bar: the shown page's whole URL and one-click DevTools panels, in the Space's color above the card.
@MainActor
final class DevBar: NSView {
    static let height: CGFloat = 28
    let inspect = DevBar.button("cursorarrow.rays", "Inspect Element", MenuCommands.tip("Inspect Element", #selector(AppController.inspectElements(_:))), #selector(AppController.devBarInspect(_:)))
    let console = DevBar.button("terminal", "Console", MenuCommands.tip("Console", #selector(AppController.showConsole(_:))), #selector(AppController.devBarConsole(_:)))
    let network = DevBar.button("network", "Network", MenuCommands.tip("Network", #selector(AppController.showNetwork(_:))), #selector(AppController.devBarNetwork(_:)))
    let capture = DevBar.button("camera.viewfinder", "Capture", MenuCommands.tip("Capture", #selector(AppController.capturePage(_:))), #selector(AppController.capturePage(_:)))
    let screen = DevBar.button("iphone", "Screen Size", MenuCommands.tip("Screen Size", #selector(AppController.toggleScreenSize(_:))), #selector(AppController.toggleScreenSize(_:)))
    let off = DevBar.button("xmark", "Turn Off Developer Mode", "Turn Off Developer Mode", #selector(AppController.toggleDevMode(_:)))
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right",
                                              accessibilityDescription: "Developer Mode")!)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [inspect, console, network, capture, screen, off])
        buttons.spacing = 2
        for view in [icon, label, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -8),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The bar sits where the window's top edge was, so a drag on it still moves the window.
    override var mouseDownCanMoveWindow: Bool { true }

    func show(_ url: URL, site: String) {
        label.stringValue = url.absoluteString
        label.toolTip = url.absoluteString
        off.toolTip = "Turn Off Developer Mode for \(site)"
    }

    private static func button(_ symbol: String, _ label: String, _ tip: String, _ action: Selector) -> FirstClickButton {
        let button = FirstClickButton.icon(symbol, label, tip: tip, action: action)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }
}
