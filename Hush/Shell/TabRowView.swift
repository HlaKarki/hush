import AppKit
import HushCore

// Dia's shown row looks raised: a brighter fill, a light edge and a soft shadow under it.
// A layer's own shadow would show through the see-through fill, so the view draws the shadow only outside its shape.
final class RowShade: NSView {
    static let reach: CGFloat = 6
    private let radius: CGFloat
    var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }

    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let light = !effectiveAppearance.isDark
        let body = bounds.insetBy(dx: Self.reach, dy: Self.reach)
        let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        outside.append(shape)
        outside.windingRule = .evenOdd
        outside.addClip()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(light ? 0.16 : 0.35)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        let press: CGFloat = pressed ? 0.05 : 0
        (light ? NSColor.white.withAlphaComponent(0.85 - press * 2) : NSColor.white.withAlphaComponent(0.18 + press)).setFill()
        shape.fill()
        let edge = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        (light ? NSColor.black.withAlphaComponent(0.06) : NSColor.white.withAlphaComponent(0.07)).setStroke()
        edge.stroke()
    }

    static func place(_ shade: inout RowShade?, in view: NSView, radius: CGFloat, raised: Bool, pressed: Bool) {
        if raised, shade == nil {
            let made = RowShade(radius: radius)
            view.addSubview(made, positioned: .below, relativeTo: nil)
            shade = made
        }
        shade?.isHidden = !raised
        shade?.pressed = pressed
        shade?.frame = view.bounds.insetBy(dx: -reach, dy: -reach)
        view.needsDisplay = true
    }
}

// A row's audio and lent badges, one image per symbol so an update with the same state builds nothing.
@MainActor
enum TabBadge {
    static let small = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
    private static var cache: [String: NSImage] = [:]

    private static func symbol(_ name: String, _ label: String, small: Bool) -> NSImage? {
        let key = "\(name) \(small)"
        if let image = cache[key] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        let made = small ? image?.withSymbolConfiguration(Self.small) : image
        cache[key] = made
        return made
    }

    static func audio(_ audio: TabAudio?, small: Bool) -> (image: NSImage?, tip: String?) {
        guard let audio else { return (nil, nil) }
        let label = audio == .muted ? "Unmute Tab" : "Mute Tab"
        return (symbol(audio == .muted ? "speaker.slash.fill" : "speaker.wave.2.fill", label, small: small), label)
    }

    static func lent(_ name: String?, acts: Bool, waits: String?, small: Bool) -> (image: NSImage?, tip: String?, tint: NSColor) {
        guard let name else { return (nil, nil, .secondaryLabelColor) }
        if let waits { return (waitingDot(waits), waits, .systemOrange) }
        return (symbol(acts ? "hand.point.up.left" : "eye", acts ? "Claude can act" : "Claude can read", small: small),
                "Lent to Claude as \(name)", .secondaryLabelColor)
    }

    // As big as the dot on a row of Claude's own.
    private static func waitingDot(_ label: String) -> NSImage? {
        if let dot = cache[label] { return dot }
        let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 7, weight: .regular))
        cache[label] = dot
        return dot
    }
}

@MainActor
final class TabRowView: NSView, NSTextFieldDelegate {
    let id: String
    let icon = StatusIcon()
    private let label = FadingLabel(labelWithString: "")
    private let doingLabel = FadingLabel(labelWithString: "")
    private(set) var doing: String?
    let closeButton = FirstClickButton()
    let audioButton = FirstClickButton()
    private(set) var audio: TabAudio?
    let lentBadge = NSImageView()
    let detail = NSTextField(labelWithString: "")
    // Arc marks a pinned tab that left its pinned URL with a slash and makes its icon the way back, so Hush does too.
    private var homeButton: FirstClickButton?
    private var slash: NSTextField?
    var onHome: (() -> Void)?
    var onClose: (() -> Void)?
    var onRemove: (() -> Void)?
    var onAudio: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var onRename: ((_ name: String?, _ byKey: Bool) -> Void)?
    var onPress: (() -> Bool)?
    private(set) var renaming = false
    // A row sweeping out after Clear or folding after a close still shows, so it takes no clicks or hover.
    var leaving = false
    private var titleBeforeRename = ""
    var dimmed = false
    // A drag over a folder row lights it, so the user sees the drop lands inside.
    var target = false { didSet { if target != oldValue { placeShade() } } }
    var lift: NSColor? {
        didSet {
            layer?.shadowOpacity = lift == nil ? 0 : 0.3
            layer?.shadowRadius = 6
            layer?.shadowOffset = NSSize(width: 0, height: -2)
            placeShade()
        }
    }
    private(set) var selected = false
    var hovering = false { didSet { if hovering != oldValue { refresh() } } }
    var pressed = false { didSet { if pressed != oldValue { placeShade() } } }
    // A Cmd or Shift clicked row takes the shown row's fill, so the group reads as one selection.
    var picked = false { didSet { if picked != oldValue { placeShade() } } }
    // Made on first use, since only the shown and picked rows are raised.
    private var shade: RowShade?
    private var lentKey: String?
    // A lifted or lit row draws one solid fill, so it leaves the raised look until the drag ends.
    var raised: Bool { (selected || picked) && lift == nil && !target }
    // A folder's chevron, made on first use since most rows are tabs.
    private var chevron: NSImageView?
    private(set) var chevronOpen: Bool?
    var chevronView: NSView? { chevron.flatMap { $0.isHidden ? nil : $0 } }
    private var alwaysShowsClose = false
    // A row of Claude's ends in a word, a dot or a spinner, so its X takes that place and waits for the pointer even on the shown row.
    var closeCoversDetail = false
    private var track: CALayer?
    private var fill: CALayer?
    private var progress: Double = 0

    init(id: String, closable: Bool) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = ListLayout.rowRadius
        icon.imageScaling = .scaleProportionallyDown
        label.lineBreakMode = .byClipping
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.focusRingType = .none
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        audioButton.isBordered = false
        audioButton.bezelStyle = .regularSquare
        audioButton.contentTintColor = .secondaryLabelColor
        audioButton.target = self
        audioButton.action = #selector(audioClicked)
        audioButton.isHidden = true
        lentBadge.contentTintColor = .secondaryLabelColor
        lentBadge.isHidden = true
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .right
        detail.isHidden = true
        doingLabel.lineBreakMode = .byClipping
        doingLabel.isHidden = true
        for view in [icon, label, doingLabel, lentBadge, detail, audioButton] as [NSView] { addSubview(view) }
        if closable { addSubview(closeButton) }
        // The row is the button an assistive app sees, so its icon and title would only read it twice.
        icon.setAccessibilityElement(false)
        label.setAccessibilityElement(false)
        doingLabel.setAccessibilityElement(false)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    // Said instead of the title, for a row whose mark says more than the title does.
    var spoken: String?
    private var waits: String?
    override func accessibilityLabel() -> String? { spoken ?? [label.stringValue, waits].compactMap(\.self).joined(separator: ", ") }
    override func isAccessibilitySelected() -> Bool { selected || picked }
    override func accessibilityPerformPress() -> Bool { onPress?() ?? false }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var title: String { label.stringValue }
    var doingShown: String? { doingLabel.isHidden ? nil : doingLabel.stringValue }
    var detailShown: String? { detail.isHidden ? nil : detail.stringValue }
    var titleFades: Bool { label.fades }
    var titleShows: Bool { label.frame.width > 0 }
    var titleRings: Bool { label.focusRingType != .none }
    var titleRect: NSRect {
        let width = min(label.frame.width, ceil(label.attributedStringValue.size().width) + 4)
        return NSRect(x: label.frame.minX, y: bounds.minY, width: max(width, 0), height: bounds.height)
    }
    private var givenTip: String?

    func set(title: String, tip: String? = nil, icon image: NSImage?, selected: Bool) {
        // A refresh mid-edit would wipe what the user typed, so the label waits until the rename ends.
        if !renaming { label.stringValue = title.isEmpty ? "Untitled" : title }
        givenTip = tip
        showTip()
        let shown = image ?? NSImage.globe
        if icon.image !== shown { icon.image = shown }
        icon.contentTintColor = image == nil ? .secondaryLabelColor : iconTint
        self.selected = selected
        refresh()
    }

    private(set) var folderTint: NSColor?
    private(set) var folderIcon: String?
    private var iconTint: NSColor?

    // set(title:icon:selected:) paints the icon, so a folder's row takes its color and icon before that call.
    func setFolder(_ look: FolderIcon.Look, tint: NSColor?) {
        folderTint = tint
        folderIcon = look.name
        iconTint = look.tints ? FolderIcon.tint(tint) : nil
    }

    // The chevron after a folder's name says whether the folder is open, so the folder icon stays the same for both.
    func setChevron(open: Bool) {
        guard open != chevronOpen else { return }
        if chevron == nil {
            let made = NSImageView()
            made.contentTintColor = .secondaryLabelColor
            made.setAccessibilityElement(false)
            addSubview(made)
            chevron = made
            label.font = .systemFont(ofSize: 13, weight: .semibold)
        }
        chevronOpen = open
        chevron?.image = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        setAccessibilityExpanded(open)
        needsLayout = true
    }

    private func placeShade() {
        RowShade.place(&shade, in: self, radius: ListLayout.rowRadius, raised: raised, pressed: pressed)
    }

    var home: FirstClickButton? { homeButton.flatMap { $0.isHidden ? nil : $0 } }
    var slashShows: Bool { slash.map { !$0.isHidden } ?? false }
    var slashMark: NSView? { slashShows ? slash : nil }

    func setAway(_ away: Bool) {
        guard away != (home != nil) else { return }
        if away, homeButton == nil {
            let button = FirstClickButton(title: "Back to Pinned URL", target: self, action: #selector(homeClicked))
            button.isBordered = false
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageOnly
            button.hoverFill = true
            button.toolTip = button.title
            addSubview(button, positioned: .below, relativeTo: icon)
            let mark = NSTextField(labelWithString: "/")
            mark.font = .systemFont(ofSize: 13)
            mark.textColor = .tertiaryLabelColor
            mark.setAccessibilityElement(false)
            addSubview(mark)
            homeButton = button
            slash = mark
        }
        homeButton?.isHidden = !away
        slash?.isHidden = !away
        needsLayout = true
    }

    func setLent(_ name: String?, acts: Bool, waits: String?) {
        let key = name.map { "\(acts) \(waits ?? "") \($0)" }
        guard key != lentKey else { return }
        lentKey = key
        self.waits = waits
        let badge = TabBadge.lent(name, acts: acts, waits: waits, small: false)
        lentBadge.image = badge.image
        lentBadge.toolTip = badge.tip
        lentBadge.contentTintColor = badge.tint
        guard lentBadge.isHidden != (name == nil) else { return }
        lentBadge.isHidden = name == nil
        needsLayout = true
    }

    func setAudio(_ next: TabAudio?) {
        guard next != audio else { return }
        audio = next
        let badge = TabBadge.audio(next, small: false)
        audioButton.image = badge.image
        audioButton.toolTip = badge.tip
        audioButton.isHidden = next == nil
        needsLayout = true
    }

    func setDetail(_ text: String?, tip: String?) {
        givenTip = tip
        showTip()
        guard text != detailShown else { return }
        detail.isHidden = text == nil
        detail.stringValue = text ?? ""
        needsLayout = true
    }

    // A step eases so the fill creeps instead of jumping, and the first step lands at once since there's nothing to ease from.
    func setProgress(_ fraction: Double?) {
        guard let fraction else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track?.isHidden = true
            CATransaction.commit()
            return
        }
        let shown = track.map { !$0.isHidden } ?? false
        if track == nil, let layer {
            let track = CALayer(), fill = CALayer()
            track.cornerRadius = 1
            fill.cornerRadius = 1
            track.addSublayer(fill)
            layer.addSublayer(track)
            self.track = track
            self.fill = fill
            needsDisplay = true
        }
        progress = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(!shown || Motion.reduced)
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setAnimationTimingFunction(Motion.enterCurve)
        track?.isHidden = false
        placeBar()
        CATransaction.commit()
    }

    // The fill's model width, which is already the step's end while the step eases toward it.
    var filled: Double? {
        guard let track, let fill, !track.isHidden, track.bounds.width > 0 else { return nil }
        return Double(fill.frame.width / track.bounds.width)
    }

    private func placeBar() {
        guard let track, let fill else { return }
        let lead: CGFloat = bounds.width < 120 ? 30 : 34
        track.frame = NSRect(x: lead, y: bounds.height - 5, width: max(bounds.width - lead - 30, 0), height: 2)
        fill.frame = NSRect(x: 0, y: 0, width: track.bounds.width * progress, height: 2)
    }

    // A pinned tab stays in the sidebar when its page closes, so its button is a minus while it has a page and an x once it has none.
    enum Button {
        case close, park, remove

        var symbol: String { self == .park ? "minus" : "xmark" }
        var tip: String? {
            switch self {
            case .close: nil
            case .park: "Close Tab"
            case .remove: "Remove Tab"
            }
        }
    }

    private(set) var button = Button.close

    func setButton(_ next: Button) {
        guard next != button else { return }
        button = next
        closeButton.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: next.tip ?? "Close Tab")
        closeButton.toolTip = next.tip
    }

    // A running download keeps its stop button in view, the way Safari's downloads list does.
    func setClose(_ label: String, always: Bool) {
        guard label != closeButton.toolTip || always != alwaysShowsClose else { return }
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: label)
        closeButton.toolTip = label
        alwaysShowsClose = always
        refresh()
    }

    // The row takes every click except its buttons' and a rename field's, so the list above handles selection and drags.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !leaving, let hit = super.hitTest(point) else { return nil }
        if renaming, hit === label || hit.isDescendant(of: label) { return hit }
        // The button sits under the icon to keep its fill behind it, so its frame decides the hit here.
        if let home, home.frame.contains(convert(point, from: superview)) { return home }
        return [closeButton, audioButton].contains { hit === $0 || hit.isDescendant(of: $0) } ? hit : self
    }

    func beginRename() {
        guard let window, !renaming else { return }
        renaming = true
        showDoing()
        titleBeforeRename = label.stringValue
        label.isEditable = true
        label.cell?.isScrollable = true
        label.delegate = self
        needsLayout = true
        window.makeFirstResponder(label)
    }

    // Return and Escape clear the first responder before reporting, so the end-editing call that follows finds the
    // rename already over.
    private func endRename(keep: Bool, byKey: Bool) {
        guard renaming else { return }
        renaming = false
        showDoing()
        let typed = OneLine.join(label.stringValue)
        if byKey { window?.makeFirstResponder(nil) }
        label.isEditable = false
        label.isSelectable = false
        label.cell?.isScrollable = false
        label.lineBreakMode = .byClipping
        needsLayout = true
        if !keep { label.stringValue = titleBeforeRename }
        onRename?(keep ? typed : nil, byKey)
    }

    // A click on a button leaves focus where it is, so the field would stay open without this.
    func clickEndsRename(_ event: NSEvent) {
        guard renaming, event.window === window, !label.bounds.contains(label.convert(event.locationInWindow, from: nil)) else { return }
        endRename(keep: true, byKey: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): endRename(keep: true, byKey: true)
        case #selector(NSResponder.cancelOperation(_:)): endRename(keep: false, byKey: true)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ note: Notification) {
        endRename(keep: true, byKey: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    override func layout() {
        super.layout()
        closeButton.isHidden = closeHides
        // A split's cell is too narrow to keep room for a hidden X, so its title takes that room until the X shows.
        let narrow = bounds.width < 120
        let lead: CGFloat = narrow ? 30 : 34
        // A split of 4 leaves no room for any title, so a cell shows only its icon, the way Arc's split rows do.
        let iconOnly = bounds.width < 64
        let iconX = iconOnly && closeButton.isHidden ? ((bounds.width - 16) / 2).rounded() : lead - 24
        icon.frame = NSRect(x: iconX, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let height = label.intrinsicContentSize.height
        // A label's intrinsic width leaves out its cell's text inset, so size the detail from its cell or the last letter clips.
        let detailWidth = detail.isHidden ? 0 : ceil(detail.cell?.cellSize.width ?? 0)
        let badges: CGFloat = (lentBadge.isHidden ? 0 : 20) + (audioButton.isHidden ? 0 : 20)
        // Without an X beside it the detail ends near the edge, since the X's room would only leave a hole there.
        let edge: CGFloat = (closeButton.superview == nil || closeCoversDetail) && !detail.isHidden ? 12 : 30
        detail.alphaValue = closeCoversDetail && !closeButton.isHidden ? 0 : 1
        let trailing = (narrow && closeButton.isHidden ? 6 : edge) + badges
        // A split cell keeps its few points for the title, so only a full row shows the slash.
        let mark: CGFloat = home != nil && !narrow ? ceil(slash?.cell?.cellSize.width ?? 0) + 2 : 0
        slash?.isHidden = mark == 0
        let room = bounds.width - lead - mark - trailing - (detail.isHidden ? 0 : detailWidth + 6)
        // Under 24 pt a title shows only a clipped letter or two, so the cell shows its icon alone.
        label.frame = NSRect(x: lead + mark, y: (bounds.height - height) / 2, width: iconOnly || room < 24 ? 0 : room, height: height)
        doingLabel.frame = label.frame
        slash?.frame = NSRect(x: lead - 1, y: label.frame.minY, width: mark, height: height)
        if let chevron {
            // The rename field takes the label's whole frame, so the chevron waits until the name is a label again.
            chevron.isHidden = renaming || label.frame.width == 0
            chevron.frame = NSRect(x: titleRect.maxX + 1, y: (bounds.height - 12) / 2, width: 12, height: 12)
        }
        shade?.frame = bounds.insetBy(dx: -RowShade.reach, dy: -RowShade.reach)
        // The icon and the slash work as one way back, so the button's fill and hit area run to the title.
        let homeFrame = icon.frame.insetBy(dx: -4, dy: -4)
        homeButton?.frame = mark == 0 ? homeFrame : NSRect(x: homeFrame.minX, y: homeFrame.minY, width: lead + mark - homeFrame.minX, height: homeFrame.height)
        showTip()
        detail.frame = NSRect(x: bounds.width - edge - detailWidth, y: (bounds.height - detail.intrinsicContentSize.height) / 2,
                              width: detailWidth, height: detail.intrinsicContentSize.height)
        lentBadge.frame = NSRect(x: bounds.width - 46, y: (bounds.height - 16) / 2, width: 16, height: 16)
        closeButton.frame = NSRect(x: bounds.width - 26, y: (bounds.height - 20) / 2, width: 20, height: 20)
        audioButton.frame = NSRect(x: bounds.width - 30 - badges, y: (bounds.height - 20) / 2, width: 20, height: 20)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeBar()
        CATransaction.commit()
    }

    // A faded or hidden title can't be read in the row, so the whole title shows as the tooltip when nothing else set one.
    private func showTip() {
        let title = givenTip ?? (label.fades || label.frame.width == 0 ? label.stringValue : nil)
        let next = doingShown.map { (givenTip ?? label.stringValue) + "\n" + $0 } ?? title
        if toolTip != next { toolTip = next }
    }

    // Claude's line takes the title's place while Claude works in the tab, since a second line would move every row under it.
    func setDoing(_ line: String?, marked: Bool = true) {
        guard line != doing else { return }
        doing = line
        if let line {
            let font = NSFont.systemFont(ofSize: 13, weight: .medium)
            let text = NSMutableAttributedString(string: marked ? "Claude: " : "", attributes: [.font: font, .foregroundColor: ClaudeMark.clay])
            text.append(NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            doingLabel.attributedStringValue = text
        }
        showDoing()
    }

    private func showDoing() {
        doingLabel.isHidden = doing == nil || renaming
        label.isHidden = !doingLabel.isHidden
        showTip()
    }

    // A cell in a split of 3 has no room for both its title and its X, so the shown tab's cell keeps its title until the pointer comes.
    private var closeHides: Bool { !(hovering || alwaysShowsClose || selected && bounds.width >= 84 && !closeCoversDetail) }

    private func refresh() {
        let hidden = closeHides
        if closeButton.isHidden != hidden {
            closeButton.isHidden = hidden
            needsLayout = true
        }
        label.textColor = dimmed ? .secondaryLabelColor : .labelColor
        placeShade()
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        fill?.backgroundColor = NSColor.controlAccentColor.cgColor
        CATransaction.commit()
        if let lift, target {
            layer?.backgroundColor = (lift.blended(withFraction: 0.25, of: .controlAccentColor) ?? lift).cgColor
            return
        }
        if target {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
            return
        }
        let alpha: CGFloat = (selected || picked ? 0.13 : hovering ? 0.06 : 0) + (pressed ? 0.05 : 0)
        if let lift {
            layer?.backgroundColor = (lift.blended(withFraction: alpha, of: .labelColor) ?? lift).cgColor
            return
        }
        layer?.backgroundColor = raised ? nil : NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }

    @objc private func closeClicked() {
        guard button == .remove else {
            onClose?()
            return
        }
        // A double-click on the minus lands its second click on the x the close left, so only a first click removes.
        if closeButton.clicks < 2 { onRemove?() }
    }
    @objc private func audioClicked() { onAudio?() }
    @objc private func homeClicked() { onHome?() }
}
