import AppKit
import HushCore

// A link should follow on the first click even while Hush is in the background, so the text takes first mouse.
final class AnswerText: NSTextView {
    // The character under the pointer, so the card can show the turn's action row only while the user reads there.
    var onPointer: ((Int?) -> Void)?
    let rows = RowLayout()
    private var pointerInWindow: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The chat can move under a still pointer in the middle of a text edit, so the turn under it is found again in the next layout.
    override func layout() {
        super.layout()
        pointer(pointerInWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        pointer(nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointer(event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { pointer(nil) }

    func pointer(_ inWindow: NSPoint?) {
        pointerInWindow = inWindow
        guard let inWindow, !isHiddenOrHasHiddenAncestor else { onPointer?(nil); return }
        let point = convert(inWindow, from: nil)
        guard visibleRect.contains(point), let storage = textStorage, storage.length > 0 else { onPointer?(nil); return }
        onPointer?(characterIndexForInsertion(at: point))
    }

    // An attachment's own action runs on the press, and only when the press lands on the glyph itself.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        guard let storage = textStorage, storage.length > 0 else { return super.mouseDown(with: event) }
        for at in [index, index - 1] where at >= 0 && at < storage.length && !rows.hides(at) {
            guard let attachment = storage.attribute(.attachment, at: at, effectiveRange: nil) as? LinkAttachment,
                  let action = attachment.action else { continue }
            if rect(for: NSRange(location: at, length: 1))?.contains(point) == true {
                action()
                return
            }
        }
        super.mouseDown(with: event)
        // AppKit takes a selection drag's moves for itself, so the pointer's place comes from the release that ended it.
        if let last = NSApp.currentEvent, last.type == .leftMouseUp { pointer(last.locationInWindow) }
    }

    // An action row is a control that comes and goes with the pointer, so a copy, a drag or a service gets the text without it.
    override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let words = selectionWithoutRows() else { return super.writeSelection(to: board, types: types) }
        guard words.selectedRange().length > 0 else { return false }
        return words.writeSelection(to: board, types: types)
    }

    private func selectionWithoutRows() -> NSTextView? {
        guard let storage = textStorage else { return nil }
        let words = NSMutableAttributedString()
        var ranges: [NSValue] = [], found = false
        for range in selectedRanges.map(\.rangeValue) {
            let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            var rows: [NSRange] = []
            part.enumerateAttribute(AnswerCard.actionsLineKey, in: NSRange(location: 0, length: part.length)) { value, row, _ in
                if value != nil { rows.append(row) }
            }
            found = found || !rows.isEmpty
            for row in rows.reversed() {
                let last = NSMaxRange(row) == part.length
                let start = last ? max(0, row.location - 1) : row.location
                part.deleteCharacters(in: NSRange(location: start, length: (last ? part.length : NSMaxRange(row) + 1) - start))
            }
            guard part.length > 0 else { continue }
            ranges.append(NSValue(range: NSRange(location: words.length, length: part.length)))
            words.append(part)
            // Selected ranges that touch become one, so a newline keeps them apart.
            words.append(NSAttributedString(string: "\n"))
        }
        guard found else { return nil }
        let view = NSTextView(usingTextLayoutManager: false)
        view.textStorage?.setAttributedString(words)
        view.selectedRanges = ranges.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : ranges
        return view
    }

    // A selection that starts or ends inside the line takes in the whole new one, since the old characters are gone.
    func replace(_ line: NSRange, with fresh: NSAttributedString) {
        let end = NSMaxRange(line), grown = fresh.length - line.length
        let kept = selectedRanges.map(\.rangeValue).map { range in
            let from = range.location >= end ? range.location + grown : min(range.location, line.location)
            guard range.length > 0 else { return NSValue(range: NSRange(location: from, length: 0)) }
            let to = NSMaxRange(range) <= line.location ? NSMaxRange(range) : max(NSMaxRange(range), end) + grown
            return NSValue(range: NSRange(location: from, length: to - from))
        }
        textStorage?.replaceCharacters(in: line, with: fresh)
        if selectedRanges != kept { selectedRanges = kept }
    }

    func rect(for range: NSRange) -> NSRect? {
        guard let manager = layoutManager, let container = textContainer else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}

// A text edit lays the whole chat out again, so a row that hides keeps its characters and only its drawing is left out.
final class RowLayout: NSLayoutManager {
    var shown: Set<Int> = []
    private(set) var edits = 0

    func hides(_ at: Int) -> Bool {
        guard let turn = textStorage?.attribute(AnswerCard.actionsLineKey, at: at, effectiveRange: nil) as? Int else { return false }
        return !shown.contains(turn)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        let range = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        textStorage?.enumerateAttribute(AnswerCard.actionsLineKey, in: range) { _, run, _ in
            guard !hides(run.location) else { return }
            super.drawGlyphs(forGlyphRange: glyphRange(forCharacterRange: run, actualCharacterRange: nil), at: origin)
        }
    }

    override func processEditing(for storage: NSTextStorage, edited: NSTextStorageEditActions, range: NSRange, changeInLength: Int,
                                 invalidatedRange: NSRange) {
        edits += 1
        super.processEditing(for: storage, edited: edited, range: range, changeInLength: changeInLength, invalidatedRange: invalidatedRange)
    }
}

// NSTextView doesn't route an attachment's click to a link, so each icon runs its own action instead.
final class LinkAttachment: NSTextAttachment {
    var action: (() -> Void)?

    init(image: NSImage) {
        super.init(data: nil, ofType: nil)
        self.image = image
        bounds = NSRect(x: 0, y: -3, width: image.size.width, height: image.size.height)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

extension AnswerCard {
    // A streamed answer changes only its own turn, so the turns before it keep their text and layout.
    // Table columns are sized to the text's width, so every turn renders again when the card's width changes.
    func renderText() {
        guard let container = text.textContainer, let storage = text.textStorage else { return }
        let width = container.size.width - 2 * container.lineFragmentPadding
        let fits = pieceStart(pieces.count) == storage.length
        if width != renderedWidth || !fits {
            pieces = []
            dirtyFrom = nil
            dirtyThrough = nil
        }
        renderedWidth = width
        var kept = 0
        while kept < min(pieces.count, transcript.count), pieces[kept].turn == transcript[kept] { kept += 1 }
        var through = transcript.count - 1
        if let at = dirtyFrom {
            kept = min(kept, at)
            through = min(through, max(at, dirtyThrough ?? at))
        }
        dirtyFrom = nil
        dirtyThrough = nil
        // The clock on a running turn moves on its own, so its piece renders again when the second or the live step changes.
        let second = transcript.last.flatMap { $0.state == .running ? Int($0.worked ?? 0) : nil }
        if transcript.last?.state == .running, live != renderedLive || second != renderedSecond {
            kept = min(kept, transcript.count - 1)
            through = transcript.count - 1
        }
        renderedLive = live
        renderedSecond = second
        renderedNewest = transcript.lastIndex { $0.state != .running }
        showRows()
        // A retry appears once claude exits and goes with the tab or a newer question, so both turns change for it.
        // A failed turn holds its retry in its own text, so only that one renders again as a whole.
        let retry = canRetry ? transcript.indices.last : nil
        let moved = renderedRetry == retry ? [] : [renderedRetry, retry].compactMap { $0 }
        renderedRetry = retry
        let same = kept
        for turn in moved {
            if turn < same, transcript[turn].state != .failed {
                redrawActions(turn)
            } else {
                kept = min(kept, turn)
                through = max(through, turn)
            }
        }
        text.needsLayout = true
        guard !fits || kept < pieces.count || kept < transcript.count else { return }
        let start = pieceStart(kept)
        // The pieces after the changed ones hold still, so only their place in the text moves.
        let oldEnd = min(through + 1, pieces.count)
        let oldMiddle = kept < oldEnd ? pieces[kept..<oldEnd].reduce(0) { $0 + $1.text.length } : storage.length - start
        var fresh: [(turn: ClaudeRun.Turn, text: NSAttributedString)] = []
        let middle = NSMutableAttributedString()
        for index in kept..<max(kept, through + 1) where index < transcript.count {
            let before = index == 0 ? nil : index - 1 >= kept ? fresh.last?.text : pieces[index - 1].text
            let piece = render(transcript[index], index: index, after: before, width: width)
            fresh.append((transcript[index], piece))
            middle.append(piece)
        }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: min(oldMiddle, storage.length - start)), with: middle)
        storage.endEditing()
        let tail = through + 1 < pieces.count ? Array(pieces[(through + 1)...]) : []
        pieces = Array(pieces[..<min(kept, pieces.count)]) + fresh + tail
    }

    // A new chat starts folded, and a repeat that drops its oldest turns drops their folds too.
    func clearThread() {
        openTurns = []
        openDetails = []
        hoveredTurn = nil
        copiedTurn = nil
        pieces = []
        dirtyFrom = nil
        dirtyThrough = nil
        renderedLive = nil
        renderedSecond = nil
        renderedNewest = nil
        renderedRetry = nil
    }

    // The clock reads while its turn runs and the panel shows it, and stops the moment either changes.
    func armClock() {
        let shown = !isHiddenOrHasHiddenAncestor && !text.isHiddenOrHasHiddenAncestor && window?.isVisible == true
            && !NSApp.isHidden && window?.isMiniaturized != true
        let need = shown && running && transcript.last?.state == .running
        if need {
            guard clock == nil else { return }
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.clockTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            clock = timer
        } else {
            clock?.invalidate()
            clock = nil
        }
    }

    @objc func appShown() { armClock() }

    func clockTick() {
        guard !isHiddenOrHasHiddenAncestor, !text.isHiddenOrHasHiddenAncestor, window?.isVisible == true,
              !NSApp.isHidden, window?.isMiniaturized != true, transcript.last?.state == .running else {
            armClock()
            return
        }
        tickWorkLine()
    }

    // Only the work line's words change with the second, so the rest of the turn keeps its text and layout.
    func tickWorkLine() {
        guard let last = transcript.last, last.state == .running, let storage = text.textStorage,
              pieces.count == transcript.count, let index = transcript.indices.last else { return }
        let piece = pieces[index].text
        var work = NSRange(location: NSNotFound, length: 0)
        piece.enumerateAttribute(Self.workKey, in: NSRange(location: 0, length: piece.length)) { value, range, _ in
            if (value as? NSNumber)?.intValue == index { work = range }
        }
        guard work.location != NSNotFound, work.length > 2 else { return }
        let now = workText(last)
        guard now != (piece.attribute(Self.workTextKey, at: work.location, effectiveRange: nil) as? String) else { return }
        // The line is the mark, a space, then the words.
        let words = NSRange(location: work.location + 2, length: work.length - 2)
        let start = pieceStart(index) + words.location
        let stored = NSRange(location: start, length: min(words.length, storage.length - start))
        let attributes = piece.attributes(at: words.location, effectiveRange: nil)
        let whole = NSRange(location: start - 2, length: (now as NSString).length + 2)
        storage.beginEditing()
        storage.replaceCharacters(in: stored, with: now)
        storage.addAttributes(attributes.merging([Self.workTextKey: now]) { $1 },
                              range: NSRange(location: start, length: (now as NSString).length))
        storage.addAttribute(Self.workTextKey, value: now, range: whole)
        storage.endEditing()
        let updated = NSMutableAttributedString(attributedString: piece)
        updated.replaceCharacters(in: words, with: now)
        updated.addAttribute(Self.workTextKey, value: now,
                             range: NSRange(location: work.location, length: (now as NSString).length + 2))
        pieces[index].text = updated
        renderedSecond = Int(last.worked ?? 0)
    }

    // Each link's frame in the text view, so a test can click one.
    func links() -> [(url: URL, frame: NSRect)] {
        guard let storage = text.textStorage else { return [] }
        var found: [(URL, NSRect)] = []
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let url = value as? URL ?? (value as? String).flatMap(URL.init(string:)), url.scheme != "hush-ask" else { return }
            found.append((url, text.rect(for: range) ?? .zero))
        }
        return found
    }

    // Each table cell's row, column, box in the text view and edges that draw a line, so a test can see the grid.
    func cells() -> [(row: Int, column: Int, frame: NSRect, lines: [String])] {
        guard let storage = text.textStorage, let manager = text.layoutManager else { return [] }
        var found: [(Int, Int, NSRect, [String])] = []
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = manager.boundsRect(for: block, glyphRange: glyphs)
            let lines = [(NSRectEdge.minY, "top"), (.maxY, "bottom"), (.minX, "left"), (.maxX, "right")]
                .filter { block.width(for: .border, edge: $0.0) > 0 }.map(\.1)
            found.append((block.startingRow, block.startingColumn, rect.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y), lines))
        }
        return found
    }

    // Each code, quote and question block's kind and box in the text view, so a test can see the panels and bubbles.
    func boxes() -> [(kind: String, frame: NSRect, range: NSRange)] {
        guard let storage = text.textStorage, let manager = text.layoutManager else { return [] }
        var found: [(String, NSRect, NSRange)] = []
        let origin = text.textContainerOrigin
        let string = storage.string as NSString
        storage.enumerateAttribute(Self.boxKey, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
            guard let kind = value as? String else { return }
            var at = run.location
            while at < NSMaxRange(run) {
                var start = 0, end = 0, contentEnd = 0
                string.getParagraphStart(&start, end: &end, contentsEnd: &contentEnd, for: NSRange(location: at, length: 0))
                at = max(end, at + 1)
                guard let block = (storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first
                else { continue }
                let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
                var rect = manager.boundsRect(for: block, glyphRange: glyphs)
                let top = block.width(for: .margin, edge: .minY), left = block.width(for: .margin, edge: .minX)
                rect.origin.y += top
                rect.size.height -= top + block.width(for: .margin, edge: .maxY)
                rect.origin.x += left
                rect.size.width -= left + block.width(for: .margin, edge: .maxX)
                found.append((kind, rect.offsetBy(dx: origin.x, dy: origin.y), NSRange(location: start, length: contentEnd - start)))
            }
        }
        return found
    }

    // The work icon and the ask's room live only in the newest turn, so their scans start at its piece.
    var newestPiece: NSRange {
        let length = text.textStorage?.length ?? 0
        guard pieces.count == transcript.count, let last = pieces.last else { return NSRange(location: 0, length: length) }
        let start = max(0, length - last.text.length)
        return NSRange(location: start, length: length - start)
    }

    func placeWorkIcon() {
        var at: Int?
        if transcript.last?.state == .running, let storage = text.textStorage {
            let last = transcript.count - 1
            storage.enumerateAttribute(Self.workKey, in: newestPiece) { value, range, _ in
                if at == nil, (value as? NSNumber)?.intValue == last { at = range.location }
            }
        }
        guard let at, let box = text.rect(for: NSRange(location: at, length: 1)) else {
            workIcon.isHidden = true
            workIcon.spins = false
            return
        }
        let size = workIcon.image?.size ?? box.size
        workIcon.frame = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        workIcon.isHidden = false
        workIcon.spins = needsYou == nil
    }

    // The spacer paragraph holds the card's place, so the card draws over it and the answer keeps its own room.
    func placeNeedsYou() {
        guard let need = needsYou, let storage = text.textStorage else {
            needsYouCard.isHidden = true
            return
        }
        var range: NSRange?
        storage.enumerateAttribute(Self.needsKey, in: newestPiece) { value, found, _ in
            if value != nil { range = found }
        }
        guard let range, let box = text.rect(for: range) else {
            needsYouCard.isHidden = true
            return
        }
        let width = max(0, text.frame.width - 2 * text.textContainerOrigin.x)
        let height = NeedsYouCard.height(need, width: width)
        needsYouCard.show(need)
        needsYouCard.isHidden = false
        needsYouCard.frame = NSRect(x: text.textContainerOrigin.x, y: box.minY + 4, width: width, height: height)
    }

    // A new bar would lose its "Copied" title on a re-render, so bars are reused by index.
    func placeCodeBars() {
        guard let storage = text.textStorage else { return }
        let codes = boxes().filter { $0.kind == Box.code.rawValue }
        while codeBars.count > codes.count { codeBars.removeLast().removeFromSuperview() }
        while codeBars.count < codes.count {
            let bar = CodeBar()
            text.addSubview(bar)
            codeBars.append(bar)
        }
        for (bar, box) in zip(codeBars, codes) {
            let code = (storage.string as NSString).substring(with: box.range).replacingOccurrences(of: "\u{2028}", with: "\n")
            bar.show(code: code, language: storage.attribute(Self.languageKey, at: box.range.location, effectiveRange: nil) as? String,
                     range: box.range)
            bar.frame = NSRect(x: box.frame.minX, y: box.frame.minY, width: box.frame.width, height: CodeBar.height)
        }
    }

    // The changed turn and the one after it render again, since the next turn's leading newline comes from it.
    func invalidate(from index: Int, through: Int? = nil) {
        guard !transcript.isEmpty else { return }
        let last = transcript.count - 1
        let from = min(max(0, index), last)
        let to = min(max(from, through ?? from), last)
        dirtyFrom = min(dirtyFrom ?? from, from)
        dirtyThrough = max(dirtyThrough ?? to, to)
        renderText()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // The pointer's character index names the turn under it, so an older turn shows its action row only while the user reads there.
    // A piece opens with the previous turn's newline, so a point on it belongs to the turn before.
    func pointer(at index: Int?) {
        var found: Int?
        if let index, index >= 0, let at = enclosingTurn(index) {
            found = index == pieceStart(at) && at > 0 ? at - 1 : at
        }
        guard found != hoveredTurn else { return }
        hoveredTurn = found
        showRows()
    }

    // The newest ended turn always shows its action row, and an older one only while the pointer sits over it.
    private func showRows() {
        let shown = Set([renderedNewest, hoveredTurn].compactMap { $0 })
        let changed = text.rows.shown.symmetricDifference(shown)
        text.rows.shown = shown
        for turn in changed { if let row = actionsRange(of: turn) { text.rows.invalidateDisplay(forCharacterRange: row) } }
    }

    private func actionsRange(of index: Int) -> NSRange? {
        guard pieces.indices.contains(index), let line = actionsRange(in: pieces[index].text) else { return nil }
        return NSRange(location: pieceStart(index) + line.location, length: line.length)
    }

    // An edit drops a selection it touches, so only the action row's line changes and the text view sets a selection over it again.
    private func redrawActions(_ index: Int) {
        guard pieces.indices.contains(index), transcript.indices.contains(index) else { return }
        let piece = NSMutableAttributedString(attributedString: pieces[index].text)
        guard let line = actionsRange(in: piece) else { return }
        let fresh = actionsLine(transcript[index], index: index)
        text.replace(NSRange(location: pieceStart(index) + line.location, length: line.length), with: fresh)
        piece.replaceCharacters(in: line, with: fresh)
        pieces[index].text = piece
    }

    func actionsRange(in piece: NSAttributedString) -> NSRange? {
        var line: NSRange?
        piece.enumerateAttribute(Self.actionsLineKey, in: NSRange(location: 0, length: piece.length)) { value, range, _ in
            if value != nil { line = range }
        }
        return line
    }

    func toggleFold(_ index: Int) {
        guard transcript.indices.contains(index) else { return }
        if openTurns.contains(index) { openTurns.remove(index) } else { openTurns.insert(index) }
        stay()
        invalidate(from: index, through: index + 1)
    }

    func toggleDetails(_ index: Int) {
        guard transcript.indices.contains(index) else { return }
        if openDetails.contains(index) { openDetails.remove(index) } else { openDetails.insert(index) }
        stay()
        invalidate(from: index, through: index + 1)
    }

    func copyAnswer(_ index: Int) {
        guard transcript.indices.contains(index), let answer = transcript[index].answer else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
        copiedTurn = index
        markCopied(index)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.copiedTurn == index { self.copiedTurn = nil }
                self.markCopied(index)
            }
        }
    }

    // The icon's two images share one size, so the mark changes by drawing alone too.
    private func markCopied(_ index: Int) {
        guard let row = actionsRange(of: index), let storage = text.textStorage else { return }
        storage.enumerateAttribute(Self.actionKey, in: row) { value, range, _ in
            guard value as? String == "copy", let icon = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? LinkAttachment
            else { return }
            icon.image = Self.copyIcon(copied: copiedTurn == index)
            text.rows.invalidateDisplay(forCharacterRange: range)
        }
    }

    // Each turn's work line, source pills, action row and failure read from the rendered text, so a test clicks what it sees.
    func thread() -> [TurnShape] {
        var shapes = [TurnShape](repeating: TurnShape(), count: transcript.count)
        guard let storage = text.textStorage else { return shapes }
        let whole = NSRange(location: 0, length: storage.length)
        func box(_ range: NSRange) -> NSRect { text.rect(for: range) ?? .zero }
        for index in shapes.indices where pieces.indices.contains(index) {
            let newline = index == 0 ? 0 : 1
            shapes[index].frame = box(NSRange(location: pieceStart(index) + newline, length: pieces[index].text.length - newline))
            guard transcript[index].state != .running else { continue }
            // One glyph's box leaves out the spacing after its paragraph, which the box of a longer range takes in.
            let end = actionsRange(in: pieces[index].text).map { $0.location - 1 } ?? pieces[index].text.length
            shapes[index].lastLine = box(NSRange(location: pieceStart(index) + end - 1, length: 1))
        }
        storage.enumerateAttribute(Self.workKey, in: whole) { value, range, _ in
            guard let index = (value as? NSNumber)?.intValue, shapes.indices.contains(index) else { return }
            shapes[index].work.frame = box(range)
            shapes[index].work.text = storage.attribute(Self.workTextKey, at: range.location, effectiveRange: nil) as? String ?? ""
            shapes[index].work.open = openTurns.contains(index)
        }
        storage.enumerateAttribute(Self.pageKey, in: whole) { value, range, _ in
            guard let index = (value as? NSNumber)?.intValue, shapes.indices.contains(index) else { return }
            shapes[index].work.page = box(range)
        }
        storage.enumerateAttribute(Self.sourceKey, in: whole) { value, range, _ in
            guard let source = value as? String, let index = enclosingTurn(range.location), shapes.indices.contains(index) else { return }
            shapes[index].sources.append((ClaudeRun.sourceHost(source), box(range)))
        }
        storage.enumerateAttribute(Self.actionsKey, in: whole) { value, range, _ in
            guard let index = (value as? NSNumber)?.intValue, shapes.indices.contains(index), !text.rows.hides(range.location) else { return }
            shapes[index].actionsShown = true
            shapes[index].actions = (box(range), nil, nil, transcript[index].actionsLabel, copiedTurn == index)
        }
        storage.enumerateAttribute(Self.actionKey, in: whole) { value, range, _ in
            guard let key = value as? String, let index = enclosingTurn(range.location), shapes.indices.contains(index),
                  var actions = shapes[index].actions else { return }
            if key == "copy" { actions.copy = box(range) } else if key == "retry" { actions.retry = box(range) }
            shapes[index].actions = actions
        }
        var details = [Int: NSRect](), retries = [Int: NSRect]()
        storage.enumerateAttribute(Self.failureDetailsKey, in: whole) { value, range, _ in
            guard let index = (value as? NSNumber)?.intValue else { return }
            details[index] = box(range)
        }
        storage.enumerateAttribute(Self.failureRetryKey, in: whole) { value, range, _ in
            guard let index = (value as? NSNumber)?.intValue else { return }
            retries[index] = box(range)
        }
        for (index, turn) in transcript.enumerated() where turn.state == .failed {
            let line = ClaudeRun.failureLine(error: turn.error ?? "Failed", steps: turn.steps.count)
            shapes[index].failure = (line.plain, line.hint, openDetails.contains(index), details[index] ?? .zero, retries[index])
        }
        return shapes
    }

    func pieceStart(_ index: Int) -> Int {
        pieces[..<min(index, pieces.count)].reduce(0) { $0 + $1.text.length }
    }

    // The piece a character sits in, which a source pill and an action icon have to be placed by.
    func enclosingTurn(_ location: Int) -> Int? {
        var start = 0
        for (index, piece) in pieces.enumerated() {
            let end = start + piece.text.length
            if location < end { return index }
            start = end
        }
        return nil
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return true }
        if url.scheme == "hush-ask" {
            if url.host == "fold", let index = Int(url.lastPathComponent) { toggleFold(index) }
            if url.host == "details", let index = Int(url.lastPathComponent) { toggleDetails(index) }
            if url.host == "retry" { onRetry?() }
            if url.host == "page" { onShowPage?() }
            return true
        }
        onLink?(url)
        return true
    }
}
