import AppKit
import WebKit

struct ExtensionAction: Equatable {
    let id: String
    let name: String
    let tooltip: String
    let icon: NSImage?
    let enabled: Bool
    let pinned: Int?
    let badge: String?
}

// An extension's popup page in a view the shell places, since WebKit's own popover would show on a screen.
@MainActor
final class ExtensionPopup {
    let id: String
    private(set) var size: NSSize
    var onResize: (() -> Void)?
    var onClosedItself: (() -> Void)?
    private let action: WKWebExtension.Action
    private let view: WKWebView
    private let box: PopupBox
    private var watch: PopupCloseWatch?
    private var open = true

    init(id: String, action: WKWebExtension.Action, view: WKWebView) {
        self.id = id
        self.action = action
        self.view = view
        size = PopupBox.measure(view) ?? NSSize(width: 25, height: 25)
        box = PopupBox(view)
        box.onSize = { [weak self] in self?.resized($0) }
        box.onLost = { [weak self] in self?.closedItself() }
        let made = PopupCloseWatch(inner: view.uiDelegate) { [weak self] in self?.closedItself() }
        watch = made
        view.uiDelegate = made
    }

    var hostView: NSView { box }
    var url: String? { view.url?.absoluteString }
    var title: String { view.title ?? "" }

    func snapshot() async -> CGImage? {
        guard open else { return nil }
        let image: NSImage? = await withCheckedContinuation { done in
            view.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
        }
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(box.backed)
    }

    // Playwright never lists a popup's page, so a test reads and presses its controls through this.
    func evaluate(asyncBody body: String) async throws -> String? {
        guard open else { throw PageError("the popup is closed") }
        return try await Race.first(within: 10, else: { Result<String?, Error>.failure(PageError("the popup gave no answer within 10 s")) }, { finish in
            view.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value): finish(.success(value as? String))
                case .failure(let error):
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    finish(.failure(PageError(message)))
                }
            }
        }).get()
    }

    func discard() { close() }

    func close() {
        guard open else { return }
        open = false
        box.onLost = nil
        action.closePopup()
        box.removeFromSuperview()
    }

    private func resized(_ new: NSSize) {
        guard open, new != size else { return }
        size = new
        onResize?()
    }

    private func closedItself() {
        guard open else { return }
        open = false
        box.onLost = nil
        onClosedItself?()
    }
}

// WebKit sizes a popup's view to its page through Auto Layout, so the box pins the view's corner and reads the size each layout gives it.
@MainActor
private final class PopupBox: NSView {
    var onSize: ((NSSize) -> Void)?
    var onLost: (() -> Void)?
    private weak var page: WKWebView?

    init(_ page: WKWebView) {
        self.page = page
        super.init(frame: .zero)
        wantsLayer = true
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = false
        addSubview(page)
        NSLayoutConstraint.activate([page.topAnchor.constraint(equalTo: topAnchor), page.leadingAnchor.constraint(equalTo: leadingAnchor)])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }

    // A popup's page is see-through until it paints a background, so its picture gets the color the box shows behind it.
    func backed(_ picture: CGImage) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return picture }
        var fill = CGColor.white
        effectiveAppearance.performAsCurrentDrawingAppearance { fill = NSColor.textBackgroundColor.cgColor }
        let whole = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        ctx.setFillColor(fill)
        ctx.fill(whole)
        ctx.draw(picture, in: whole)
        return ctx.makeImage() ?? picture
    }

    static func measure(_ page: WKWebView) -> NSSize? {
        for size in [page.intrinsicContentSize, page.fittingSize, page.frame.size] where size.width >= 1 && size.height >= 1 {
            return size
        }
        return nil
    }

    override func layout() {
        super.layout()
        guard let page, let size = Self.measure(page) else { return }
        // The shell resizes this box from the answer, so the answer waits for the layout pass to end.
        DispatchQueue.main.async { [weak self] in self?.onSize?(size) }
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard subview === page, let lost = onLost else { return }
        DispatchQueue.main.async { lost() }
    }
}

// WebKit's own delegate closes a popup whose page calls window.close() and tells nobody, so this one stands in front of it.
@MainActor
private final class PopupCloseWatch: NSObject, WKUIDelegate {
    private let inner: NSObject?
    private let closed: () -> Void

    init(inner: (any WKUIDelegate)?, closed: @escaping () -> Void) {
        self.inner = inner as? NSObject
        self.closed = closed
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || inner?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { inner }

    func webViewDidClose(_ webView: WKWebView) {
        let own = #selector(WKUIDelegate.webViewDidClose(_:))
        if let inner, inner.responds(to: own) { inner.perform(own, with: webView) }
        closed()
    }
}

@MainActor
enum ExtensionIcon {
    private static let side: CGFloat = 18
    // WebKit's action keeps no badge color, so every badge takes the colors Chrome draws for a badge with no color set.
    private static let badgeFill = NSColor(name: nil) { dark($0) ? srgb(0x28, 0x28, 0x28) : srgb(0xF2, 0xF2, 0xF2) }
    private static let badgeText = NSColor(name: nil) { dark($0) ? .white : srgb(0x20, 0x21, 0x24) }

    nonisolated private static func dark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    nonisolated private static func srgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    // An extension with no icon gets a tile with its first letter, and a badge is drawn into the picture itself.
    static func draw(_ action: WKWebExtension.Action?, name: String) -> NSImage {
        let own = action?.icon(for: NSSize(width: side, height: side))
        let badge = action?.badgeText ?? ""
        if let own, badge.isEmpty { return own }
        let letter = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { frame in
            // AppKit can run the handler inside the toolbar's own drawing, so the cut clears a layer of its own and never the bar behind it.
            let layer = NSGraphicsContext.current?.cgContext
            layer?.beginTransparencyLayer(auxiliaryInfo: nil)
            defer { layer?.endTransparencyLayer() }
            if let own {
                own.draw(in: frame)
            } else {
                NSColor.secondaryLabelColor.setFill()
                NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
                put(letter, in: frame.insetBy(dx: 1, dy: 1), size: 11, color: .textBackgroundColor)
            }
            guard !badge.isEmpty else { return true }
            let text = String(badge.prefix(4))
            let width = min(frame.width - 2, max(8, ceil(styled(text, size: 5, color: .white, weight: .bold).size().width) + 3))
            let pill = NSRect(x: frame.maxX - 1 - width, y: frame.minY + 1, width: width, height: 8)
            // Chromium cuts a half point gap out of the icon around its badge, so the icon's edge never runs into the pill.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: pill.insetBy(dx: -0.5, dy: -0.5), xRadius: 2.5, yRadius: 2.5).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            badgeFill.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 2, yRadius: 2).fill()
            put(text, in: pill, size: 5, color: badgeText, weight: .bold)
            return true
        }
    }

    private static func styled(_ text: String, size: CGFloat, color: NSColor, weight: NSFont.Weight) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    private static func put(_ text: String, in rect: NSRect, size: CGFloat, color: NSColor, weight: NSFont.Weight = .semibold) {
        let drawn = styled(text, size: size, color: color, weight: weight)
        let fit = drawn.size()
        drawn.draw(at: NSPoint(x: rect.midX - fit.width / 2, y: rect.midY - fit.height / 2))
    }
}
