import AppKit
import HushCore

// Arc's floating video: a nonactivating panel above every app and desktop, so the user's focus stays where it was.
@MainActor
final class PiPWindow: NSObject, NSWindowDelegate {
    static let width: CGFloat = 360
    let panel: PiPPanel
    private let content = PiPContent()
    let controls: PiPControls
    private let testing: Bool
    private(set) weak var page: HushPage?
    // The user's own drag or resize, kept for the session so the next video lands where the last one was left.
    private var leftAt: NSRect?
    private var placing = false
    private var hovered = false
    private var ticker: Timer?
    var onBack: ((HushPage) -> Void)?

    init(testing: Bool) {
        self.testing = testing
        panel = PiPPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.width * 9 / 16),
                         styleMask: [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        controls = PiPControls(shown: testing)
        super.init()
        panel.placeOffscreen = testing
        panel.delegate = self
        panel.contentView = content
        controls.frame = content.bounds
        controls.autoresizingMask = [.width, .height]
        content.addSubview(controls)
        controls.close.target = self
        controls.close.action = #selector(closePiP)
        controls.play.target = self
        controls.play.action = #selector(togglePlaying)
        controls.back.target = self
        controls.back.action = #selector(backToTab)
        for skip in [controls.skipBack, controls.skipForward] {
            skip.target = self
            skip.action = #selector(skip(_:))
        }
        controls.mute.target = self
        controls.mute.action = #selector(toggleMute)
        controls.seek.target = self
        controls.seek.action = #selector(seek(_:))
        controls.onHover = { [weak self] shown in
            self?.hovered = shown
            self?.updateTicking()
        }
    }

    var isShown: Bool { panel.isVisible && page != nil }

    func show(_ page: HushPage, near screen: NSScreen?) {
        guard let pip = page.pip else { return }
        self.page = page
        for view in content.subviews where view !== controls && view !== pip.view { view.removeFromSuperview() }
        if pip.view.superview !== content {
            pip.view.removeFromSuperview()
            pip.view.frame = content.bounds
            pip.view.autoresizingMask = [.width, .height]
            content.addSubview(pip.view, positioned: .below, relativeTo: controls)
        }
        panel.title = page.title ?? "Picture in Picture"
        place(pip.size, on: screen)
        refresh(page)
        panel.orderFrontRegardless()
        updateTicking()
    }

    func refresh(_ page: HushPage) {
        guard page === self.page, let pip = page.pip else { return }
        controls.showPlaying(pip.playing)
        tick()
        if panel.contentAspectRatio != pip.size {
            panel.contentAspectRatio = pip.size
            if panel.isVisible { place(pip.size, on: panel.screen) }
        }
    }

    func hide(_ page: HushPage) {
        guard page === self.page else { return }
        self.page = nil
        panel.orderOut(nil)
        updateTicking()
        for view in content.subviews where view !== controls { view.removeFromSuperview() }
    }

    private func place(_ video: NSSize, on screen: NSScreen?) {
        let width = leftAt?.width ?? Self.width
        let size = NSSize(width: width, height: (width * video.height / video.width).rounded())
        let origin: NSPoint
        if testing {
            origin = NSPoint(x: -20000, y: 0)
        } else if let left = leftAt, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(left) }) {
            origin = NSPoint(x: left.minX, y: left.maxY - size.height)
        } else {
            let visible = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
            origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.minY + 16)
        }
        placing = true
        panel.contentAspectRatio = video
        panel.setFrame(panel.frameRect(forContentRect: NSRect(origin: origin, size: size)), display: true)
        placing = false
    }

    func windowDidMove(_ notification: Notification) { remember() }
    func windowDidResize(_ notification: Notification) { remember() }

    private func remember() {
        guard !placing, !testing, panel.isVisible else { return }
        leftAt = panel.frame
    }

    // The time only moves while someone can see it, so a floating video costs nothing while the mouse is elsewhere.
    private func updateTicking() {
        let wanted = page != nil && panel.isVisible && (hovered || testing)
        guard wanted != (ticker != nil) else { return }
        ticker?.invalidate()
        ticker = nil
        guard wanted else { return }
        tick()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        guard let page else { return }
        controls.showPosition(page.pipPosition)
        controls.showMuted(page.audio == .muted)
    }

    @objc private func skip(_ sender: NSButton) {
        guard let page, let now = page.pipPosition?.time else { return }
        page.seekPiP(to: now + (sender === controls.skipForward ? 10 : -10))
    }

    @objc private func seek(_ sender: NSSlider) {
        guard let page, let duration = page.pipPosition?.duration else { return }
        page.seekPiP(to: sender.doubleValue * duration)
    }

    @objc private func toggleMute() {
        guard let page else { return }
        page.setMuted(page.audio != .muted)
        tick()
    }

    @objc private func closePiP() { page?.endPiP(stopPlayback: true) }
    @objc private func togglePlaying() { page.map { $0.setPiPPlaying(!($0.pip?.playing ?? true)) } }
    @objc private func backToTab() { page.map { onBack?($0) } }
}

@MainActor
final class PiPPanel: NSPanel {
    var placeOffscreen = false

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for kind in NSWindow.ButtonType.traffic { standardWindowButton(kind)?.isHidden = true }
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // A panel hides when its app goes inactive by default, and the video has to float over the user's other apps.
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        backgroundColor = .black
        minSize = NSSize(width: 200, height: 112)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        placeOffscreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

@MainActor
final class PiPContent: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
    }
}

// The hover controls over the video. A test panel never sees the mouse, so it keeps them shown.
@MainActor
final class PiPControls: NSView {
    let close = PiPControls.button("xmark", "Close", size: 13)
    let back = PiPControls.button("pip.exit", "Back to Tab", size: 13)
    let play = PiPControls.button("pause.fill", "Pause", size: 22)
    let skipBack = PiPControls.button("gobackward.10", "Back 10 Seconds", size: 17)
    let skipForward = PiPControls.button("goforward.10", "Forward 10 Seconds", size: 17)
    let mute = PiPControls.button("speaker.wave.2.fill", "Mute", size: 12)
    let seek = FirstClickSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    let time = NSTextField(labelWithString: "")
    var onHover: ((Bool) -> Void)?
    private let alwaysShown: Bool

    init(shown: Bool) {
        alwaysShown = shown
        super.init(frame: .zero)
        alphaValue = shown ? 1 : 0
        appearance = NSAppearance(named: .darkAqua)
        seek.controlSize = .small
        // Each seek makes the video rebuffer, so a drag seeks once on release.
        seek.isContinuous = false
        seek.trackFillColor = .white
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        time.textColor = .white
        for view in [close, back, play, skipBack, skipForward, mute, seek, time] { addSubview(view) }
        showPosition(nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func button(_ symbol: String, _ label: String, size: CGFloat) -> FirstClickButton {
        let button = FirstClickButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        set(button, symbol, label, size: size)
        return button
    }

    private static func set(_ button: NSButton, _ symbol: String, _ label: String, size: CGFloat) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold))
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    func showPlaying(_ playing: Bool) {
        Self.set(play, playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", size: 22)
    }

    func showMuted(_ muted: Bool) {
        guard mute.toolTip != (muted ? "Unmute" : "Mute") else { return }
        Self.set(mute, muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Unmute" : "Mute", size: 12)
    }

    // Nil is a live stream or a page that can't seek, so the bar and skips hide.
    func showPosition(_ position: (time: Double, duration: Double)?) {
        let seekable = position != nil
        if seek.isHidden == seekable {
            for view in [seek, time, skipBack, skipForward] as [NSView] { view.isHidden = !seekable }
            needsDisplay = true
        }
        guard let position else { return }
        seek.doubleValue = position.time / position.duration
        let label = "\(MediaTime.label(position.time)) / \(MediaTime.label(position.duration))"
        guard label != time.stringValue else { return }
        if label.count != time.stringValue.count { needsLayout = true }
        time.stringValue = label
    }

    override func layout() {
        super.layout()
        let corner: CGFloat = 32, inset: CGFloat = 8, row: CGFloat = 24, skip: CGFloat = 36
        close.frame = NSRect(x: inset, y: bounds.maxY - inset - corner, width: corner, height: corner)
        back.frame = NSRect(x: bounds.maxX - inset - corner, y: bounds.maxY - inset - corner, width: corner, height: corner)
        mute.frame = NSRect(x: bounds.maxX - inset - row, y: inset, width: row, height: row)
        let label = time.intrinsicContentSize
        time.frame = NSRect(x: inset + 4, y: inset + (row - label.height) / 2, width: label.width.rounded(.up) + 2, height: label.height)
        seek.frame = NSRect(x: time.frame.maxX + 8, y: inset, width: max(0, mute.frame.minX - time.frame.maxX - 16), height: row)
        // A small panel squeezes Play so it stays clear of the top buttons and the seek row.
        let top = close.frame.minY, bottom = inset + row
        let size = min(56, max(28, top - bottom - 8)), middle = (top + bottom) / 2
        play.frame = NSRect(x: bounds.midX - size / 2, y: middle - size / 2, width: size, height: size)
        skipBack.frame = NSRect(x: play.frame.minX - 16 - skip, y: middle - skip / 2, width: skip, height: skip)
        skipForward.frame = NSRect(x: play.frame.maxX + 16, y: middle - skip / 2, width: skip, height: skip)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        fade(to: 1)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        fade(to: alwaysShown ? 1 : 0)
        onHover?(false)
    }

    private func fade(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = alpha
        }
    }

    // The scrim keeps the white symbols readable over a bright frame.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()
        NSColor.black.withAlphaComponent(0.35).setFill()
        for button in [close, back, play, skipBack, skipForward] where !button.isHidden { NSBezierPath(ovalIn: button.frame).fill() }
    }

    override var mouseDownCanMoveWindow: Bool { true }
}

// The panel never becomes key, so the bar has to take the first click, and a drag on it must not move the panel.
@MainActor
final class FirstClickSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
