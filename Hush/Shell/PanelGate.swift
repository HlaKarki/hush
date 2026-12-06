import AppKit
import UniformTypeIdentifiers

// A test instance must never put a save, open or print panel on the user's screen. So a save or an open answers with what
// a test armed through debug.savePanel or debug.openPanel, and every other ask cancels without showing anything.
@MainActor
enum PanelGate {
    struct Ask {
        let kind: String
        let name: String?
        let path: String?
        // A save panel adds its type's extension to a name that ends in another, so a save's record says the types it takes.
        var types: [String]?
        // Only an open panel says these.
        var multiple: Bool?
        var folders: Bool?
    }

    private(set) static var asks: [Ask] = []
    private static var armed: URL?
    private static weak var answered: NSSavePanel?
    private static var answeredURL: URL?
    private static var armedOpen: [URL]?
    // A held open panel gets no answer, so a test can make its page leave while the panel would still be up.
    private static var holdsOpen = false
    private static weak var answeredOpen: NSOpenPanel?
    private static var answeredURLs: [URL] = []
    private static var installed = false
    private typealias Done = @convention(block) (Int) -> Void
    private typealias GetURL = @convention(c) (NSSavePanel, Selector) -> NSURL?
    private typealias GetURLs = @convention(c) (NSOpenPanel, Selector) -> NSArray

    static func arm(_ path: String) { armed = URL(fileURLWithPath: path) }

    static func armOpen(_ paths: [String]?, hold: Bool) {
        armedOpen = paths.map { $0.map { URL(fileURLWithPath: $0) } }
        holdsOpen = hold
    }

    static func install() {
        guard !installed else { return }
        installed = true
        let sheet: @convention(block) (NSSavePanel, NSWindow?, Done?) -> Void = { panel, _, done in
            MainActor.assumeIsolated { answer(panel, done) }
        }
        let begin: @convention(block) (NSSavePanel, Done?) -> Void = { panel, done in
            MainActor.assumeIsolated { answer(panel, done) }
        }
        let modal: @convention(block) (NSSavePanel) -> Int = { panel in
            MainActor.assumeIsolated {
                Log.line("FAIL a test instance asked for a modal \(type(of: panel)), so it cancelled")
                return NSApplication.ModalResponse.cancel.rawValue
            }
        }
        for cls in [NSSavePanel.self, NSOpenPanel.self] as [AnyClass] {
            replace(cls, "beginSheetModalForWindow:completionHandler:", with: sheet)
            replace(cls, "beginWithCompletionHandler:", with: begin)
            replace(cls, "runModal", with: modal)
        }
        // The engine reads the chosen file from the panel's URL once the sheet ends.
        let urlSelector = #selector(getter: NSSavePanel.url)
        if let method = class_getInstanceMethod(NSSavePanel.self, urlSelector) {
            let original = unsafeBitCast(method_getImplementation(method), to: GetURL.self)
            let url: @convention(block) (NSSavePanel) -> NSURL? = { panel in
                MainActor.assumeIsolated {
                    panel === answered ? answeredURL as NSURL? : original(panel, urlSelector)
                }
            }
            method_setImplementation(method, imp_implementationWithBlock(url))
        }
        // A page's file chooser reads the picked files from the panel's URLs once the sheet ends.
        let urlsSelector = #selector(getter: NSOpenPanel.urls)
        if let method = class_getInstanceMethod(NSOpenPanel.self, urlsSelector) {
            let original = unsafeBitCast(method_getImplementation(method), to: GetURLs.self)
            let urls: @convention(block) (NSOpenPanel) -> NSArray = { panel in
                let own: [URL]? = MainActor.assumeIsolated { panel === answeredOpen ? answeredURLs : nil }
                return own.map { $0 as NSArray } ?? original(panel, urlsSelector)
            }
            method_setImplementation(method, imp_implementationWithBlock(urls))
        }
        gatePrintPanels()
    }

    private static func gatePrintPanels() {
        let refuse = { (what: String) in Log.line("FAIL a test instance asked for \(what), so it cancelled") }
        let modal: @convention(block) (AnyObject) -> Int = { panel in
            MainActor.assumeIsolated { refuse("a modal \(type(of: panel))") }
            return 0
        }
        let modalInfo: @convention(block) (AnyObject, NSPrintInfo?) -> Int = { panel, _ in
            MainActor.assumeIsolated { refuse("a modal \(type(of: panel))") }
            return 0
        }
        let sheet: @convention(block) (AnyObject, NSPrintInfo?, NSWindow?, Done?) -> Void = { panel, _, _, done in
            MainActor.assumeIsolated { refuse("a \(type(of: panel)) sheet") }
            DispatchQueue.main.async { done?(0) }
        }
        let oldSheet: @convention(block) (AnyObject, NSPrintInfo?, NSWindow?, AnyObject?, Selector?, UnsafeMutableRawPointer?)
            -> Void = { panel, _, _, _, _, _ in
                MainActor.assumeIsolated { refuse("a \(type(of: panel)) sheet with no answer") }
            }
        for cls in [NSPrintPanel.self, NSPageLayout.self] as [AnyClass] {
            replace(cls, "runModal", with: modal)
            replace(cls, "runModalWithPrintInfo:", with: modalInfo)
            replace(cls, "beginSheetUsingPrintInfo:onWindow:completionHandler:", with: sheet)
            replace(cls, "beginSheetWithPrintInfo:modalForWindow:delegate:didEndSelector:contextInfo:", with: oldSheet)
        }
    }

    private static func replace(_ cls: AnyClass, _ name: String, with block: Any) {
        guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)) else {
            return Log.line("no \(cls) \(name) to gate")
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func answer(_ panel: NSSavePanel, _ done: Done?) {
        if let open = panel as? NSOpenPanel { return answerOpen(open, done) }
        let url = armed
        armed = nil
        answered = url == nil ? nil : panel
        answeredURL = url
        asks.append(Ask(kind: "save", name: panel.nameFieldStringValue, path: url?.path, types: panel.allowedContentTypes.map(\.identifier)))
        Log.line("save panel \(url.map { "answered with \($0.lastPathComponent)" } ?? "cancelled") without showing")
        // The panel's service shows the accessory view in a window of its own placed from the panel's frame, and the engine
        // reads the save format from that view, so the view stays and the unshown panel moves off every screen.
        panel.setFrameOrigin(NSPoint(x: -20000, y: panel.frame.minY))
        let response = url == nil ? NSApplication.ModalResponse.cancel : .OK
        DispatchQueue.main.async { done?(response.rawValue) }
    }

    private static func answerOpen(_ panel: NSOpenPanel, _ done: Done?) {
        let urls = armedOpen.map { panel.allowsMultipleSelection ? $0 : Array($0.prefix(1)) } ?? []
        let held = holdsOpen
        armedOpen = nil
        holdsOpen = false
        asks.append(Ask(kind: "open", name: nil, path: urls.first?.path, multiple: panel.allowsMultipleSelection, folders: panel.canChooseDirectories))
        Log.line("open panel \(held ? "held with no answer" : urls.isEmpty ? "cancelled" : "answered with \(urls.count) picked") without showing")
        panel.setFrameOrigin(NSPoint(x: -20000, y: panel.frame.minY))
        guard !held else { return }
        answeredOpen = panel
        answeredURLs = urls
        let response = urls.isEmpty ? NSApplication.ModalResponse.cancel : .OK
        DispatchQueue.main.async { done?(response.rawValue) }
    }
}
