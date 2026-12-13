import AppKit
import HushCore
import WebKit

// The shell's size bar, which sits over the page's host and learns each layout, so the engine never names a shell type.
@MainActor
protocol PageScreenChrome: NSView {
    // Both rects are in the host's coordinates: the frame as laid out (it may run past the room), and the room it shows through.
    func screenLaidOut(_ layout: ScreenLayout, mode: ScreenMode, frame: CGRect, room: CGRect)
}

// The room a screen size frame shows through, flipped so the layout's top left origin is the view's own.
final class ScreenArea: NSView {
    var onLayout: (() -> Void)?
    var onScroll: ((CGSize) -> Bool)?
    var room: (() -> NSRect)?
    private var watching: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // Autoresizing keeps the margins fixed and shifts the delta from whatever size the host had at first, which can be 0 in a new split pane.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        watching.map(NotificationCenter.default.removeObserver)
        watching = nil
        guard let host = superview else { return }
        host.postsFrameChangedNotifications = true
        watching = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let room = self.room?(), self.frame != room else { return }
                self.frame = room
            }
        }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        onLayout?()
    }

    // A wheel the page left unused scrolls a frame that runs past the room.
    override func scrollWheel(with event: NSEvent) {
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let move = CGSize(width: -event.scrollingDeltaX * scale, height: -event.scrollingDeltaY * scale)
        if onScroll?(move) != true { super.scrollWheel(with: event) }
    }
}

// The screen size mode lives in memory on the page, never in its saved state, so a relaunch brings the tab back at full size.
extension HushPage {
    var screenBarHeight: CGFloat { screen == nil ? 0 : ScreenFit.barHeight }

    fileprivate var screenRoom: NSRect {
        let host = hostView.bounds
        let inset = ScreenFit.margin
        return NSRect(x: inset, y: inset, width: max(host.width - 2 * inset, 0), height: max(host.height - ScreenFit.barHeight - 2 * inset, 0))
    }

    // The part of the host that shows the page, in host coordinates.
    var shownFrame: CGRect {
        guard screen != nil, let area = screenArea, let web, web.superview === area else { return hostView.bounds }
        return area.convert(web.frame, to: hostView).intersection(area.frame)
    }

    var screenSize: CGSize? { screen == nil ? nil : web?.bounds.size }

    // Where shownFrame starts inside the web view, in view points, nonzero once a frame past its room has scrolled.
    var shownOffset: CGPoint {
        guard screen != nil, let area = screenArea, let web, web.superview === area else { return .zero }
        return CGPoint(x: max(-web.frame.minX, 0), y: max(-web.frame.minY, 0))
    }

    func setScreen(_ mode: ScreenMode?, chrome: PageScreenChrome? = nil) {
        let hadFocus = hasFocus
        let was = screen
        screen = mode
        if mode != nil {
            _ = WebKitSPI.unusedWheel
            let area = screenArea ?? makeScreenArea()
            if let chrome, chrome !== screenChrome {
                screenChrome?.removeFromSuperview()
                screenChrome = chrome
                chrome.frame = hostView.bounds
                chrome.autoresizingMask = [.width, .height]
                hostView.addSubview(chrome, positioned: .above, relativeTo: area)
            }
            if was == nil { screenOffset = .zero }
            if let web, web.superview !== area {
                area.addSubview(web)
                web.autoresizingMask = []
            }
            layoutScreen()
        } else {
            screenChrome?.removeFromSuperview()
            screenArea?.removeFromSuperview()
            screenChrome = nil
            screenArea = nil
            screenLayout = nil
            syncRubberBanding()
            if let web {
                web.autoresizingMask = [.width, .height]
                web.frame = hostView.bounds
                hostView.addSubview(web)
            }
            applyZoom()
        }
        attachInspector()
        applyAgent(reload: true)
        if hadFocus, let web { web.window?.makeFirstResponder(web) }
        onChange?(self)
    }

    // A new view goes where the page's mode puts it, so a wake or a process swap brings the frame back.
    func seat(_ view: WKWebView) {
        guard screen != nil else {
            view.frame = hostView.bounds
            view.autoresizingMask = [.width, .height]
            hostView.addSubview(view)
            applyZoom()
            attachInspector()
            return
        }
        let area = screenArea ?? makeScreenArea()
        view.autoresizingMask = []
        area.addSubview(view)
        screenRubber = nil
        layoutScreen()
        applyZoom()
        attachInspector()
    }

    private func makeScreenArea() -> ScreenArea {
        let area = ScreenArea(frame: screenRoom)
        area.room = { [weak self] in self?.screenRoom ?? .zero }
        area.onLayout = { [weak self] in self?.layoutScreen() }
        area.onScroll = { [weak self] move in self?.scrollScreen(by: move) ?? false }
        hostView.addSubview(area)
        screenArea = area
        return area
    }

    // An empty room keeps the last layout, so a view that hasn't been sized yet doesn't collapse the frame.
    @discardableResult
    func layoutScreen() -> ScreenLayout? {
        guard let mode = screen, let area = screenArea else { return nil }
        guard var layout = ScreenFit.layout(mode, room: area.bounds.size) else { return screenLayout }
        layout = ScreenFit.snapped(layout, size: mode.size)
        screenLayout = layout
        clampOffset(in: area)
        place(layout, in: area)
        applyZoom()
        syncRubberBanding()
        tellChrome()
        return layout
    }

    var screenPastRoomSideways: Bool {
        guard let layout = screenLayout, let area = screenArea else { return false }
        return layout.frame.width > area.bounds.width + 0.001
    }

    // The bounce at a pinned edge would use up the gesture the frame needs, so it is off while the frame scrolls and back as it was after.
    // WebKit docks the inspector by shrinking the attachment view, so in the mode that is the area and not the host the chrome shares.
    func attachInspector() {
        guard let web else { return }
        WebKitSPI.setInspectorAttachmentView.send(web, screen == nil ? nil : screenArea)
    }

    private func syncRubberBanding() {
        guard let web else { return }
        if screenLayout?.scrolls == true {
            guard screenRubber == nil, let was = WebKitSPI.rubberBanding.uint(web) else { return }
            screenRubber = was
            WebKitSPI.setRubberBanding.set(web, 0)
        } else if let was = screenRubber {
            WebKitSPI.setRubberBanding.set(web, was)
            screenRubber = nil
        }
    }

    // WebKit hands a wheel the page left unused to its UI delegate, never up to the view's superview.
    @objc(_webView:didNotHandleWheelEvent:)
    func unusedWheel(_ webView: WKWebView, event: NSEvent) {
        guard screenLayout?.scrolls == true else { return }
        screenArea?.scrollWheel(with: event)
    }

    // The edge follows the pointer at the zoom the frame had, and a refit at the end of the drag picks the zoom again.
    func resizeScreen(_ size: ScreenSize, refit: Bool) {
        guard var mode = screen else { return }
        mode.size = ScreenFit.clamped(size)
        screen = mode
        guard !refit, let old = screenLayout, let area = screenArea else {
            layoutScreen()
            onChange?(self)
            return
        }
        let frame = CGRect(origin: old.frame.origin, size: CGSize(width: Double(mode.size.width) * old.zoom, height: Double(mode.size.height) * old.zoom))
        let room = area.bounds.size
        let layout = ScreenLayout(frame: frame, zoom: old.zoom, percent: old.percent, scrolls: frame.width > room.width + 0.001 || frame.height > room.height + 0.001)
        screenLayout = layout
        place(layout, in: area)
        tellChrome()
        onChange?(self)
    }

    private func place(_ layout: ScreenLayout, in area: ScreenArea) {
        guard let web else { return }
        web.frame = layout.frame.offsetBy(dx: -screenOffset.x, dy: -screenOffset.y)
    }

    private func clampOffset(in area: ScreenArea) {
        guard let layout = screenLayout else { return }
        screenOffset.x = min(max(screenOffset.x, 0), max(layout.frame.width - area.bounds.width, 0))
        screenOffset.y = min(max(screenOffset.y, 0), max(layout.frame.height - area.bounds.height, 0))
    }

    private func scrollScreen(by move: CGSize) -> Bool {
        guard let layout = screenLayout, layout.scrolls, let area = screenArea else { return false }
        let before = screenOffset
        screenOffset.x += move.width
        screenOffset.y += move.height
        clampOffset(in: area)
        guard screenOffset != before else { return false }
        place(layout, in: area)
        tellChrome()
        return true
    }

    private func tellChrome() {
        guard let mode = screen, let layout = screenLayout, let area = screenArea, let chrome = screenChrome else { return }
        let frame = area.convert(layout.frame.offsetBy(dx: -screenOffset.x, dy: -screenOffset.y), to: hostView)
        chrome.screenLaidOut(layout, mode: mode, frame: frame, room: area.frame)
        onShownMoved?()
    }

    // The only writer of the view's page zoom, so another tab's change to the site's zoom can't undo the fit.
    func applyZoom() {
        guard let web else { return }
        let zoom = CGFloat(screenLayout?.zoom ?? Double(zoomFactor))
        if web.pageZoom != zoom { web.pageZoom = zoom }
    }

    func applyAgent(reload: Bool) {
        guard let web else { return }
        let agent = screen?.phoneAgent == true ? ScreenSizes.phoneAgent : nil
        guard (web.customUserAgent ?? "") != (agent ?? "") else { return }
        web.customUserAgent = agent
        if reload, commits > 0 { self.reload() }
    }
}
