import AppKit
import PDFKit
import WebKit

@MainActor
protocol PageWebDialogPresenter: AnyObject {
    func show(_ dialog: PageWebDialog, for page: HushPage)
    func closed(_ dialog: PageWebDialog, for page: HushPage)
}

// macOS's print sheet takes the keyboard from the whole window, so the page is laid out as a PDF with no panel and shows in Hush's preview over the card.
@MainActor
final class PageWebDialog: NSObject {
    let title = "Print"
    // The overlay fits a dialog into the room it has, so the preview asks for a page's width and all the height there is.
    let preferredSize = NSSize(width: 760, height: 4000)
    let minimumSize = NSSize(width: 440, height: 380)
    var onChange: (() -> Void)?
    // A page can print by itself while the user types somewhere else, so only a print they asked for takes the keyboard from there.
    let asked: Bool
    private let preview = PrintPreview()
    var hostView: NSView { preview }

    // An operation's delegate is unretained, so a print keeps itself until both its layout and its preview have ended.
    private static var up: Set<PageWebDialog> = []
    static var folder: URL?
    private weak var page: HushPage?
    private let name: String
    private var layout: NSPrintOperation?
    private var printing: NSPrintOperation?
    private var file: URL?
    private var done: (() -> Void)?
    private var ended = false
    private var waits = false
    private var waitingFrame: NSObject?
    private var waitingSelection: Data?
    private var source: WKWebView?
    private var sourceInfo: NSPrintInfo?
    private var sourceLoads = false

    fileprivate init(_ page: HushPage, asked: Bool, done: (() -> Void)?) {
        self.page = page
        self.asked = asked
        self.done = done
        name = Self.fileName(page.title ?? page.address?.host() ?? "Page")
        super.init()
        Self.up.insert(self)
        preview.onChoice = { [weak self] choice in self?.chose(choice) }
    }

    func snapshot() async -> CGImage? { preview.picture() }

    fileprivate func start(on web: WKWebView, frame: NSObject?, selection: Data? = nil) {
        guard let window = web.window else {
            // A hidden tab's view sits in no window to lay out in, so its print waits with the tab and starts once the tab shows, as Chromium's preview does.
            Log.line("print waits for its tab to show")
            waits = true
            waitingFrame = frame
            waitingSelection = selection
            if let page { page.webDialogs?.show(self, for: page) }
            return
        }
        waits = false
        waitingFrame = nil
        waitingSelection = nil
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.dictionary().setObject(false, forKey: NSPrintInfo.AttributeKey.headerAndFooter.rawValue as NSString)
        let folder = Self.folder ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(UUID().uuidString).pdf")
        // WebKit lays a shown PDF out on letter pages and cuts off each page's top, so the preview holds the PDF itself with each page at its own size, as Chromium's does.
        if frame == nil, let page, page.displays(WebKitSPI.isDisplayingPDF), WebKitSPI.mainResourceData.present {
            return printShownPDF(of: web, to: file, page: page)
        }
        info.jobDisposition = .save
        info.dictionary().setObject(file, forKey: NSPrintInfo.AttributeKey.jobSavingURL.rawValue as NSString)
        self.file = file
        if let page { page.webDialogs?.show(self, for: page) }
        if let selection { return printSelection(selection, beside: web, info) }
        run(Self.operation(for: web, frame: frame, info), sized: web.bounds, in: window)
    }

    private func run(_ made: NSPrintOperation?, sized bounds: NSRect, in window: NSWindow) {
        guard let made else {
            Log.line("webkit: the page gave no print operation")
            return end("cancelled")
        }
        made.showsPrintPanel = false
        made.showsProgressPanel = false
        // WebKit's printing view starts with no size, and a print of a view with no size never ends.
        made.view?.frame = bounds
        layout = made
        made.runModal(for: window, delegate: self, didRun: #selector(laidOut(_:success:contextInfo:)), contextInfo: nil)
    }

    // Chromium prints a selection picked from its menu alone, laid out from the selection's markup, so the selection's web archive loads in a hidden view beside the page and prints from there.
    private func printSelection(_ archive: Data, beside web: WKWebView, _ info: NSPrintInfo) {
        let conf = WKWebViewConfiguration()
        conf.websiteDataStore = web.configuration.websiteDataStore
        conf.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: web.bounds, configuration: conf)
        view.isHidden = true
        view.navigationDelegate = self
        web.superview?.addSubview(view, positioned: .below, relativeTo: web)
        source = view
        sourceInfo = info
        sourceLoads = true
        view.load(archive, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: web.url ?? URL(string: "about:blank")!)
    }

    private func sourceLoaded(_ view: WKWebView, _ success: Bool) {
        guard view === source else { return }
        sourceLoads = false
        guard !ended, layout == nil else { return }
        guard success, let info = sourceInfo, let window = view.window else {
            Log.line("webkit: the selection's archive didn't load for its print")
            return end("cancelled")
        }
        run(view.printOperation(with: info), sized: view.bounds, in: window)
    }

    private func printShownPDF(of web: WKWebView, to file: URL, page: HushPage) {
        self.file = file
        page.webDialogs?.show(self, for: page)
        HushPage.mainResource(of: web) { [weak self] result in
            guard let self, !self.ended else { return }
            guard case .success(let data) = result, (try? data.write(to: file, options: .atomic)) != nil else {
                Log.line("webkit: the shown PDF's bytes couldn't be read for its print")
                return self.end("cancelled")
            }
            self.laidOut(true)
        }
    }

    // A frame's window.print() prints that frame alone, which only the private call can ask for.
    private static func operation(for web: WKWebView, frame: NSObject?, _ info: NSPrintInfo) -> NSPrintOperation? {
        let framed = WebKitSPI.printOperationForFrame
        guard let frame, let handle = NSClassFromString("_WKFrameHandle"), frame.isKind(of: handle), framed.present else {
            return web.printOperation(with: info)
        }
        return web.perform(framed.selector, with: info, with: frame)?.takeUnretainedValue() as? NSPrintOperation
    }

    // The operation may run on a thread of its own, so its end comes back to the main thread first.
    @objc nonisolated private func laidOut(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.laidOut(success) } }
    }

    private func laidOut(_ success: Bool) {
        layout = nil
        guard !ended else { return release() }
        guard success, let file, let document = PDFDocument(url: file), document.pageCount > 0 else {
            Log.line("webkit: the page's print layout gave no PDF")
            return end("cancelled")
        }
        Log.line("print laid out in \(document.pageCount) pages")
        preview.show(document, printers: !NSPrinter.printerNames.isEmpty)
        onChange?()
    }

    private func chose(_ choice: PrintPreview.Choice) {
        switch choice {
        case .cancel: end("cancelled")
        case .save: save()
        case .print: printPDF()
        }
    }

    private func save() {
        guard let window = preview.window, let file else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).pdf"
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, !self.ended, response == .OK, let url = panel.url else { return }
                // A copy can fail halfway, so it lands beside the target first and only a whole file takes the old one's place.
                let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
                do {
                    try FileManager.default.copyItem(at: file, to: temp)
                    if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: temp) }
                    else { try FileManager.default.moveItem(at: temp, to: url) }
                    self.end("saved")
                } catch {
                    try? FileManager.default.removeItem(at: temp)
                    let error = error as NSError
                    Log.line("print couldn't save the PDF: \(error.domain) \(error.code)")
                    // Cocoa's own sentence names the file and folder at length, so the toast gives the system's short reason.
                    let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? String(cString: strerror(Int32($0.code))) : nil }
                    if let page = self.page { HushPage.printFailed(page, posix ?? error.localizedDescription) }
                }
            }
        }
    }

    private func printPDF() {
        guard let window = preview.window, printing == nil, let document = preview.document,
              let made = document.printOperation(for: NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo(), scalingMode: .pageScaleNone, autoRotate: true) else { return }
        printing = made
        made.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
    }

    @objc nonisolated private func printed(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.printing = nil
                if success { self.end("sent") }
                // The page can leave while the job runs, and that end found the job still holding the print, so this one lets it go.
                self.release()
            }
        }
    }

    fileprivate func shown(on web: WKWebView) {
        guard waits, !ended, web.window != nil else { return }
        start(on: web, frame: waitingFrame, selection: waitingSelection)
    }

    // The page left with its print, so the preview goes with it.
    fileprivate func pageLeft() { end("cancelled") }

    private func end(_ outcome: String) {
        guard !ended else { return }
        ended = true
        Log.line("print \(outcome)")
        if let page {
            if page.webDialog === self { page.webDialog = nil }
            page.webDialogs?.closed(self, for: page)
            page.runAfterDialog()
        }
        done?()
        done = nil
        release()
    }

    private func release() {
        guard ended, layout == nil, printing == nil else { return }
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        source?.removeFromSuperview()
        source = nil
        Self.up.remove(self)
    }

    // A title can hold a slash or a colon, which a file name can't, so they turn into dashes as Chromium's do.
    private static func fileName(_ title: String) -> String {
        let name = title.map { "/:\\".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Page" : name
    }
}

extension PageWebDialog: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sourceLoaded(webView, true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { sourceLoaded(webView, false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { sourceLoaded(webView, false) }

    // The archive's links and refreshes stay where they are, so only the print's own load runs in the hidden view.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let ours = webView === source && sourceLoads && action.targetFrame?.isMainFrame == true
        if ours { sourceLoads = false }
        decisionHandler(ours ? .allow : .cancel)
    }
}

extension HushPage {
    func printPage() { startPrint(frame: nil, asked: true, done: nil) }

    // Chromium's menu prints a selection alone, so its Print gives the preview the selection's archive, and the whole page without one.
    func printSelection() {
        guard let archive = selectionArchive(), !archive.isEmpty else { return printPage() }
        startPrint(frame: nil, asked: true, selection: archive, done: nil)
    }

    // WebKit tells of a page's own window.print() only through its private delegate, and holds the page's script until the handler runs.
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func printFrame(_ webView: WKWebView, frame: NSObject?, firstPage: CGSize, completionHandler: @escaping () -> Void) {
        startPrint(frame: frame, asked: false, done: completionHandler)
    }

    private func startPrint(frame: NSObject?, asked: Bool, selection: Data? = nil, done: (() -> Void)?) {
        let source = asked ? "menu" : "script"
        guard onRefused == nil else {
            Log.line("a task's page asked to print, so the ask returned at once")
            done?()
            return
        }
        guard webDialogs != nil else {
            Log.line("print from the \(source) with nowhere to show its preview, so it returned at once")
            done?()
            return
        }
        guard webDialog == nil, !closing, let web else {
            Log.line("print from the \(source) with a print up or no view, so it returned at once")
            done?()
            return
        }
        let ticket = PageWebDialog(self, asked: asked, done: done)
        webDialog = ticket
        Log.line("print asked from the \(source)")
        ticket.start(on: web, frame: frame, selection: selection)
    }

    func printShown() { if let web { webDialog?.shown(on: web) } }

    func dropPrint() { webDialog?.pageLeft() }
}
