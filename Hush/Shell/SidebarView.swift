import AppKit
import HushCore

// Arc's sidebar under the traffic lights: the favorites, pinned tabs, New Tab, open tabs, then a bar of Spaces at the bottom.
@MainActor
final class SidebarView: NSView {
    static let width: CGFloat = 240
    static let widths: ClosedRange<CGFloat> = 180...400

    weak var actions: SidebarActions?

    private let scroll = SidebarScroll()
    private var swipe = SpaceSwipe()
    let list = TabListView()
    private let fades = ScrollFades()
    var topFade: EdgeFade { fades.top }
    var bottomFade: EdgeFade { fades.bottom }
    let spaceBar = SpaceBarView()
    let mediaBar = MediaBarView()
    let downloadsPanel = DownloadsPanel()
    let claudeRows = ClaudeRowsView()
    private(set) lazy var whatsNew = Later<WhatsNewCard> { [weak self] in
        let card = WhatsNewCard()
        card.onSeeAll = { [weak self] in self?.actions?.seeAllWhatsNew() }
        card.onClose = { [weak self] in self?.actions?.closeWhatsNew() }
        return card
    }
    private let privateLabel = NSTextField(labelWithString: "Private")
    var downloadsShown: Bool { !downloadsPanel.isHidden }
    private var downloads: [DownloadList.Entry] = []

    // A closed panel holds no rows, so it lists the downloads again each time it opens.
    func showDownloads(_ on: Bool) {
        guard on != downloadsShown else { return }
        downloadsPanel.isHidden = !on
        downloadsPanel.show(on ? downloads : [], animated: false)
        // A panel that closes under the pointer hears no exit, so each open reads where the pointer rests.
        downloadsPanel.list.pointer(on ? window?.mouseLocationOutsideOfEventStream : nil)
        spaceBar.downloads.open = on
        needsLayout = true
        if on { Motion.enter(downloadsPanel, name: "downloadsPanel", scale: 0.97, duration: 0.18) }
    }

    // A click on the panel or its button is the panel's own, so only a click elsewhere closes it.
    func downloadsTake(_ windowPoint: NSPoint) -> Bool {
        downloadsPanel.frame.contains(convert(windowPoint, from: nil))
            || spaceBar.downloads.frame.contains(spaceBar.convert(windowPoint, from: nil))
    }

    // The fades paint the shell's color, so the shell hands it over and redraws them when the Space's tint changes.
    var backdrop: () -> NSColor {
        get { fades.color }
        set { fades.color = newValue; list.band.color = newValue }
    }

    // A blend cross-fades the strips' new drawing in, so their color keeps pace with the shell's.
    func backdropChanged(blend duration: CFTimeInterval? = nil) {
        let strips = fades.strips + [list.band.fill]
        if let duration { Motion.redraw(strips, name: "backdrop", duration: duration) }
        for strip in strips { strip.needsDisplay = true }
    }

    // The list's views get reused for the next Space, so its picture has to be taken before the swap.
    var listClip: NSView { scroll.contentView }
    func pictureList() -> CALayer? { Motion.reduced ? nil : Motion.picture(of: scroll.contentView, below: list.bandHeight) }

    // The next Space sits to the right on the Space bar, so its list comes in from the right.
    func enterList(forward: Bool, leaving picture: CALayer?) {
        Motion.page(list, in: scroll.contentView, leaving: picture, forward: forward, name: "spaceList", duration: 0.3, holding: list.band)
    }

    var scrollerTop: CGFloat { scroll.scrollerInsets.top }
    var scrollerOverFades: Bool { fades.isOver(scroll) }

    func placeFades() {
        // The favorites don't scroll, so the bar starts below them.
        if scroll.scrollerInsets.top != list.bandHeight { scroll.scrollerInsets.top = list.bandHeight }
        // The rows go under the favorites, so the top fade sits at the band's lower edge.
        fades.place(in: scroll, documentHeight: scroll.documentView?.frame.height ?? 0, offset: list.bandHeight)
    }

    init() {
        super.init(frame: .zero)
        for view in [scroll, claudeRows, mediaBar, spaceBar, downloadsPanel, whatsNew.slot] as [NSView] { addSubview(view) }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(list, selector: #selector(TabListView.clipMoved), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        list.sidebar = self
        spaceBar.sidebar = self
        mediaBar.onCommand = { [weak self] in self?.actions?.media($0) }
        claudeRows.onPick = { [weak self] in self?.actions?.toggleClaudePage($0) }
        claudeRows.onEnd = { [weak self] in self?.actions?.endClaudeTask($0) }
        claudeRows.menuFor = { [weak self] in self?.actions?.claudeRowMenu($0) }
        downloadsPanel.onAction = { [weak self] id, action in self?.actions?.downloadAction(id, action) }
        scroll.sidebar = self
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // A quiet label in the traffic lights' row, so nothing else in the sidebar moves for it.
    func showPrivateLabel() {
        privateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        privateLabel.textColor = .secondaryLabelColor
        privateLabel.sizeToFit()
        addSubview(privateLabel)
        needsLayout = true
    }

    var privateLabelView: NSView? { privateLabel.superview == nil ? nil : privateLabel }

    override var isFlipped: Bool { true }

    // A click on bare sidebar takes focus off the page, so Cmd+Z reopens a closed tab as in Arc.
    override var acceptsFirstResponder: Bool { true }
    // Only a click or the window's first show should give focus here, so the sidebar stays out of the key view loop.
    override var canBecomeKeyView: Bool { false }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    // A swipe shows another Space's rows in the list while the Space bar stays on the current Space until the swipe commits.
    func update(_ model: SidebarModel, list preview: SidebarModel? = nil) {
        list.update(preview ?? model)
        spaceBar.update(model)
        claudeRows.show(model.claude)
        downloads = model.downloads
        refreshDownloadsPanel()
        let hidden = mediaBar.isHidden
        mediaBar.update(model.media)
        guard mediaBar.isHidden != hidden else { return }
        needsLayout = true
        if hidden { Motion.enter(mediaBar, name: "mediaBar", scale: 0.97, duration: 0.2) }
    }

    func showWhatsNew(_ result: WhatsNew.Result?) {
        guard let result, !result.headlines.isEmpty else {
            if let card = whatsNew.made, !card.isHidden {
                card.isHidden = true
                needsLayout = true
            }
            return
        }
        let card = whatsNew.view
        card.fill(result)
        card.isHidden = false
        needsLayout = true
    }

    func showClaude(_ rows: [SidebarClaudeRow]) {
        claudeRows.show(rows)
    }

    func showDownloads(rows: [DownloadList.Entry], ring: Double?) {
        downloads = rows
        spaceBar.downloads.has = !rows.isEmpty
        spaceBar.downloads.ring = ring
        refreshDownloadsPanel()
    }

    private func refreshDownloadsPanel() {
        guard downloadsShown else { return }
        let count = downloadsPanel.downloads.count
        downloadsPanel.show(downloads, animated: true)
        if downloads.count != count { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        // The traffic lights have the top row to themselves, so the list starts under it.
        let top: CGFloat = 42
        privateLabel.frame.origin = NSPoint(x: w - privateLabel.frame.width - 14, y: (ToolbarView.height - privateLabel.frame.height) / 2)
        spaceBar.frame = NSRect(x: 0, y: bounds.height - 44, width: w, height: 44)
        var bottom: CGFloat = 44
        if let card = whatsNew.made, !card.isHidden {
            let height = card.fit(width: w - 16)
            bottom += height + 4
            card.frame = NSRect(x: 8, y: bounds.height - bottom, width: w - 16, height: height)
        }
        if !mediaBar.isHidden {
            bottom += MediaBarView.height + 4
            mediaBar.frame = NSRect(x: 8, y: bounds.height - bottom, width: w - 16, height: MediaBarView.height)
        }
        if !claudeRows.isHidden {
            let height = claudeRows.height
            claudeRows.frame = NSRect(x: 8, y: bounds.height - bottom - height, width: w - 16, height: height)
            bottom += height + 4
        }
        scroll.frame = NSRect(x: 0, y: top, width: w, height: max(0, bounds.height - top - bottom))
        if downloadsShown {
            // The panel opens from its button, so it sits right above the Space bar and covers the media bar while it shows.
            let height = min(downloadsPanel.height, max(0, bounds.height - top - 48))
            downloadsPanel.frame = NSRect(x: 8, y: bounds.height - 44 - height, width: w - 16, height: height)
        }
        list.relayout(width: scroll.contentSize.width)
    }

    override func scrollWheel(with event: NSEvent) {
        if !claimSwipe(event) { super.scrollWheel(with: event) }
    }

    // A swipe swaps the list's rows, and the row a gesture started on leaves the responder chain, so the window hands a tracked swipe its scrolls.
    func claimTracked(_ event: NSEvent) -> Bool {
        tracking && claimSwipe(event)
    }

    func claimSwipe(_ event: NSEvent) -> Bool {
        // Only a mouse wheel sends neither phase, since a trackpad's momentum events carry a momentum phase.
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            let fed = swipe.wheel(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: event.timestamp)
            if let step = fed.step { actions?.stepSpace(by: step) }
            return fed.claimed
        }
        let phase: SpaceSwipe.Phase = switch event.phase {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        case .cancelled: .cancelled
        default: .other
        }
        if phase == .began { tracking = false }
        let fingers = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        let fed = swipe.feed(phase, dx: fingers, dy: event.scrollingDeltaY, at: event.timestamp)
        switch fed {
        case .pass:
            return false
        case .track(let travel, let step):
            let fresh = !tracking
            tracking = true
            actions?.fingers(.track(travel: travel, step: step), fresh: fresh)
        case .lift, .cancel:
            tracking = false
            actions?.fingers(fed, fresh: false)
        }
        return true
    }

    // The fingers move layers only, so frames and hit tests keep the list's resting layout while it follows them.
    private var tracking = false
    private var swipePicture: CALayer?
    private var swipeScroll: NSPoint?
    private var settleToken = 0
    private var settled: (@MainActor () -> Void)?
    var swipeWidth: CGFloat { scroll.contentView.bounds.width }
    var swipeOffset: CGFloat? { list.layer.flatMap(Motion.held) }
    var swipePictured: Bool { swipePicture?.superlayer != nil }
    var swipeUpright: Bool? { swipePicture.map(Motion.upright) }

    // A held swipe moves only layers, which AppKit's drawing ignores, so debug.capture paints the list and the picture where Core Animation shows them.
    var swipeParts: (list: CGFloat, picture: (image: CGImage, frame: NSRect, at: CGFloat, upright: Bool)?)? {
        guard let at = swipeOffset else { return nil }
        guard let layer = swipePicture, layer.superlayer != nil, let contents = layer.sublayers?.first?.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return (at, nil) }
        return (at, (contents as! CGImage, listClip.convertFromLayer(layer.frame), Motion.held(layer) ?? 0, Motion.upright(layer)))
    }

    func hideSwipe(_ hidden: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        list.isHidden = hidden
        swipePicture?.isHidden = hidden
        CATransaction.commit()
    }

    // The picture holds the current Space's rows, so it has to be taken before the list swaps to another Space's.
    func swipeBegin() {
        swipeFinish()
        Motion.stopPage(list, in: listClip, holding: list.band)
        swipeScroll = scroll.contentView.bounds.origin
        swipePicture = Motion.picture(of: scroll.contentView, below: list.bandHeight)
        list.holdsHover = true
    }

    // side is +1 while the next Space's list waits at the right and -1 at the left. With no side the list itself stretches.
    func swipeShow(_ offset: CGFloat, side: CGFloat?) {
        guard let layer = list.layer else { return }
        let at = side.map { offset + $0 * swipeWidth } ?? offset
        listClip.layer?.masksToBounds = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Motion.hold(layer, at: at)
        if let band = list.band.layer { Motion.hold(band, at: -at) }
        if let picture = swipePicture {
            if side == nil {
                picture.removeFromSuperlayer()
            } else {
                Motion.lay(picture, in: listClip)
                Motion.hold(picture, at: offset)
            }
        }
        CATransaction.commit()
    }

    // A swipe that commits ends on the new list, and one that doesn't brings the old one back, then done swaps its rows in.
    func swipeSettle(_ offset: CGFloat, side: CGFloat?, commit: Bool, velocity: Double, done: @escaping @MainActor () -> Void) {
        guard let layer = list.layer else { return done() }
        let width = swipeWidth
        let from = side.map { offset + $0 * width } ?? offset
        let to = side.map { commit ? 0 : $0 * width } ?? 0
        // A stretched list springs back from rest, since the stretch moves slower than the fingers.
        let speed = side == nil ? 0 : SpaceSwipe.springVelocity(velocity, from: from, to: to, response: Motion.settleResponse)
        settleToken += 1
        let token = settleToken
        settled = { [weak self] in
            done()
            if !commit { self?.swipeRestoreScroll() }
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { if self?.settleToken == token { self?.swipeFinish() } }
        }
        Motion.settle(layer, from: from, to: to, velocity: speed)
        if let band = list.band.layer { Motion.settle(band, from: -from, to: -to, velocity: speed) }
        if let picture = swipePicture, picture.superlayer != nil, let side {
            Motion.settle(picture, from: offset, to: commit ? -side * width : 0, velocity: speed)
        }
        CATransaction.commit()
        backdropChanged(blend: Motion.settleResponse)
    }

    // The list may scroll to show another Space's shown tab, so going back puts the user's own scroll back.
    func swipeRestoreScroll() {
        guard let origin = swipeScroll else { return }
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // A switch or a new swipe can't wait for a settle, so it lands where the settle was going at once.
    func swipeFinish() {
        settleToken += 1
        let done = settled
        settled = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = list.layer { Motion.release(layer) }
        if let band = list.band.layer { Motion.release(band) }
        swipePicture?.removeFromSuperlayer()
        swipePicture = nil
        done?()
        CATransaction.commit()
        guard list.holdsHover else { return }
        list.holdsHover = false
        list.pointer(list.pointerInWindow)
    }

    func clickEndsRename(_ event: NSEvent) {
        list.rows.values.first(where: \.renaming)?.clickEndsRename(event)
    }

    func spaceMenu(for space: SidebarSpace) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureItem("Rename Space…") { [weak self] in self?.actions?.askSpaceName(space.id) })
        menu.addItem(ClosureItem("Change Icon…") { [weak self] in self?.actions?.askSpaceIcon(space.id) })
        if space.icon != nil { menu.addItem(ClosureItem("Use Color Dot") { [weak self] in self?.actions?.clearSpaceIcon(space.id) }) }
        menu.addItem(ClosureItem("Edit Sites…") { [weak self] in self?.actions?.askSpaceSites(space.id) })
        menu.addItem(.separator())
        // A view item draws no title, so the title is only what a test and VoiceOver find the colors by.
        let color = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        color.view = SpaceColorPicker(colors: SpaceColor.palette, picked: space.colorName) { [weak self] hex in
            self?.actions?.setSpaceColor(space.id, hex)
        }
        menu.addItem(color)
        let place = spaceBar.buttons.firstIndex { $0.space.id == space.id } ?? 0
        var moves: [NSMenuItem] = []
        if place > 1 { moves.append(ClosureItem("Move Space Left") { [weak self] in self?.actions?.moveSpace(space.id, to: place - 1) }) }
        if place > 0, place < spaceBar.buttons.count - 1 {
            moves.append(ClosureItem("Move Space Right") { [weak self] in self?.actions?.moveSpace(space.id, to: place + 1) })
        }
        if !moves.isEmpty { menu.addItem(.separator()) }
        moves.forEach(menu.addItem)
        var more: [NSMenuItem] = []
        if spaceBar.buttons.count < SpaceStore.limit { more.append(ClosureItem("New Space…") { [weak self] in self?.actions?.askNewSpace() }) }
        if space.removable { more.append(ClosureItem("Delete Space…") { [weak self] in self?.actions?.askDeleteSpace(space.id) }) }
        if !more.isEmpty { menu.addItem(.separator()) }
        more.forEach(menu.addItem)
        return menu
    }

    func spaceBarMenu() -> NSMenu {
        let menu = NSMenu()
        if spaceBar.buttons.count < SpaceStore.limit { menu.addItem(ClosureItem("New Space…") { [weak self] in self?.actions?.askNewSpace() }) }
        menu.addItem(ClosureItem("Downloads") { [weak self] in self?.actions?.toggleDownloadsPanel() })
        return menu
    }

}

// The tab list scrolls up and down, so a sideways swipe over it has to reach the sidebar before the list scrolls.
@MainActor
final class SidebarScroll: NSScrollView {
    weak var sidebar: SidebarView?

    override func scrollWheel(with event: NSEvent) {
        if sidebar?.claimSwipe(event) != true { super.scrollWheel(with: event) }
    }
}
