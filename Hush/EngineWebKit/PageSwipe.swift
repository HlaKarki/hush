import AppKit
import HushCore
import WebKit

// Chromium's history overlay (history_overlay_controller.mm): a dark half circle with an arrow that slides in from the page's edge with
// the fingers, darkens as it comes, and grows taller once lifting would go. Hush draws this in place of WebKit's sliding page.
@MainActor
final class SwipeArrow: NSView {
    static let radius: CGFloat = 70
    static let height: CGFloat = 140
    static let grown: CGFloat = 10

    let back: Bool
    private(set) var amount: CGFloat = 0
    private(set) var finished = false
    private(set) var shieldAlpha: CGFloat = 0.25

    init(back: Bool) {
        self.back = back
        super.init(frame: NSRect(x: 0, y: 0, width: Self.radius * 2, height: Self.height))
        wantsLayer = true
        let arrow = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 26, weight: .semibold)
        arrow.image = NSImage(systemSymbolName: back ? "arrow.backward" : "arrow.forward", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        arrow.contentTintColor = .white
        // The arrow sits in the half that shows, the right half for back since that one slides in from the left edge.
        arrow.frame = NSRect(x: back ? Self.radius : 0, y: 0, width: Self.radius, height: Self.height).insetBy(dx: 10, dy: 0)
        arrow.autoresizingMask = [.minYMargin, .maxYMargin]
        addSubview(arrow)
    }

    required init?(coder: NSCoder) { nil }

    // A capture's cacheDisplay skips a shape layer's path, so the oval is drawn, which costs little at 140 pt.
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: shieldAlpha).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    func show(_ amount: CGFloat, finished: Bool) {
        guard let parent = superview else { return }
        self.amount = amount
        self.finished = finished
        let height = Self.height + (finished ? Self.grown : 0)
        let width = min(Self.radius * amount, Self.radius)
        let x = back ? parent.bounds.minX - Self.radius * 2 + width : parent.bounds.maxX - width
        frame = NSRect(x: x, y: parent.bounds.midY - height / 2, width: Self.radius * 2, height: height)
        let alpha = finished ? 0.75 : min(0.65, max(amount, 0.25))
        if alpha != shieldAlpha {
            shieldAlpha = alpha
            needsDisplay = true
        }
    }

    func dismiss() {
        let clip = superview
        Motion.exit(self, name: "swipeArrow", duration: 0.4) { clip?.removeFromSuperview() }
    }
}

// The circle's other half hangs past the page's edge, and a view no longer clips its subviews by default, so the arrow sits in a page-sized clip.
@MainActor
final class SwipeArrowClip: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension PageWebView {
    // A page scrolled sideways takes the swipe as a scroll, so only a page at the edge the fingers pull from can go.
    func pinned(for way: HistorySwipe.Direction) -> Bool {
        guard let edges = WebKitSPI.pinnedState.uint(self) else { return true }
        return edges & (way == .back ? 1 : 4) != 0
    }

    func swipeCan(_ way: HistorySwipe.Direction) -> Bool {
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, let owner, !owner.screenPastRoomSideways, pinned(for: way) else { return false }
        return way == .back ? canGoBack || owner.back?.canLeaveBack(owner) == true : canGoForward
    }

    // Chromium takes the fingers' average from each touch event, the way the trackpad reports them, from 0 to 1 across it.
    static func fingers(_ event: NSEvent) -> CGPoint? {
        let touches = event.touches(matching: .any, in: nil)
        guard !touches.isEmpty else { return nil }
        let sum = touches.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.normalizedPosition.x, y: $0.y + $1.normalizedPosition.y) }
        return CGPoint(x: sum.x / CGFloat(touches.count), y: sum.y / CGFloat(touches.count))
    }

    func trackSwipe() {
        let swipe = historySwipe
        guard swipe.shows, let way = swipe.direction else { return dropArrow() }
        if swipeArrow == nil || swipeArrow?.back != (way == .back) {
            dropArrow()
            let clip = SwipeArrowClip(frame: bounds)
            let arrow = SwipeArrow(back: way == .back)
            clip.addSubview(arrow)
            addSubview(clip)
            swipeArrow = arrow
        }
        swipeArrow?.show(swipe.progress.amount, finished: swipe.progress.finished)
    }

    func dropArrow() {
        swipeArrow?.dismiss()
        swipeArrow = nil
    }

    func finishSwipe() {
        let way = historySwipe.end()
        dropArrow()
        guard let way, let owner else { return }
        // The step can close the tab, so it waits a turn and the event unwinds with the page still there.
        DispatchQueue.main.async { [weak owner] in owner?.swipe(way) }
    }
}

enum PageScroll: String {
    case pageUp = "scrollPageUp:", pageDown = "scrollPageDown:", lineUp = "scrollLineUp:", lineDown = "scrollLineDown:"
    case top = "scrollToBeginningOfDocument:", bottom = "scrollToEndOfDocument:"
}

// What a view laid over the page needs from it, so the user can look around a page that only Claude may touch.
extension HushPage {
    func scroll(_ way: PageScroll) { _ = web?.perform(NSSelectorFromString(way.rawValue), with: nil) }
    func canSwipe(_ way: HistorySwipe.Direction) -> Bool { (web as? PageWebView)?.swipeCan(way) ?? false }
    static func fingers(_ event: NSEvent) -> CGPoint? { PageWebView.fingers(event) }
    var dropTypes: [NSPasteboard.PasteboardType] { web?.registeredDraggedTypes ?? [] }
    var hearsPointer: Bool { web.map { view in view.trackingAreas.contains { $0.owner !== view } } ?? false }
}

extension HushPage {
    func swipe(_ way: HistorySwipe.Direction) {
        switch way {
        case .forward: goForward()
        case .back:
            if canGoBack { goBack() } else if back?.canLeaveBack(self) == true { back?.leaveBack(self) }
        }
    }

    var swipeArrowShown: (view: NSView, back: Bool, amount: Double, finished: Bool, alpha: Double)? {
        guard let arrow = (web as? PageWebView)?.swipeArrow else { return nil }
        return (arrow, arrow.back, Double(arrow.amount), arrow.finished, Double(arrow.shieldAlpha))
    }
}
