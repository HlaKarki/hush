import AppKit
import HushCore

// AppKit renders the views, and the page image fills the area AppKit can't see.
@MainActor
struct ShellCanvas {
    let content: NSView
    let ctx: CGContext
    let scale: CGFloat

    init(_ content: NSView, page: CGImage?, in host: NSView) throws {
        let bounds = content.bounds
        guard let shell = content.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw ControlFailure("capture_failed", "AppKit gave no bitmap for the window")
        }
        content.cacheDisplay(in: bounds, to: shell)
        guard let shellImage = shell.cgImage,
              let ctx = CGContext(data: nil, width: shell.pixelsWide, height: shell.pixelsHigh, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ControlFailure("capture_failed", "could not make a bitmap context")
        }
        ctx.draw(shellImage, in: CGRect(x: 0, y: 0, width: shell.pixelsWide, height: shell.pixelsHigh))
        self.content = content
        self.ctx = ctx
        scale = CGFloat(shell.pixelsWide) / bounds.width
        if let page { paint(page, over: host) }
    }

    // A screenshot can go unanswered for the whole 10 s, so the capture still writes the shell and answers page null.
    static func shot(_ page: HushPage) async -> CGImage? {
        do {
            return try await page.screenshot()
        } catch {
            Log.line("capture drew no page image: \(error)")
            return nil
        }
    }

    func draw(_ view: NSView) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let image = rep.cgImage { paint(image, over: view) }
    }

    func paint(_ image: CGImage, over view: NSView) {
        ctx.draw(image, in: pixels(view, view.bounds))
    }

    // A screen size frame is the whole web view, which may run past the room it shows through, so only the shown part lands.
    func paint(_ image: CGImage, of page: HushPage) {
        guard page.screen != nil, let size = page.screenSize, size.width > 0, size.height > 0 else {
            return paint(image, over: page.hostView)
        }
        let shown = page.shownFrame, offset = page.shownOffset
        let sx = CGFloat(image.width) / size.width, sy = CGFloat(image.height) / size.height
        let crop = CGRect(x: offset.x * sx, y: offset.y * sy, width: shown.width * sx, height: shown.height * sy).integral
        guard let part = image.cropping(to: crop) else { return }
        ctx.draw(part, in: pixels(page.hostView, shown))
        if let chrome = page.screenChrome { draw(chrome) }
    }

    private func pixels(_ view: NSView, _ rect: NSRect) -> CGRect {
        var rect = view.convert(rect, to: content)
        if content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
        return CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    }

    func drawSheet(of window: NSWindow) {
        guard let sheet = window.attachedSheet, let sheetView = sheet.contentView?.superview ?? sheet.contentView,
              let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetView.bounds) else { return }
        sheetView.cacheDisplay(in: sheetView.bounds, to: sheetRep)
        guard let image = sheetRep.cgImage else { return }
        // Both frames are in screen points with a bottom-left origin, like the bitmap context.
        let frame = sheet.frame, contentFrame = window.contentRect(forFrameRect: window.frame)
        let rect = CGRect(x: (frame.minX - contentFrame.minX) * scale, y: (frame.minY - contentFrame.minY) * scale,
                          width: frame.width * scale, height: frame.height * scale)
        // The sheet's blurred backdrop doesn't render offscreen, so paint the plain window color under it.
        ctx.setFillColor(NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? .white)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
    }

    // The band of favorites holds still while the rest of the list follows the fingers, and the old list's picture sits over it all.
    func paintSwipe(_ sidebar: SidebarView, _ parts: (list: CGFloat, picture: (image: CGImage, frame: NSRect, at: CGFloat, upright: Bool)?)) {
        let list = sidebar.list
        let clip = pixels(sidebar.listClip, sidebar.listClip.bounds)
        if let image = Motion.drawing(of: list, in: list.bounds) {
            let rest = pixels(list, list.bounds)
            let band = list.band.isHidden ? CGRect.null : pixels(list.band, list.band.bounds).intersection(clip)
            ctx.saveGState()
            ctx.addRect(clip)
            if !band.isNull { ctx.addRect(band) }
            ctx.clip(using: .evenOdd)
            ctx.draw(image, in: rest.offsetBy(dx: parts.list * scale, dy: 0))
            ctx.restoreGState()
            if !band.isNull {
                ctx.saveGState()
                ctx.clip(to: band)
                ctx.draw(image, in: rest)
                ctx.restoreGState()
            }
        }
        if let picture = parts.picture {
            ctx.saveGState()
            ctx.clip(to: clip)
            let rect = pixels(sidebar.listClip, picture.frame).offsetBy(dx: picture.at * scale, dy: 0)
            if !picture.upright {
                ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
            }
            ctx.draw(picture.image, in: rect)
            ctx.restoreGState()
        }
        for fade in [sidebar.topFade, sidebar.bottomFade] where !fade.isHidden && fade.window != nil { draw(fade) }
    }

    func write(to path: String, page: CGImage?) throws -> JSON {
        guard let composite = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: composite).representation(using: .png, properties: [:]) else {
            throw ControlFailure("capture_failed", "PNG encoding failed")
        }
        try png.write(to: URL(fileURLWithPath: path))
        return ["path": JSON(path), "w": JSON(composite.width), "h": JSON(composite.height),
                "page": page.map { ["w": JSON($0.width), "h": JSON($0.height)] } ?? .null, "scale": JSON(Double(scale)),
                "clipped": .array(Self.clippedLabels())]
    }

    static func bitmap(size: NSSize, scale: Int, dark: Bool, of label: String, to path: String, draw: (NSGraphicsContext) -> Void) throws {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw ControlFailure("capture_failed", "no bitmap for \(label)")
        }
        // The context takes its scale from the bitmap's size when it is made, so the size goes on first.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw ControlFailure("capture_failed", "no drawing context for \(label)")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.94, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            draw(context)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw ControlFailure("capture_failed", "no PNG for \(label)") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    // A label whose text runs past its frame cuts off its last letter, so each capture reports the ones that clip without an ellipsis or a fade.
    // The cell pads its text alike on both sides and the right pad can go short harmlessly, so the test is where the text itself ends.
    static func clippedLabels() -> [JSON] {
        var found: [JSON] = []
        func walk(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0 else { return }
            if let field = view as? NSTextField, !(field is FadingLabel), !field.isEditable, !field.stringValue.isEmpty,
               field.bounds.width > 0, let cell = field.cell, cell.lineBreakMode == .byClipping, !cell.wraps {
                let end = (cell.cellSize.width + field.attributedStringValue.size().width) / 2
                if end > field.bounds.width + 0.5 {
                    found.append(["text": JSON(field.stringValue), "width": JSON(Double(field.bounds.width)), "end": JSON(Double(end)),
                                  "view": JSON(String(describing: type(of: field.superview ?? field)))])
                }
            }
            view.subviews.forEach(walk)
        }
        for window in NSApp.windows where (window as? AgentPanel)?.reallyVisible ?? window.isVisible { window.contentView.map(walk) }
        return found
    }
}

extension AppController {
    // Window-server captures fail while the screen is locked or the window is offscreen, so Hush draws its own:
    // AppKit renders the shell, and the engine's snapshot fills the page area AppKit can't see.
    func captureWindow(to path: String, of shell: BrowserWindow? = nil) async throws -> JSON {
        let main: BrowserWindow = shell ?? self.main
        guard let content = main.window?.contentView else { throw ControlFailure("no_window", "there is no window to capture") }
        // Claude's page takes the card's place, so its own picture is the one that lands over the page area.
        let claude = main.stage?.claudePage
        let shown = claude ?? main.page
        // A Space with no open tab has no page to screenshot, so AppKit's drawing is the whole capture.
        guard let shown, let host = claude?.hostView ?? main.pageHost else {
            let canvas = try ShellCanvas(content, page: nil, in: content)
            for kind in NSWindow.ButtonType.traffic {
                if let light = main.window?.standardWindowButton(kind), !light.isHidden { canvas.draw(light) }
            }
            return try canvas.write(to: path, page: nil)
        }
        // A page waiting on a dialog, hung or with no renderer can't answer a snapshot, so its area stays as AppKit drew it.
        // WebKit draws about:blank white, so the card's backdrop is the blank a capture shows.
        let dialogs = claude == nil ? main.cardDialog : main.claudeDialog
        let answers = dialogs?.showing == nil && shown.webDialog == nil && shown.crash == nil && !shown.isHung
        let pictureless = claude != nil && (shown.commits == 0 || shown.url?.absoluteString == "about:blank")
        let pageImage = answers && !pictureless ? await ShellCanvas.shot(shown) : nil
        // The ask goes back on top at the end, so the shell is drawn without its dim and nothing gets dimmed twice.
        let ask = main.appAsk.flatMap { $0.showing == nil ? nil : $0.view }
        ask?.paintsDim = false
        defer { ask?.paintsDim = true }
        let sidebar = main.shell?.sidebar
        let swipe = sidebar?.swipeParts
        if swipe != nil { sidebar?.hideSwipe(true) }
        main.shell?.toolbar.loadGlow.pose(flowing: true)
        let drawn = Result { try ShellCanvas(content, page: shown.screen == nil ? pageImage : nil, in: host) }
        main.shell?.toolbar.loadGlow.pose(flowing: false)
        if swipe != nil { sidebar?.hideSwipe(false) }
        let canvas = try drawn.get()
        if shown.screen != nil, let pageImage { canvas.paint(pageImage, of: shown) }
        if let sidebar, let swipe { canvas.paintSwipe(sidebar, swipe) }
        ask?.paintsDim = true
        if claude == nil {
            for pane in main.shownPanes where pane !== main.page && pane.hostView.window != nil && pane.crash == nil && !pane.isHung {
                if let image = try? await pane.screenshot() { canvas.paint(image, of: pane) }
            }
        }
        if let dialog = main.stage?.overlay.dialog, let image = await dialog.snapshot() {
            canvas.paint(image, over: dialog.hostView)
        }
        if let shown = main.extensionPopups?.shown, let image = await shown.popup.snapshot() {
            canvas.paint(image, over: shown.popup.hostView)
        }
        // The main page image covers the Peek, so its dim and card go back on top with the Peek page's own image.
        if let peek = main.linkPeek, let view = main.linkPeekView, !view.isHidden {
            canvas.draw(view)
            if let image = try? await peek.page.screenshot() {
                canvas.paint(image, over: view.card.pageArea)
            }
        }
        // The page image covers a floating sidebar, the find bar, the prompts, the link status, Claude's glow and pill, the pick layer, the Boost drawer,
        // the toast, the puzzle list, the switcher, the drop zone, the answer card, the recording and the command bar, and the traffic lights live outside the
        // content view, so all of them go on top.
        let lights = NSWindow.ButtonType.traffic.map { kind in
            main.window?.standardWindowButton(kind).flatMap { $0.isHidden ? nil : $0 }
        }
        let floating = main.shell.flatMap { $0.sidebarPeeking ? $0.sidebar : nil }
        let overlays: [NSView?] = [floating] + lights + [main.findBar.flatMap { $0.isHidden ? nil : $0 }, main.permissionPrompt.flatMap { $0.isHidden ? nil : $0 },
                                            main.stage?.hangPrompt.made.flatMap { $0.isHidden ? nil : $0 },
                                            // A print preview sits over the pill in the card and AppKit already drew it there, so it isn't drawn again on top.
                                            main.stage.flatMap { $0.linkStatus.isHidden || $0.overlay.dialog != nil ? nil : $0.linkStatus }]
                                           + (main.stage?.driveViews.map(\.view) ?? [])
                                           + [main.stage?.pick.made.flatMap { $0.isHidden ? nil : $0 },
                                            main.stage?.drawer.made.flatMap { $0.isHidden ? nil : $0 },
                                            main.toast.flatMap { $0.isHidden ? nil : $0 },
                                            main.extensionListLater?.made.flatMap { $0.isHidden ? nil : $0 },
                                            main.switcherView.flatMap { $0.isHidden ? nil : $0 },
                                            main.splitDropView.flatMap { $0.isHidden ? nil : $0 },
                                            main.answerCard.flatMap { $0.isHidden ? nil : $0.panel },
                                            main.recordingView.flatMap { $0.isHidden ? nil : $0 },
                                            main.commandBar.flatMap { $0.isHidden ? nil : $0.panel },
                                            main.commandBar.flatMap { $0.isHidden || $0.actionPanel.isHidden ? nil : $0.actionPanel }]
                                           + main.shownPanes.map { driven($0).swipeArrowShown?.view.superview }
        for case let panel? in overlays { canvas.draw(panel) }
        if let ask {
            canvas.draw(ask)
            // The traffic lights sit over the content view, so the ask's dim never reaches them.
            for case let light? in lights { canvas.draw(light) }
        }
        if let window = main.window { canvas.drawSheet(of: window) }
        return try canvas.write(to: path, page: pageImage)
    }

    // The video renders in the GPU process, which AppKit can't draw, so the capture shows the panel and its controls.
    func pipPanel() throws -> NSWindow {
        guard let pip = pipMade, pip.isShown else { throw ControlFailure("not_shown", "no picture in picture window is showing") }
        return pip.panel
    }

    func capturePiP(to path: String) throws -> JSON {
        guard let content = try pipPanel().contentView else {
            throw ControlFailure("not_shown", "no picture in picture window is showing")
        }
        let canvas = try ShellCanvas(content, page: nil, in: content)
        return try canvas.write(to: path, page: nil)
    }

    func captureLittle(_ little: LittleWindow, to path: String) async throws -> JSON {
        guard let content = little.window.contentView else { throw ControlFailure("no_window", "the Little window has no content") }
        let pageImage: CGImage? = if let page = little.page, !page.holdsDialog { await ShellCanvas.shot(page) } else { nil }
        let canvas = try ShellCanvas(content, page: pageImage, in: little.page?.hostView ?? content)
        if let dialog = little.overlay.dialog, let image = await dialog.snapshot() {
            canvas.paint(image, over: dialog.hostView)
        }
        for view in [little.prompt, little.toast] as [NSView] where !view.isHidden { canvas.draw(view) }
        let lights = NSWindow.ButtonType.traffic.compactMap { little.window.standardWindowButton($0) }
        for light in lights where !light.isHidden { canvas.draw(light) }
        canvas.drawSheet(of: little.window)
        return try canvas.write(to: path, page: pageImage)
    }

    // A page that holds a dialog can't answer a snapshot, so its area stays as AppKit drew it, under the dialog's dim.
    func capturePopup(_ popup: PopupWindow, to path: String) async throws -> JSON {
        guard let content = popup.window.contentView else { throw ControlFailure("no_window", "the pop-up window has no content") }
        let page = popup.browser.pages.last
        let pageImage: CGImage? = if let page, !page.holdsDialog { await ShellCanvas.shot(page) } else { nil }
        let canvas = try ShellCanvas(content, page: pageImage, in: page?.hostView ?? content)
        if let dialog = popup.overlay.dialog, let image = await dialog.snapshot() {
            canvas.paint(image, over: dialog.hostView)
        }
        if !popup.prompt.isHidden { canvas.draw(popup.prompt) }
        return try canvas.write(to: path, page: pageImage)
    }

    // A test instance can't open a real menu, so this draws one item's view, or the whole menu when its items are stock.
    func captureMenuView(at point: NSPoint, title: String, to path: String, in panel: NSWindow?) throws -> JSON {
        let menu = try input.contextMenu(at: point, in: panel)
        menu.delegate?.menuNeedsUpdate?(menu)
        guard let item = menu.items.first(where: { $0.title == title }) else {
            throw ControlFailure("no_item", "the menu has no \(title) item")
        }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pad: CGFloat = 12
        guard let view = item.view else {
            try drawMenu(menu, dark: dark, pad: pad, to: path)
            return ["swatches": .array([])]
        }
        let size = NSSize(width: view.bounds.width + pad * 2, height: view.bounds.height + pad * 2)
        try ShellCanvas.bitmap(size: size, scale: 2, dark: dark, of: "the \(title) item", to: path) { context in
            let move = NSAffineTransform()
            move.translateX(by: pad, yBy: pad)
            move.concat()
            view.displayIgnoringOpacity(view.bounds, in: context)
        }
        let swatches = (view as? SpaceColorPicker)?.swatches ?? []
        return ["swatches": .array(swatches.map { swatch in
            ["name": JSON(swatch.name), "picked": JSON(swatch.picked),
             "frame": ["x": JSON(Double(swatch.frame.minX)), "y": JSON(Double(swatch.frame.minY)),
                       "w": JSON(Double(swatch.frame.width)), "h": JSON(Double(swatch.frame.height))]]
        })]
    }

    // A menu Hush builds in code has stock items with no view, so this draws its items the way macOS would show them.
    func drawMenu(_ menu: NSMenu, dark: Bool, pad: CGFloat, to path: String) throws {
        let font = NSFont.systemFont(ofSize: 13)
        let rowHeight: CGFloat = 24
        let separator: CGFloat = 9
        let leading: CGFloat = 28
        let trailing: CGFloat = 30
        let widths = menu.items.map { item -> CGFloat in
            let attributed = item.attributedTitle?.string ?? ""
            let text = attributed.isEmpty ? item.title : attributed
            return ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        let content: CGFloat = menu.items.reduce(pad * 2 + 8) { $0 + ($1.isSeparatorItem ? separator : rowHeight) }
        let width: CGFloat = max(180, (widths.max() ?? 0) + leading + trailing + pad * 2)
        let size = NSSize(width: width, height: content)
        try ShellCanvas.bitmap(size: size, scale: 3, dark: dark, of: "the menu", to: path) { _ in
            let card = NSRect(x: pad, y: pad, width: size.width - pad * 2, height: size.height - pad * 2)
            let shape = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)
            (NSColor.windowBackgroundColor.blended(withFraction: 0.08, of: .labelColor) ?? .windowBackgroundColor).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.1).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            var y = size.height - pad - 4
            for (index, item) in menu.items.enumerated() {
                if item.isSeparatorItem {
                    NSColor.labelColor.withAlphaComponent(0.08).setFill()
                    NSRect(x: card.minX + 12, y: y - separator / 2, width: card.width - 24, height: 1).fill()
                    y -= separator
                    continue
                }
                let color: NSColor = item.isEnabled ? .labelColor : .tertiaryLabelColor
                if item.state == .on {
                    ("✓" as NSString).draw(at: NSPoint(x: card.minX + 10, y: y - rowHeight + 4), withAttributes: [.font: font, .foregroundColor: color])
                }
                let at = NSPoint(x: card.minX + leading, y: y - rowHeight + 4)
                if let attributed = item.attributedTitle, !attributed.string.isEmpty {
                    attributed.draw(at: at)
                } else {
                    (item.title as NSString).draw(at: at, withAttributes: [.font: font, .foregroundColor: color])
                }
                if item.submenu != nil {
                    ("›" as NSString).draw(at: NSPoint(x: card.maxX - 20, y: y - rowHeight + 4),
                                           withAttributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
                }
                if index == menu.items.count - 1 { break }
                y -= rowHeight
            }
        }
    }
}
