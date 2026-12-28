import AppKit
import HushCore

extension AnswerCard {
    // Each turn's text starts with the newline that ends the turn before it, so one turn can render again alone.
    // A turn is its question, one work line, its steps when folded open, then its answer, its sources and its action row.
    func render(_ turn: ClaudeRun.Turn, index: Int, after last: NSAttributedString?, width: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if let last { out.append(Self.paragraphEnd(after: last)) }
        let style = NSMutableParagraphStyle()
        let body = Self.bodyFont
        style.textBlocks = [Self.bubble(turn.question, font: body, width: width, first: last == nil)]
        out.append(NSAttributedString(string: turn.question + "\n", attributes: [
            .font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: style, Self.boxKey: Box.question.rawValue,
        ]))
        appendWork(turn, index: index, to: out)
        if openTurns.contains(index) { appendSteps(turn.steps, to: out) }
        switch turn.state {
        case .done:
            Self.ensureParagraph(out)
            let answer = Self.answer(turn.answer ?? "", font: body, width: width)
            if answer.length > 0 { out.append(answer) }
            appendSources(turn.sources ?? [], to: out)
        case .running:
            // A message that streams is the step Claude is on, so it shows once as the draft and not again as the live line.
            let draft = turn.draft ?? ""
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let step = live ?? turn.steps.last, !step.isEmpty { appendLive(step, to: out) }
            } else {
                Self.ensureParagraph(out)
                out.append(Self.answer(draft, font: body, width: width))
            }
        case .failed:
            appendFailure(turn, index: index, to: out)
        case .stopped:
            break
        }
        if turn.state != .running { appendActions(turn, index: index, to: out) }
        // The ask sits under the running turn's work line, and its room holds its place in the thread.
        if index == transcript.count - 1, let need = needsYou {
            Self.ensureParagraph(out)
            let style = NSMutableParagraphStyle()
            let tall = NeedsYouCard.height(need, width: width) + 10
            style.minimumLineHeight = tall
            style.maximumLineHeight = tall
            let start = out.length
            out.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: body, .paragraphStyle: style]))
            out.addAttribute(Self.needsKey, value: index, range: NSRange(location: start, length: out.length - start))
        }
        return out
    }

    func appendWork(_ turn: ClaudeRun.Turn, index: Int, to out: NSMutableAttributedString) {
        Self.ensureParagraph(out)
        // A running turn's mark moves, so workIcon draws over the room its attachment leaves.
        let mark = turn.state == .running ? NSImage(size: Self.mark(turn.state).size) : Self.mark(turn.state)
        let attachment = LinkAttachment(image: mark)
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 8
        style.paragraphSpacing = 6
        let text = workText(turn)
        let line = NSMutableAttributedString(attachment: attachment)
        line.addAttributes([.font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style],
                           range: NSRange(location: 0, length: line.length))
        line.append(NSAttributedString(string: " " + text, attributes: [
            .font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]))
        let whole = NSRange(location: 0, length: line.length)
        attachment.action = { [weak self] in self?.toggleFold(index) }
        line.addAttributes([.link: Self.foldURL(index), Self.workKey: index, Self.workTextKey: text], range: whole)
        // A running turn that has a task offers the way to its page, so the user can watch or take it over.
        if turn.state == .running, pageLink {
            let start = line.length
            line.append(NSAttributedString(string: "  Show page", attributes: [
                .font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                .link: Self.pageURL,
            ]))
            line.addAttribute(Self.pageKey, value: index, range: NSRange(location: start, length: line.length - start))
        }
        out.append(line)
    }

    func workText(_ turn: ClaudeRun.Turn) -> String {
        let took = turn.worked.map(ClaudeRun.Turn.lasted)
        switch turn.state {
        case .running: return took.map { "Working for \($0)" } ?? "Working"
        case .done: return took.map { "Worked for \($0) ›" } ?? "Worked ›"
        case .failed, .stopped: return took.map { "Stopped after \($0)" } ?? "Stopped"
        }
    }

    func appendSteps(_ steps: [String], to out: NSMutableAttributedString) {
        guard !steps.isEmpty else { return }
        for (at, step) in steps.enumerated() {
            Self.ensureParagraph(out)
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = 2
            if at == steps.count - 1 { style.paragraphSpacing = 6 }
            out.append(NSAttributedString(string: step, attributes: [
                .font: Self.bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
        }
    }

    func appendLive(_ step: String, to out: NSMutableAttributedString) {
        Self.ensureParagraph(out)
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 16
        style.headIndent = 16
        out.append(NSAttributedString(string: step, attributes: [
            .font: Self.bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]))
    }

    func appendSources(_ sources: [String], to out: NSMutableAttributedString) {
        guard !sources.isEmpty else { return }
        Self.ensureParagraph(out)
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 10
        let row = NSMutableAttributedString()
        for (at, source) in sources.enumerated() {
            if at > 0 { row.append(NSAttributedString(string: " ", attributes: [.font: Self.metaFont])) }
            let image = Self.pill(ClaudeRun.sourceHost(source))
            let attachment = LinkAttachment(image: image)
            let url = ClaudeRun.sourceURL(source)
            attachment.action = { [weak self] in
                guard let url else { return }
                self?.onLink?(url)
            }
            let start = row.length
            row.append(NSMutableAttributedString(attachment: attachment))
            let range = NSRange(location: start, length: row.length - start)
            row.addAttributes([.font: Self.metaFont, .paragraphStyle: style, Self.sourceKey: source], range: range)
            if let url { row.addAttribute(.link, value: url, range: range) }
        }
        out.append(row)
    }

    // An empty row keeps its line too, so every turn ends with the same gap.
    func appendActions(_ turn: ClaudeRun.Turn, index: Int, to out: NSMutableAttributedString) {
        // The work line and the steps carry spacing for an answer below them, which would widen the gap of a turn without one.
        Self.space(out, after: 0)
        Self.ensureParagraph(out)
        out.append(actionsLine(turn, index: index))
    }

    // A row can hold no icon and a long label could wrap, so the line has one height and cuts the label.
    func actionsLine(_ turn: ClaudeRun.Turn, index: Int) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 8
        style.minimumLineHeight = Self.actionsHeight
        style.maximumLineHeight = Self.actionsHeight
        style.lineBreakMode = .byTruncatingTail
        let row = NSMutableAttributedString()
        // A failure carries its own Try again, so its row would say the same thing twice.
        if turn.state != .failed {
            if turn.answer != nil {
                appendIcon(Self.copyIcon(copied: copiedTurn == index), key: "copy", style: style, to: row) { [weak self] in self?.copyAnswer(index) }
            }
            if index == transcript.count - 1 && canRetry {
                if row.length > 0 { row.append(NSAttributedString(string: "  ", attributes: [.font: Self.metaFont])) }
                appendIcon(Self.icon("arrow.clockwise", color: .secondaryLabelColor), key: "retry", style: style, to: row) { [weak self] in self?.onRetry?() }
            }
            if let label = turn.actionsLabel {
                let gap = row.length > 0 ? "   " : ""
                row.append(NSAttributedString(string: gap + label, attributes: [
                    .font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            }
            row.addAttribute(Self.actionsKey, value: index, range: NSRange(location: 0, length: row.length))
        }
        let line = row.length > 0 ? row : NSMutableAttributedString(string: " ", attributes: [.font: Self.metaFont])
        line.addAttributes([Self.actionsLineKey: index, .paragraphStyle: style], range: NSRange(location: 0, length: line.length))
        return line
    }

    func appendIcon(_ image: NSImage, key: String, style: NSParagraphStyle, to row: NSMutableAttributedString,
                            action: @escaping () -> Void) {
        let attachment = LinkAttachment(image: image)
        attachment.action = action
        let start = row.length
        row.append(NSMutableAttributedString(attachment: attachment))
        row.addAttributes([.font: Self.metaFont, .paragraphStyle: style, Self.actionKey: key],
                          range: NSRange(location: start, length: row.length - start))
    }

    // A failed turn says what happened and what to do in plain words, and keeps claude's own words under Details.
    func appendFailure(_ turn: ClaudeRun.Turn, index: Int, to out: NSMutableAttributedString) {
        let line = ClaudeRun.failureLine(error: turn.error ?? "Failed", steps: turn.steps.count)
        Self.ensureParagraph(out)
        let plain = NSMutableParagraphStyle()
        plain.paragraphSpacingBefore = 8
        out.append(NSAttributedString(string: line.plain, attributes: [
            .font: Self.bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: plain,
        ]))
        Self.endParagraph(out)
        let hint = NSMutableParagraphStyle()
        hint.paragraphSpacingBefore = 3
        out.append(NSAttributedString(string: line.hint, attributes: [
            .font: Self.bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: hint,
        ]))
        if index == transcript.count - 1 && canRetry {
            Self.endParagraph(out)
            let retry = NSMutableParagraphStyle()
            retry.paragraphSpacingBefore = 8
            let image = Self.retryButton()
            let attachment = LinkAttachment(image: image)
            attachment.bounds = NSRect(x: 0, y: -4, width: image.size.width, height: image.size.height)
            attachment.action = { [weak self] in self?.onRetry?() }
            let link = URL(string: "hush-ask://retry")!
            let button = NSMutableAttributedString(attachment: attachment)
            let whole = NSRange(location: 0, length: button.length)
            button.addAttributes([.font: Self.metaFont, .paragraphStyle: retry, .link: link, Self.failureRetryKey: index], range: whole)
            out.append(button)
        }
        Self.endParagraph(out)
        let details = NSMutableParagraphStyle()
        details.paragraphSpacingBefore = 8
        let label = NSAttributedString(string: "Details ›", attributes: [
            .font: Self.metaFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: details,
            .link: URL(string: "hush-ask://details/\(index)")!,
        ])
        let start = out.length
        out.append(label)
        out.addAttribute(Self.failureDetailsKey, value: index, range: NSRange(location: start, length: label.length))
        guard openDetails.contains(index) else { return }
        Self.endParagraph(out)
        let raw = NSMutableParagraphStyle()
        raw.paragraphSpacingBefore = 4
        out.append(NSAttributedString(string: line.details, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: raw,
        ]))
    }

    static func foldURL(_ index: Int) -> URL { URL(string: "hush-ask://fold/\(index)")! }

    static let pageURL = URL(string: "hush-ask://page")!

    static let bodyFont = NSFont.systemFont(ofSize: 13)

    static let metaFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    static let workKey = NSAttributedString.Key("hushWork")

    static let workTextKey = NSAttributedString.Key("hushWorkText")

    static let pageKey = NSAttributedString.Key("hushPage")

    static let needsKey = NSAttributedString.Key("hushNeeds")

    static let sourceKey = NSAttributedString.Key("hushSource")

    static let actionsKey = NSAttributedString.Key("hushActions")

    static let actionsLineKey = NSAttributedString.Key("hushActionsLine")

    static let actionKey = NSAttributedString.Key("hushAction")

    static let actionsHeight = ceil(["doc.on.doc", "arrow.clockwise"].map { icon($0, color: .secondaryLabelColor).size.height }.max()!)

    static let failureDetailsKey = NSAttributedString.Key("hushFailureDetails")

    static let failureRetryKey = NSAttributedString.Key("hushFailureRetry")

    static func icon(_ symbol: String, color: NSColor) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
            ?? NSImage(size: NSSize(width: 11, height: 11))
    }

    static func copyIcon(copied: Bool) -> NSImage {
        let copy = icon("doc.on.doc", color: .secondaryLabelColor)
        guard copied else { return copy }
        let check = icon("checkmark", color: .secondaryLabelColor), room = copy.size
        return NSImage(size: room, flipped: false) { _ in
            check.draw(in: NSRect(x: (room.width - check.size.width) / 2, y: (room.height - check.size.height) / 2,
                                  width: check.size.width, height: check.size.height))
            return true
        }
    }

    static func mark(_ state: ClaudeRun.State) -> NSImage {
        switch state {
        case .running: return icon("progress.indicator", color: .secondaryLabelColor)
        case .done: return icon("checkmark", color: .secondaryLabelColor)
        case .failed: return icon("xmark.circle.fill", color: .systemRed)
        case .stopped: return icon("minus.circle", color: .secondaryLabelColor)
        }
    }

    // The pill draws through a handler, so its fill and type resolve with the window's appearance.
    static func pill(_ host: String) -> NSImage {
        let text = NSAttributedString(string: host, attributes: [.font: metaFont, .foregroundColor: NSColor.secondaryLabelColor])
        let size = text.size()
        let height: CGFloat = 18
        let globe: CGFloat = 10
        let width = ceil(7 + globe + 4 + size.width + 8)
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let shape = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: height),
                                     xRadius: height / 2, yRadius: height / 2)
            tint(0.07).setFill()
            shape.fill()
            let symbol = icon("globe", color: .secondaryLabelColor)
            symbol.draw(in: NSRect(x: 7, y: (height - globe) / 2, width: globe, height: globe))
            text.draw(at: NSPoint(x: 7 + globe + 4, y: (height - size.height) / 2))
            return true
        }
    }

    // A compact bordered button, since the error's Try again reads as a control rather than one more link.
    static func retryButton() -> NSImage {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let text = NSAttributedString(string: "Try again", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        let size = text.size()
        let icon = icon("arrow.clockwise", color: .labelColor)
        let height: CGFloat = 22
        let width = ceil(8 + 11 + 5 + size.width + 10)
        return NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let shape = NSBezierPath(roundedRect: NSRect(x: 0.5, y: 0.5, width: width - 1, height: height - 1),
                                     xRadius: 6, yRadius: 6)
            tint(0.04).setFill()
            shape.fill()
            tint(0.15).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            icon.draw(in: NSRect(x: 8, y: (height - 11) / 2, width: 11, height: 11))
            text.draw(at: NSPoint(x: 8 + 11 + 5, y: (height - size.height) / 2))
            return true
        }
    }

    // Lines inside a block break with a line separator, so a wrapped item's later lines keep its hanging indent.
    static func answer(_ markdown: String, font: NSFont, width: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var rule: CGFloat = 0
        var item = false
        for block in AnswerMarkdown.blocks(markdown) {
            let style = NSMutableParagraphStyle()
            let piece: NSMutableAttributedString
            var isItem = false
            var kind: Box?
            switch block {
            case .heading(let level, let text):
                let size: CGFloat = level == 1 ? 16 : level == 2 ? 15 : 14
                piece = cached(block, font) { inline(text, font: .systemFont(ofSize: size, weight: .semibold), color: .labelColor) }
                style.paragraphSpacingBefore = 6
            case .paragraph(let text):
                piece = cached(block, font) { inline(text, font: font, color: .labelColor) }
            case .item(let marker, let depth, let text):
                // One hang that fits "99." keeps bullet and number text in one column, and a nested item starts under its parent's text.
                let hang: CGFloat = 24
                let start = CGFloat(depth) * hang
                style.firstLineHeadIndent = start
                style.headIndent = start + hang
                style.tabStops = [NSTextTab(textAlignment: .left, location: start + hang)]
                piece = cached(block, font) {
                    let item = NSMutableAttributedString(string: marker + "\t", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
                    item.append(inline(text, font: font, color: .labelColor))
                    return item
                }
                isItem = true
            case .code(let code, let language):
                piece = NSMutableAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor,
                ])
                if let language { piece.addAttribute(languageKey, value: language, range: NSRange(location: 0, length: piece.length)) }
                kind = .code
            case .quote(let text):
                piece = cached(block, font) { inline(text, font: font, color: .secondaryLabelColor) }
                kind = .quote
            case .rule:
                rule = 10
                continue
            case .table(let header, let rows):
                if out.length > 0 {
                    // A table's top margin shrinks its columns in AppKit, so the gap above it goes on the paragraph before it.
                    space(out, after: 10 + rule)
                    endParagraph(out)
                }
                out.append(table([header] + rows, font: font, width: width))
                rule = 0
                item = false
                continue
            }
            piece.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: NSRange(location: 0, length: piece.length))
            // Items sit 6 pt apart, and a list and a paragraph take 10 pt after them, so two lists never run together.
            let above = out.length > 0 ? (item && isItem ? 6 : 10) + rule : 0
            if out.length > 0 { endParagraph(out) }
            // Spacing before a block's paragraph would draw inside its panel, so a block keeps its gap as its own margin.
            if let kind {
                style.textBlocks = [box(kind, above: above)]
                piece.addAttribute(boxKey, value: kind.rawValue, range: NSRange(location: 0, length: piece.length))
            } else {
                style.paragraphSpacingBefore += above
            }
            piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
            out.append(piece)
            rule = 0
            item = isItem
        }
        return out
    }

    // A streamed answer parses the same early blocks on every tick, so each block's text is kept until the next 256 would push it out.
    private struct BlockKey: Hashable {
        let block: AnswerBlock
        let font: NSFont
    }

    private static var blockText: [BlockKey: NSAttributedString] = [:]

    private static func cached(_ block: AnswerBlock, _ font: NSFont, _ make: () -> NSMutableAttributedString) -> NSMutableAttributedString {
        let key = BlockKey(block: block, font: font)
        if let hit = blockText[key] { return NSMutableAttributedString(attributedString: hit) }
        let made = make()
        if blockText.count >= 256 { blockText.removeAll() }
        blockText[key] = NSAttributedString(attributedString: made)
        return made
    }

    // A paragraph takes its block from its own newline too, so the newline carries the paragraph's style and font.
    // A link on the newline would stretch the link's box to the line's end, so nothing else carries over.
    static func endParagraph(_ text: NSMutableAttributedString) {
        text.append(paragraphEnd(after: text))
    }

    static func ensureParagraph(_ text: NSMutableAttributedString) {
        if !text.mutableString.hasSuffix("\n") { endParagraph(text) }
    }

    static func paragraphEnd(after text: NSAttributedString) -> NSAttributedString {
        let last = text.length > 0 ? text.attributes(at: text.length - 1, effectiveRange: nil) : [:]
        return NSAttributedString(string: "\n", attributes: last.filter { $0.key == .paragraphStyle || $0.key == .font })
    }

    enum Box: String { case code, quote, question }

    static let boxKey = NSAttributedString.Key("hushBox")

    static let languageKey = NSAttributedString.Key("hushLanguage")

    // withAlphaComponent fixes the label color to the appearance current when the text renders, so a block's fill resolves as it draws.
    static func tint(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var color = NSColor.labelColor
            appearance.performAsCurrentDrawingAppearance { color = NSColor.labelColor.withAlphaComponent(alpha) }
            return color
        }
    }

    static func box(_ kind: Box, above: CGFloat) -> NSTextBlock {
        let block = kind == .code ? PanelBlock() : NSTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(above, type: .absoluteValueType, for: .margin, edge: .minY)
        func pad(_ edges: [(NSRectEdge, CGFloat)]) {
            for (edge, width) in edges { block.setWidth(width, type: .absoluteValueType, for: .padding, edge: edge) }
        }
        switch kind {
        case .code:
            block.backgroundColor = tint(0.06)
            pad([(.minY, CodeBar.height + 4), (.maxY, 8), (.minX, 10), (.maxX, 10)])
        case .quote:
            block.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            block.setBorderColor(.tertiaryLabelColor, for: .minX)
            pad([(.minY, 2), (.maxY, 2), (.minX, 10)])
        case .question:
            break
        }
        return block
    }

    // AppKit insets each line by the container's line padding inside a block too, so the bubble's width adds it back.
    static func bubble(_ question: String, font: NSFont, width: CGFloat, first: Bool) -> NSTextBlock {
        let block = QuestionBlock()
        let pad = (x: CGFloat(11), y: CGFloat(6)), linePadding: CGFloat = 5
        let widest = floor(width * 0.8) - 2 * pad.x
        let text = (question as NSString).boundingRect(with: NSSize(width: widest - 2 * linePadding, height: .greatestFiniteMagnitude),
                                                       options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let content = min(ceil(text.width) + 2 * linePadding, widest)
        block.setContentWidth(content, type: .absoluteValueType)
        block.backgroundColor = tint(0.08)
        let widths: [(NSTextBlock.Layer, NSRectEdge, CGFloat)] = [
            (.margin, .minX, max(0, width + 2 * linePadding - content - 2 * pad.x)), (.margin, .minY, first ? 0 : 18), (.margin, .maxY, 8),
            (.padding, .minX, pad.x), (.padding, .maxX, pad.x), (.padding, .minY, pad.y), (.padding, .maxY, pad.y),
        ]
        for (layer, edge, value) in widths { block.setWidth(value, type: .absoluteValueType, for: layer, edge: edge) }
        return block
    }

    // Paragraph spacing can't shrink a block's bottom margin, so a last paragraph in a block has its gap set on the block.
    static func space(_ text: NSMutableAttributedString, after gap: CGFloat) {
        let range = (text.string as NSString).paragraphRange(for: NSRange(location: text.length - 1, length: 0))
        let old = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
        if let block = old?.textBlocks.first, !(block is NSTextTableBlock) {
            block.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .maxY)
            return
        }
        let style = (old?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        style.paragraphSpacing = gap
        text.addAttribute(.paragraphStyle, value: style, range: range)
    }

    // Each cell is its own paragraph, so the newline after the last cell comes from whatever follows the table.
    // A line under each row and none between columns keeps a table as quiet as the text around it.
    static func table(_ rows: [[String]], font: NSFont, width: CGFloat) -> NSAttributedString {
        let pad: CGFloat = 8
        let border: CGFloat = 0.5
        // The first column starts at the text's edge, so its words line up with the paragraphs above.
        let left = { (column: Int) -> CGFloat in column == 0 ? 0 : pad }
        let header = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        let texts = rows.enumerated().map { row, cells in cells.map { inline($0, font: row == 0 ? header : font, color: .labelColor) } }
        var natural = [Double](repeating: 0, count: rows.first?.count ?? 0)
        for cells in texts {
            for (column, text) in cells.enumerated() {
                natural[column] = max(natural[column], ceil(text.size().width) + 2 + left(column) + pad + border)
            }
        }
        let widths = AnswerMarkdown.columnWidths(natural: natural, available: Double(width))
        let table = NSTextTable()
        table.numberOfColumns = natural.count
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.setContentWidth(widths.reduce(0, +), type: .absoluteValueType)
        let out = NSMutableAttributedString()
        for (row, cells) in texts.enumerated() {
            for (column, text) in cells.enumerated() {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setValue(widths[column] - left(column) - pad - border, type: .absoluteValueType, for: .width)
                if row < texts.count - 1 {
                    block.setWidth(border, type: .absoluteValueType, for: .border, edge: .maxY)
                    block.setBorderColor(.separatorColor, for: .maxY)
                }
                for (edge, width) in [(NSRectEdge.minY, 6.0), (.maxY, 6), (.minX, left(column)), (.maxX, pad)] {
                    block.setWidth(width, type: .absoluteValueType, for: .padding, edge: edge)
                }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                if row < texts.count - 1 || column < cells.count - 1 { text.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
                text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
                out.append(text)
            }
        }
        return out
    }

    static func inline(_ markdown: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return NSMutableAttributedString(string: markdown, attributes: [.font: font, .foregroundColor: color])
        }
        let out = NSMutableAttributedString(parsed)
        let whole = NSRange(location: 0, length: out.length)
        out.addAttributes([.font: font, .foregroundColor: color], range: whole)
        out.enumerateAttribute(.inlinePresentationIntent, in: whole) { value, range, _ in
            guard let raw = (value as? NSNumber)?.uintValue else { return }
            let intent = InlinePresentationIntent(rawValue: raw)
            var styled = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) : font
            if intent.contains(.stronglyEmphasized) { styled = NSFontManager.shared.convert(styled, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { styled = NSFontManager.shared.convert(styled, toHaveTrait: .italicFontMask) }
            out.addAttribute(.font, value: styled, range: range)
        }
        // The card paints links itself, since its muted thread lines are links too, so an answer's own links read as links here.
        out.enumerateAttribute(.link, in: whole) { value, range, _ in
            guard value != nil else { return }
            out.addAttributes([.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        return out
    }
}
