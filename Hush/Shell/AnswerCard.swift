import AppKit
import HushCore

// An Ask Claude chat in a panel docked at the right of the page, with a composer for a follow-up. A tab with no chat
// shows what a first question reads, and its composer starts the chat.
@MainActor
final class AnswerCard: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    static let canSendText = "Ask a follow-up"
    static let replayText = "A script takes no follow-ups"
    static let replayRetryText = replayText + ". Use Try again to run it again"
    static let importedText = "This chat was imported, so it can't continue here"
    static let neverStartedText = "Claude never started this chat, so it can't continue"
    static let workingText = "Claude is working"
    static let waitingText = "Claude is waiting for you"
    static let emptyText = "Ask about this page"
    static let askText = "Ask Claude"
    static let tabsText = "Ask about these tabs"
    static let pageLine = "Claude reads the tab beside you, and can act in it when you ask."
    static let tabsLine = "Claude reads these tabs, and can act in them when you ask."
    static let fieldFont = NSFont.systemFont(ofSize: 13)
    // The cell draws its text 2 pt in, so the field's frame starts 2 pt early to line the text up at the card's edge.
    private static let fieldInset: CGFloat = 2
    // One line's height and six lines' height as the field's own cell measures them.
    static let fieldLines: (one: CGFloat, six: CGFloat) = {
        let probe = NSTextFieldCell(textCell: "")
        probe.font = fieldFont
        probe.wraps = true
        let room = NSRect(x: 0, y: 0, width: 200, height: 10_000)
        let one = ceil(probe.cellSize(forBounds: room).height)
        probe.stringValue = String(repeating: "\n", count: 5)
        return (one, ceil(probe.cellSize(forBounds: room).height))
    }()
    let panel = CommandPanel()
    let header = AnswerHeader()
    let field = AskField(string: "")
    let composer = ComposerCard()
    let add = FirstClickButton()
    let send = SendButton()
    let modelMenu = MenuButton()
    let scroll = NSScrollView()
    let text = AnswerText(usingTextLayoutManager: false)
    let jump = JumpButton()
    private let fades = ScrollFades()
    var topFade: EdgeFade { fades.top }
    var bottomFade: EdgeFade { fades.bottom }
    let emptyView = EmptyAsk()
    let history = HistoryMenu()
    let ask = ChatAsk()
    let needsYouCard = NeedsYouCard()
    let workIcon = StatusIcon()
    let chipRow = ChipRow()
    let originNote = OriginNoteView()
    // The ask the chat's own task waits on, when the page card is the place the user answers it.
    var needsYou: NeedsYou?
    // Whether the running turn can send the user to the task's page.
    var pageLink = false
    // The title's history floats over the chat, so the chat under it keeps its place as it was.
    private var waiting = 0
    var run: String?
    // The tab the empty state asks about, or nil while a chat shows.
    private(set) var emptyTab: String?
    var transcript: [ClaudeRun.Turn] = []
    // The question walk Up started in the field, which any edit of the user's ends.
    var recall: QuestionRecall.Recall?
    var live: String?
    var canSend = false
    var account: String?
    var choices: [ClaudeModel.Choice] = []
    var pickedModel: String?
    var effort: String?
    var running = false
    // Whether the chat's own tab is there to take a follow-up, so the field shows only then or while a turn runs.
    private var followUps = true
    var renderedWidth: CGFloat = 0
    var pieces: [(turn: ClaudeRun.Turn, text: NSAttributedString)] = []
    // The work line's fold and the error's details fold stay with their turn, so a streamed update keeps them.
    var openTurns: Set<Int> = []
    var openDetails: Set<Int> = []
    var hoveredTurn: Int?
    var canRetry = false
    var renderedLive: String?
    var renderedSecond: Int?
    var renderedNewest: Int?
    var renderedRetry: Int?
    var dirtyFrom: Int?
    var dirtyThrough: Int?
    var copiedTurn: Int?
    // The one timer the card runs, alive only while its panel shows a running turn's clock.
    var clock: Timer?
    struct TurnShape {
        var frame = NSRect.zero
        var lastLine: NSRect?
        var work: (text: String, frame: NSRect, open: Bool, page: NSRect?) = ("", .zero, false, nil)
        var sources: [(host: String, frame: NSRect)] = []
        var actions: (frame: NSRect, copy: NSRect?, retry: NSRect?, label: String?, copied: Bool)?
        var actionsShown = false
        var failure: (plain: String, hint: String, detailsOpen: Bool, details: NSRect, retry: NSRect?)?
    }
    var codeBars: [CodeBar] = []
    private(set) var jumpShown = false
    private var jumpQueued = false
    // The jump button shows while this is off. It can change mid layout and the button's grow lays out its superview, so the
    // button waits a turn.
    private(set) var following = true {
        didSet {
            guard following != oldValue, !jumpQueued else { return }
            jumpQueued = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.jumpQueued = false
                    self?.showJump()
                }
            }
        }
    }
    // Content that stays on screen eases in and out instead of taking the entrance curve.
    private lazy var trip = Motion.Dock(name: "answerCard.scroll", host: self, shown: 0, kind: "scroll", curve: .init(0.645, 0.045, 0.355, 1))
    var jumping: Bool { trip.running }
    private var placing = false
    private var laying = false
    private var laid = (text: NSSize.zero, clip: NSSize.zero)
    var onSend: ((String) -> Void)?
    var onLink: ((URL) -> Void)?
    var onPickModel: ((String?) -> Void)?
    var onPickEffort: ((String?) -> Void)?
    var onDraft: (() -> Void)?
    var onAddTab: (() -> Void)?
    var onOriginNote: (() -> Void)? {
        didSet { originNote.onButton = onOriginNote }
    }
    var onClose: (() -> Void)? {
        didSet { header.onClose = onClose }
    }
    var onAskAnswer: ((Bool) -> Void)? {
        didSet { ask.onAnswer = onAskAnswer }
    }
    var onNewChat: (() -> Void)? {
        didSet { header.onNewChat = onNewChat }
    }
    var onHistory: (() -> Void)? {
        didSet { header.onHistory = onHistory }
    }
    var onHistoryClose: (() -> Void)?
    var onClearChats: (() -> Void)?
    var onOpenChat: ((String) -> Void)?
    var onLeave: (() -> Void)?
    var onStop: (() -> Void)? {
        didSet { send.onStop = onStop }
    }
    var onRetry: (() -> Void)?
    var onShowPage: (() -> Void)?
    var onNeedsDone: (() -> Void)?
    var onNeedsCancel: (() -> Void)?
    var onNeedsShowPage: (() -> Void)?
    init() {
        super.init(frame: .zero)
        isHidden = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.fieldFont
        field.lineBreakMode = .byWordWrapping
        field.cell?.isScrollable = false
        field.cell?.wraps = true
        field.delegate = self
        field.onText = { [weak self] in
            guard let self else { return }
            self.needsLayout = true
            self.showSend()
        }
        add.bare("plus", "Add Tab to Chat", point: 12, weight: .medium)
        add.target = self
        add.action = #selector(addTab)
        send.onSend = { [weak self] in self?.sendTyped() }
        modelMenu.bare = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.textContainer?.replaceLayoutManager(text.rows)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        // The text starts 24 pt in, like the header's title and the composer's text: the inset's 19 plus the line's 5.
        text.textContainerInset = NSSize(width: 19, height: 14)
        text.delegate = self
        // Only the cursor: an answer's own links are painted in the Markdown, so the muted thread lines stay muted.
        text.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        text.onPointer = { [weak self] index in self?.pointer(at: index) }
        // The panel sits beside the page, so it takes the card's corners and drops the floating shadow.
        panel.layer?.shadowOpacity = 0
        panel.layer?.cornerRadius = 10
        panel.layer?.masksToBounds = true
        fades.color = { [weak self] in CommandPanel.washColor(self?.panel.spaceTint) }
        emptyView.isHidden = true
        for view in [scroll, emptyView, jump, ask, originNote, composer] as [NSView] { panel.addSubview(view) }
        for view in [chipRow, field, add, modelMenu, send] as [NSView] { composer.addSubview(view) }
        needsYouCard.isHidden = true
        text.addSubview(needsYouCard)
        workIcon.image = Self.mark(.running)
        workIcon.isHidden = true
        text.addSubview(workIcon)
        needsYouCard.onDone = { [weak self] in self?.onNeedsDone?() }
        needsYouCard.onCancel = { [weak self] in self?.onNeedsCancel?() }
        needsYouCard.onShowPage = { [weak self] in self?.onNeedsShowPage?() }
        // The panel brings a divider of its own, so the composer card hides it.
        panel.divider.isHidden = true
        panel.addSubview(header)
        panel.addSubview(history)
        addSubview(panel)
        history.onClear = { [weak self] in self?.onClearChats?() }
        history.onClose = { [weak self] in self?.onHistoryClose?() }
        history.onOpen = { [weak self] name in self?.onOpenChat?(name) }
        history.onResize = { [weak self] in
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }
        jump.target = self
        jump.action = #selector(jumpToEnd)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipMoved), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(textResized), name: NSView.frameDidChangeNotification, object: text)
        // A hidden app stops the clock, so coming back has to arm it again.
        NotificationCenter.default.addObserver(self, selector: #selector(appShown), name: NSApplication.didUnhideNotification,
                                               object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidHide() {
        super.viewDidHide()
        armClock()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        armClock()
    }

    func show(_ run: ClaudeRuns.Run, row: SidebarAgent, canSend: Bool, account: String?, need: NeedsYou? = nil, pageLink: Bool = false,
              note: OriginNote? = nil) {
        if self.run != run.name { clearThread() }
        self.run = run.name
        emptyTab = nil
        emptyView.isHidden = true
        scroll.isHidden = false
        field.stringValue = ""
        recall = nil
        follow()
        update(run, row: row, canSend: canSend, account: account, need: need, pageLink: pageLink, note: note)
    }

    // A title update shows the same tab again, so only a move to another tab or from a chat empties the field.
    func showEmpty(tab: String?, title: String?, account: String?, pick: String?, effort: String?) {
        if run != nil || emptyTab != tab {
            field.stringValue = ""
            recall = nil
        }
        run = nil
        transcript = []
        live = nil
        canSend = true
        running = false
        followUps = true
        canRetry = false
        clearThread()
        follow()
        needsYou = nil
        needsYouCard.isHidden = true
        pageLink = false
        originNote.show(nil)
        emptyTab = tab
        header.showEmpty(waiting: waiting)
        text.textStorage?.setAttributedString(NSAttributedString())
        scroll.isHidden = true
        emptyView.show(tabs: chipRow.views.count, page: title != nil)
        emptyView.isHidden = false
        field.isHidden = false
        field.isEnabled = true
        field.placeholderString = chipRow.views.count > 1 ? Self.tabsText : title == nil ? Self.askText : Self.emptyText
        self.account = account
        showModels(pick: pick, effort: effort, open: true)
        showSend()
        needsLayout = true
        layoutSubtreeIfNeeded()
        showJump()
    }

    // The title's history floats under the header and reads the chats as they are now, so a change under it lands at once.
    func showHistory(_ items: [ChatHistory.Item], menuFor: ((String) -> NSMenu?)?, clearable: Bool, open: Bool, waiting: Int, fades: Bool) {
        self.waiting = waiting
        let fresh = history.show(items, menuFor: menuFor, clearable: clearable, open: open)
        if open {
            needsLayout = true
            layoutSubtreeIfNeeded()
            if fresh, fades { history.grow() }
        }
    }

    func fadeIn() {
        Motion.enter(panel, name: "answerCard", scale: nil, duration: 0.15)
    }

    // A streamed answer redraws every 50 ms, so the card follows its end only until the user scrolls away, or a new turn starts.
    func update(_ run: ClaudeRuns.Run, row: SidebarAgent, canSend: Bool, account: String?, need: NeedsYou? = nil, pageLink: Bool = false,
                note: OriginNote? = nil) {
        guard run.name == self.run else { return }
        originNote.show(note)
        let next = run.model.transcript
        // A repeat drops its oldest turns at the limit, so folds keyed by index would land on other turns.
        if !transcript.isEmpty, !next.isEmpty, transcript.first != next.first { clearThread() }
        if next.count != transcript.count { follow() }
        self.account = account
        transcript = next
        let lastTurnChanged = need != needsYou || pageLink != self.pageLink
        needsYou = need
        if let need { needsYouCard.show(need) }
        needsYouCard.isHidden = need == nil
        self.pageLink = pageLink
        if lastTurnChanged, !transcript.isEmpty {
            let last = transcript.count - 1
            dirtyFrom = min(dirtyFrom ?? last, last)
            dirtyThrough = max(dirtyThrough ?? last, last)
        }
        live = run.model.state == .running ? run.model.live : nil
        self.canSend = canSend
        let isRunning = run.model.state == .running
        running = isRunning
        let continues = row.run?.followUps == true
        let last = max(0, transcript.count - 1)
        if continues != followUps, !transcript.isEmpty {
            dirtyFrom = min(dirtyFrom ?? last, last)
            dirtyThrough = max(dirtyThrough ?? last, last)
        }
        canRetry = row.run?.canRetry == true
        followUps = continues
        header.show(status: row.status, title: run.shownTitle, waiting: waiting)
        renderText()
        // A chat that can't take a follow-up says why in its field, except one whose tab closed while no page shows, which has no field.
        let canContinue = row.run?.imported != true && !run.model.replays && run.model.session != nil
        field.isHidden = !isRunning && !followUps && canContinue
        field.isEnabled = canSend
        let waiting = isRunning && (row.ask != nil || row.wantsOK || row.waiting)
        field.placeholderString = canSend ? Self.canSendText : isRunning ? (waiting ? Self.waitingText : Self.workingText)
            : row.run?.imported == true ? Self.importedText : run.model.replays ? (canRetry ? Self.replayRetryText : Self.replayText)
            : run.model.session == nil ? Self.neverStartedText : Self.canSendText
        // A replay has no model, and the picker sits on the composer, which a replay never shows.
        showModels(pick: run.pick, effort: run.effort, open: (canSend || isRunning) && !run.model.replays)
        showSend()
        needsLayout = true
        layoutSubtreeIfNeeded()
        showJump()
        armClock()
    }

    private func follow() {
        trip.set(0)
        following = true
    }

    // Opened steps grow down past the end, and following them there would pull the line the user clicked out of view.
    func stay() {
        trip.set(0)
        following = false
    }

    // Rounding can leave the text a fraction of a point past the edge, so the end gives up to 1 pt.
    var atEnd: Bool { scroll.documentVisibleRect.maxY > text.frame.height - 1 }
    private var end: CGFloat { max(0, text.frame.height - scroll.contentView.bounds.height) }
    private var sizes: (text: NSSize, clip: NSSize) { (text.frame.size, scroll.contentView.frame.size) }

    // Every scroll the card makes goes through here, so clipMoved can tell it from the user's.
    private func place(_ top: CGFloat) {
        placing = true
        defer { placing = false }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(top, end)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // AppKit's live scroll notices leave out keys, a selection drag and VoiceOver, so any move that neither place nor a new
    // size made counts as the user's.
    @objc private func clipMoved() {
        placeFades()
        text.needsLayout = true
        guard !placing, laid == sizes else { return }
        trip.set(0)
        following = atEnd
    }

    // The running clock's words can wrap the text to a new height with no layout of the card, so the card asks for one.
    @objc private func textResized() {
        if !laying { needsLayout = true }
    }

    private func settle() {
        laid = sizes
        if atEnd { following = true } else if following, !jumping { place(end) }
    }

    var scrollerOverFades: Bool { fades.isOver(scroll) }

    // The text can sit a fraction of a point past an edge from rounding, so a strip shows once a full point runs past it.
    private func placeFades() { fades.place(in: scroll, documentHeight: text.frame.height, threshold: 1) }

    private func showJump(grows: Bool = true) {
        let want = !isHidden && !following
        guard want != jumpShown else { return }
        jumpShown = want
        if want {
            jump.isHidden = false
            jump.alphaValue = 1
            if grows { Motion.enter(jump, name: "answerCard.jump", scale: 0.9, duration: 0.15) }
        } else {
            // The button may come back before its fade ends, so the fade hides it only if it is still unwanted.
            Motion.exit(jump, name: "answerCard.jump", duration: 0.1) { [weak self] in
                guard let self, !self.jumpShown else { return }
                self.jump.isHidden = true
                self.jump.alphaValue = 1
            }
        }
    }

    // Text can arrive during the scroll, so each step aims at where the end is by then.
    @objc private func jumpToEnd() {
        follow()
        showJump()
        guard !Motion.reduced else { return place(end) }
        let from = scroll.contentView.bounds.minY
        trip.onStep = { [weak self] share in
            guard let self else { return }
            self.place(from + (self.end - from) * share)
        }
        trip.move(to: 1, full: 0.3)
    }

    func stepJump() { trip.step() }

    func showAsk(_ shown: ClaudeAsk?, fades: Bool) {
        guard shown != ask.shown else { return }
        ask.show(shown)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if fades, shown != nil { Motion.enter(ask, name: "answerCard.ask", scale: nil, duration: 0.15) }
    }

    func reset() {
        run = nil
        emptyTab = nil
        running = false
        needsYou = nil
        pageLink = false
        needsYouCard.isHidden = true
        history.show([], menuFor: nil, clearable: false, open: false)
        clock?.invalidate()
        clock = nil
        followUps = false
        canRetry = false
        canSend = false
        field.stringValue = ""
        recall = nil
        follow()
        jumpShown = false
        jump.isHidden = true
        jump.alphaValue = 1
    }

    // A nil scroll means the end, so a chat that grew while its tab was away still shows its newest text.
    struct Kept {
        let draft: String
        let scroll: CGFloat?
    }

    var kept: Kept { Kept(draft: field.stringValue, scroll: run == nil || following ? nil : scroll.contentView.bounds.minY) }

    // A tab switch brings the place back at once, so the jump button shows without its grow.
    func restore(_ kept: Kept) {
        field.stringValue = kept.draft
        if let top = kept.scroll {
            trip.set(0)
            place(top)
            following = atEnd
        }
        showJump(grows: false)
    }

    override func layout() {
        laying = true
        defer { laying = false }
        super.layout()
        let width = bounds.width
        panel.frame = bounds
        let top = AnswerHeader.height
        let menuWidth = min(HistoryMenu.width, max(0, width - HistoryMenu.side * 2))
        let limit = max(0, bounds.height * 0.7)
        history.frame = NSRect(x: HistoryMenu.side, y: top, width: menuWidth, height: history.height(limit: limit))
        let askWidth = width - 2 * ChatAsk.inset
        let askHeight = ask.isHidden ? 0 : ask.height(for: askWidth)
        // The chips belong to the question, so they show whenever the field does and no chip added later moves the answer.
        chipRow.isHidden = field.isHidden || !followUps || chipRow.views.isEmpty
        composer.isHidden = field.isHidden
        let inner = width - 2 * ComposerCard.inset
        let content = inner - 2 * ComposerCard.pad
        let fieldWidth = content + Self.fieldInset
        let fieldHeight = fieldHeight(width: fieldWidth)
        let band = chipRow.isHidden ? 0 : ChipRow.height + ComposerCard.gap
        let cardHeight = ComposerCard.pad + band + fieldHeight + ComposerCard.gap + ComposerCard.toolbar + ComposerCard.pad
        let noteWidth = width - 2 * OriginNoteView.inset
        let noteHeight = originNote.isHidden ? 0 : originNote.height(for: noteWidth)
        let composerBlock = field.isHidden ? 0 : cardHeight + ComposerCard.inset
        let below = (ask.isHidden ? 0 : askHeight + ChatAsk.inset) + noteHeight + composerBlock
        let textHeight = max(0, bounds.height - top - below)
        header.frame = NSRect(x: 0, y: 0, width: width, height: AnswerHeader.height)
        scroll.frame = NSRect(x: 0, y: top, width: width, height: textHeight)
        emptyView.frame = scroll.frame
        text.frame.size.width = scroll.contentSize.width
        if let container = text.textContainer, container.size.width - 2 * container.lineFragmentPadding != renderedWidth { renderText() }
        if let manager = text.layoutManager, let container = text.textContainer { manager.ensureLayout(for: container) }
        settle()
        placeCodeBars()
        placeNeedsYou()
        placeWorkIcon()
        placeFades()
        jump.frame = NSRect(x: (width - JumpButton.size) / 2, y: top + textHeight - JumpButton.size - 12, width: JumpButton.size,
                            height: JumpButton.size)
        ask.frame = NSRect(x: ChatAsk.inset, y: top + textHeight, width: askWidth, height: askHeight)
        originNote.frame = NSRect(x: OriginNoteView.inset, y: bounds.height - composerBlock - noteHeight, width: noteWidth, height: noteHeight)
        composer.frame = NSRect(x: ComposerCard.inset, y: bounds.height - ComposerCard.inset - cardHeight, width: inner, height: cardHeight)
        var y = ComposerCard.pad
        if !chipRow.isHidden {
            chipRow.frame = NSRect(x: ComposerCard.pad, y: y, width: content, height: ChipRow.height)
            y += ChipRow.height + ComposerCard.gap
        }
        field.frame = NSRect(x: ComposerCard.pad - Self.fieldInset, y: y, width: fieldWidth, height: fieldHeight)
        let row = y + fieldHeight + ComposerCard.gap + (ComposerCard.toolbar - SendButton.size) / 2
        // The plus is bare, so its box reaches 8 pt past the content edge to keep its icon's fill room on both sides.
        add.frame = NSRect(x: 16 - ComposerCard.inset, y: row, width: SendButton.size, height: SendButton.size)
        send.frame = NSRect(x: ComposerCard.pad + content - SendButton.size, y: row, width: SendButton.size, height: SendButton.size)
        // The picker keeps to the toolbar's right end, before the send button, so a growing field never moves it.
        let picker = modelMenu.intrinsicContentSize
        let pickerWidth = modelMenu.isHidden ? 0 : min(ceil(picker.width), max(0, send.frame.minX - 16 - add.frame.maxX))
        modelMenu.frame = NSRect(x: send.frame.minX - 8 - pickerWidth, y: y + fieldHeight + ComposerCard.gap + (ComposerCard.toolbar - picker.height) / 2,
                                 width: pickerWidth, height: picker.height)
    }

}
