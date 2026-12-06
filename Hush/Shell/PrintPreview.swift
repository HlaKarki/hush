import AppKit
import PDFKit

// WebKit has no print preview page like Chrome's, so Hush shows the print's PDF over the card above its own footer.
@MainActor
final class PrintPreview: NSView {
    enum Choice { case save, print, cancel }

    let pdf = PDFView()
    private let keys = PreviewKeys()
    private let footer = DialogFooter()
    private let count = NSTextField(labelWithString: "")
    // Chromium's preview says it's loading in the middle of its page area until the first page shows, so the layout's wait reads the same.
    private let waiting = NSTextField(labelWithString: "Loading preview…")
    private var choices: [Choice] = []
    var onChoice: ((Choice) -> Void)?
    var buttons: [DialogButton] { footer.buttons }
    var countText: String { count.stringValue }
    var waitingText: String? { waiting.isHidden ? nil : waiting.stringValue }
    private(set) var document: PDFDocument?
    private(set) var printers = false
    var pages: Int { document?.pageCount ?? 0 }
    var text: String { document?.string ?? "" }
    var pageSizes: [CGSize] {
        guard let document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0)?.bounds(for: pdf.displayBox).size }
    }
    // The first page where the preview shows it, in the preview's own points.
    var firstPage: NSRect? {
        guard let page = document?.page(at: 0) else { return nil }
        return convert(pdf.convert(page.bounds(for: pdf.displayBox), from: page), from: pdf)
    }
    private static let footerHeight: CGFloat = 44

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pdf.autoScales = true
        pdf.displayMode = .singlePageContinuous
        pdf.displaysPageBreaks = true
        pdf.pageBreakMargins = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        pdf.pageShadowsEnabled = true
        pdf.backgroundColor = .underPageBackgroundColor
        count.font = .systemFont(ofSize: 12)
        count.textColor = .secondaryLabelColor
        waiting.font = .systemFont(ofSize: 13)
        waiting.textColor = .labelColor
        keys.onReturn = { [weak self] in self?.choose(.save) }
        keys.onCancel = { [weak self] in self?.choose(.cancel) }
        keys.onOther = { [weak self] event in self?.pdf.keyDown(with: event) }
        // The page's focus goes to the first view down the tree that takes it, so the keys view comes first.
        addSubview(keys)
        addSubview(pdf)
        addSubview(waiting)
        addSubview(footer)
        footer.addSubview(count)
        offer(save: false, print: false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ document: PDFDocument, printers: Bool) {
        self.document = document
        pdf.document = document
        waiting.isHidden = true
        count.stringValue = document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages"
        self.printers = printers
        offer(save: true, print: printers)
        needsLayout = true
    }

    // Until the page is laid out only Cancel can run, so Save as PDF shows dim in its place.
    private func offer(save: Bool, print: Bool) {
        choices = print ? [.save, .print, .cancel] : [.save, .cancel]
        footer.show(choices.map(Self.action)) { [weak self] index in self?.pick(index) }
        footer.buttons.first?.isEnabled = save
    }

    private static func action(_ choice: Choice) -> DialogPanel.Action {
        switch choice {
        case .save: DialogPanel.Action(title: "Save as PDF", keys: ["↩"], role: .primary)
        case .print: DialogPanel.Action(title: "Print…", keys: [], role: .plain)
        case .cancel: DialogPanel.Action(title: "Cancel", keys: ["esc"], role: .plain)
        }
    }

    private func pick(_ index: Int) {
        guard choices.indices.contains(index), footer.buttons[index].isEnabled else { return }
        onChoice?(choices[index])
    }

    func choose(_ choice: Choice) {
        guard let index = choices.firstIndex(of: choice) else { return }
        pick(index)
    }

    // PDFKit draws its pages on layers of its own, which cacheDisplay skips, so a capture draws the shown pages itself.
    func picture() -> CGImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        guard pdf.document != nil, let context = NSGraphicsContext(bitmapImageRep: rep) else { return rep.cgImage }
        let cg = context.cgContext
        let up = { (rect: NSRect) in NSRect(x: rect.minX, y: self.bounds.height - rect.maxY, width: rect.width, height: rect.height) }
        cg.saveGState()
        cg.clip(to: up(pdf.frame))
        for page in pdf.visiblePages {
            let box = page.bounds(for: pdf.displayBox)
            let shown = up(convert(pdf.convert(box, from: page), from: pdf))
            cg.setFillColor(.white)
            cg.fill(shown)
            cg.saveGState()
            cg.translateBy(x: shown.minX, y: shown.minY)
            cg.scaleBy(x: shown.width / box.width, y: shown.height / box.height)
            page.draw(with: pdf.displayBox, to: cg)
            cg.restoreGState()
        }
        cg.restoreGState()
        context.flushGraphics()
        return rep.cgImage
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let bar = Self.footerHeight
        pdf.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - bar))
        footer.frame = NSRect(x: 0, y: bounds.height - bar, width: bounds.width, height: bar)
        let size = count.cell?.cellSize ?? count.intrinsicContentSize
        count.frame = NSRect(x: 14, y: ((bar - size.height) / 2).rounded(), width: ceil(size.width), height: ceil(size.height))
        let wait = waiting.cell?.cellSize ?? waiting.intrinsicContentSize
        waiting.frame = NSRect(x: ((pdf.frame.width - wait.width) / 2).rounded(), y: ((pdf.frame.height - wait.height) / 2).rounded(), width: ceil(wait.width), height: ceil(wait.height))
        fitPage()
    }

    // PDFKit's own fit in a continuous view takes the width, which cuts a tall page off at the bottom, so the first page fits whole as in Chromium's preview.
    private func fitPage() {
        guard let page = document?.page(at: 0) else { return }
        var size = page.bounds(for: pdf.displayBox).size
        if page.rotation % 180 != 0 { size = NSSize(width: size.height, height: size.width) }
        let margins = pdf.pageBreakMargins
        let room = NSSize(width: pdf.bounds.width - margins.left - margins.right, height: pdf.bounds.height - margins.top - margins.bottom)
        guard size.width > 0, size.height > 0, room.width > 0, room.height > 0 else { return }
        pdf.autoScales = false
        pdf.scaleFactor = min(room.width / size.width, room.height / size.height)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // A click on the PDF puts the keyboard in PDFKit, which hands Return and Escape on up the chain to here.
    override func insertNewline(_ sender: Any?) { choose(.save) }
    override func cancelOperation(_ sender: Any?) { choose(.cancel) }
}

// Takes the keyboard while the preview shows: Return saves, Escape cancels, and the rest scroll the PDF.
@MainActor
private final class PreviewKeys: NSView {
    var onReturn: (() -> Void)?
    var onCancel: (() -> Void)?
    var onOther: ((NSEvent) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onReturn?()
        case 53: onCancel?()
        // A Cmd key the menu left reaches here, and PDFKit must not take it as a scroll.
        default: if !event.modifierFlags.contains(.command) { onOther?(event) }
        }
    }
}
