import AppKit
import HushCore

// A chat's recording over the page card. Left and Right step through it with no motion, since the user steps through many
// frames in a row, and the dim keeps clicks and scrolls off the page below.
@MainActor
final class RecordingView: NSView {
    let panel = RecordingPanel()
    let previous = FirstClickButton()
    let next = FirstClickButton()
    let close = FirstClickButton()
    let heading = NSTextField(labelWithString: "Recording")
    let count = NSTextField(labelWithString: "")
    let dots = StepDots()
    let label = NSTextField(labelWithString: "")
    let page = NSTextField(labelWithString: "")
    let error = NSTextField(wrappingLabelWithString: "")
    let recorded = FramePicture(caption: "Recorded")
    let picture = FramePicture(caption: "When it broke")
    private(set) var run: String?
    private(set) var frames: [RecordedFrame] = []
    private(set) var index = 0
    private var folder: URL?
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        panel.wantsLayer = true
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        count.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 13)
        page.font = .systemFont(ofSize: 11)
        page.textColor = .secondaryLabelColor
        for line in [label, page] {
            line.lineBreakMode = .byTruncatingTail
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        error.font = .systemFont(ofSize: 12)
        error.textColor = .systemOrange
        error.maximumNumberOfLines = 3
        error.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, symbol, tip, action) in [
            (previous, "chevron.left", "Previous Step ←", #selector(previousPressed)),
            (next, "chevron.right", "Next Step →", #selector(nextPressed)),
            // The X does what ⌥⌘E does while the recording shows, so it names that key.
            (close, "xmark", MenuCommands.tip("Close", #selector(AppController.toggleRecording(_:))), #selector(closePressed)),
        ] {
            button.bare(symbol, tip, point: 11, weight: .semibold)
            button.target = self
            button.action = action
        }
        let top = NSStackView()
        top.spacing = 8
        top.addView(heading, in: .leading)
        top.addView(count, in: .leading)
        top.addView(close, in: .trailing)
        let lines = NSStackView(views: [label, page])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 2
        let steps = NSStackView(views: [previous, next])
        steps.spacing = 0
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        gap.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let foot = NSStackView(views: [lines, gap, dots, steps])
        foot.spacing = 10
        foot.setCustomSpacing(0, after: lines)
        for view in [dots, steps] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let pictures = NSStackView(views: [recorded, picture])
        pictures.distribution = .fillEqually
        pictures.spacing = 12
        let stack = NSStackView(views: [top, error, pictures, foot])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.setCustomSpacing(10, after: error)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        addSubview(panel)
        panel.onStep = { [weak self] by in self?.step(by) }
        panel.onClose = { [weak self] in self?.onClose?() }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 44),
            top.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16),
            top.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -8),
            error.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16),
            error.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16),
            pictures.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 12),
            pictures.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -12),
            foot.heightAnchor.constraint(equalToConstant: 56),
            foot.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16),
            foot.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -8),
        ] + [previous, next, close].flatMap {
            [$0.widthAnchor.constraint(equalToConstant: 30), $0.heightAnchor.constraint(equalToConstant: 30)]
        } + [
            panel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 44),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -44),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 44),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: 900),
        ])
        // AppKit holds the window's size at priority 500, so anything stronger here would resize the user's window to fit the panel.
        let wide = panel.widthAnchor.constraint(equalTo: widthAnchor, constant: -88)
        wide.priority = NSLayoutConstraint.Priority(490)
        wide.isActive = true
        // The panel takes its content's height, so a short frame leaves no empty panel under the picture.
        let hug = panel.heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .fittingSizeCompression
        hug.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(run name: String, frames: [RecordedFrame], folder: URL, at start: Int) {
        guard !frames.isEmpty else { return }
        let entering = isHidden
        run = name
        self.frames = frames
        self.folder = folder
        index = min(max(0, start), frames.count - 1)
        render()
        isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        if entering { Motion.enter(self, name: "recording", scale: 0.97, duration: 0.2, grow: panel) }
    }

    // A running chat keeps adding frames, so the count grows while the frame the user reads stays put.
    func update(frames: [RecordedFrame]) {
        guard !isHidden, frames != self.frames, !frames.isEmpty else { return }
        let same = self.frames.indices.contains(index) && frames.indices.contains(index) && self.frames[index] == frames[index]
        self.frames = frames
        index = min(index, frames.count - 1)
        if same { renderCount() } else { render() }
    }

    func step(_ by: Int) {
        let to = min(max(0, index + by), frames.count - 1)
        guard to != index else { return }
        index = to
        render()
    }

    func hide() {
        isHidden = true
        run = nil
        frames = []
        folder = nil
        recorded.show(nil, captioned: true)
        picture.show(nil, captioned: false)
    }

    private func render() {
        guard frames.indices.contains(index), let folder else { return }
        let frame = frames[index]
        renderCount()
        label.stringValue = frame.label
        label.toolTip = frame.label
        page.stringValue = frame.address
        page.toolTip = frame.url
        error.stringValue = frame.broke ?? ""
        error.isHidden = frame.broke == nil
        recorded.isHidden = frame.broke == nil
        recorded.show(frame.broke == nil ? nil : frame.recorded.map { folder.appending(path: $0) }, captioned: true)
        picture.show(frame.shot.map { folder.appending(path: $0) }, captioned: frame.broke != nil)
    }

    private func renderCount() {
        count.stringValue = "Step \(index + 1) of \(frames.count)"
        previous.isEnabled = index > 0
        next.isEnabled = index < frames.count - 1
        dots.show(index, of: frames.count)
    }

    @objc private func previousPressed() { step(-1) }
    @objc private func nextPressed() { step(1) }
    @objc private func closePressed() { onClose?() }

    // A drawn dim fills a backing store as big as the window, about 195 ms a show, so the layer's own color dims.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClose?() }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}

// The panel holds the keyboard while the recording shows, so the arrow keys and Escape reach it.
@MainActor
final class RecordingPanel: NSView {
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func scrollWheel(with event: NSEvent) {}

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func moveLeft(_ sender: Any?) { onStep?(-1) }
    override func moveRight(_ sender: Any?) { onStep?(1) }
    override func cancelOperation(_ sender: Any?) { onClose?() }

    // Without a shadow path Core Animation draws the panel offscreen each frame to find its shape.
    override func layout() {
        super.layout()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 25
        layer?.shadowOffset = CGSize(width: 0, height: -20)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.labelColor.withAlphaComponent(0.15).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

// The header counts every step, so past 12 the dots would only crowd the footer.
@MainActor
final class StepDots: NSView {
    static let limit = 12
    private(set) var count = 0
    private(set) var index = 0

    func show(_ index: Int, of count: Int) {
        self.index = index
        self.count = count
        isHidden = count < 2 || count > Self.limit
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(max(0, count - 1)) * 10 + 16, height: 6) }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for step in 0..<count {
            let width: CGFloat = step == index ? 16 : 6
            NSColor.labelColor.withAlphaComponent(step == index ? 1 : 0.25).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: (bounds.height - 6) / 2, width: width, height: 6), xRadius: 3, yRadius: 3).fill()
            x += width + 4
        }
    }
}

// A short window leaves the view wider than its picture, so the corners round on the picture itself.
@MainActor
final class RoundedShot: NSImageView {
    var drawn: NSRect? {
        guard let size = image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * fit, height = size.height * fit
        return NSRect(x: bounds.midX - width / 2, y: isFlipped ? bounds.minY : bounds.maxY - height, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let drawn { NSBezierPath(roundedRect: drawn, xRadius: 10, yRadius: 10).addClip() }
        super.draw(dirtyRect)
    }
}

// One shot of a frame, with its caption when the frame shows two.
@MainActor
final class FramePicture: NSView {
    let caption: NSTextField
    let image = RoundedShot()
    let none = NSTextField(labelWithString: "No picture for this step")
    private var aspect: NSLayoutConstraint?

    init(caption text: String) {
        caption = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        caption.font = .systemFont(ofSize: 11, weight: .semibold)
        caption.textColor = .secondaryLabelColor
        image.imageScaling = .scaleProportionallyUpOrDown
        image.imageAlignment = .alignTop
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            image.setContentCompressionResistancePriority(.defaultLow, for: orientation)
            image.setContentHuggingPriority(.defaultLow, for: orientation)
        }
        none.font = .systemFont(ofSize: 12)
        none.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [caption, image])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for view in [stack, none] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            image.widthAnchor.constraint(equalTo: stack.widthAnchor),
            none.centerXAnchor.constraint(equalTo: image.centerXAnchor),
            none.centerYAnchor.constraint(equalTo: image.centerYAnchor),
        ])
        fit(NSSize(width: 16, height: 10))
    }

    // The box keeps the shot's shape, so the picture fills it, and a short window shrinks the box before the panel spills.
    private func fit(_ size: NSSize) {
        aspect?.isActive = false
        aspect = image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: size.height / size.width)
        aspect?.priority = NSLayoutConstraint.Priority(480)
        aspect?.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ file: URL?, captioned: Bool) {
        caption.isHidden = !captioned
        let loaded = file.flatMap { NSImage(contentsOf: $0) }
        image.image = loaded
        if let size = loaded?.size, size.width > 0, size.height > 0 { fit(size) }
        none.isHidden = loaded != nil
        needsDisplay = true
    }

    var pixels: NSSize? {
        guard let rep = image.image?.representations.first else { return nil }
        return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    // The shot sits at the top of its view, so the outline follows the drawn picture rather than the whole view.
    var drawn: NSRect? { image.drawn.map { convert($0, from: image) } }

    override func draw(_ dirtyRect: NSRect) {
        let rect = (drawn ?? convert(image.bounds, from: image)).insetBy(dx: -0.5, dy: -0.5)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        if image.image == nil {
            NSColor.labelColor.withAlphaComponent(0.04).setFill()
            shape.fill()
        }
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
