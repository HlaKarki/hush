import AppKit
import HushCore
import WebKit

// What one of Hush's own link items does with the link it was shown for.
private final class LinkPick: NSObject {
    enum Kind { case tab, split, privately, search, image }
    let kind: Kind
    let link: URL

    init(_ kind: Kind, _ link: URL) {
        self.kind = kind
        self.link = link
    }
}

extension HushPage {
    // WebKit's menu doesn't say what was pressed, so the link comes from the private hit test result its delegate call hands over.
    private static func link(of element: NSObject?) -> URL? { hit(element, "absoluteLinkURL") }

    private static func hit(_ element: NSObject?, _ key: String) -> URL? {
        let ask = NSSelectorFromString("hitTestResult")
        guard let element, WebKitSPI.check(element.responds(to: ask), "the context menu element's hitTestResult", "the link menu can't tell what was pressed"),
              let hit = element.value(forKey: "hitTestResult") as? NSObject,
              hit.responds(to: NSSelectorFromString(key)) else { return nil }
        return hit.value(forKey: key) as? URL
    }

    private static func named(_ menu: NSMenu, _ name: String) -> NSMenuItem? {
        menu.items.first { $0.identifier?.rawValue == "WKMenuItemIdentifier\(name)" }
    }

    // WebKit's New Window item arrives like a script's window.open, in the foreground, so Hush's items open the link themselves.
    func dressLinkMenu(_ menu: NSMenu, element: NSObject?) {
        guard let newTab = menu.items.first(where: { $0.identifier?.rawValue.hasSuffix("OpenLinkInNewWindow") == true }) else { return }
        guard let link = Self.link(of: element) else { return Log.line("webkit: the page menu named no link, so it shows WebKit's own items") }
        guard ["http", "https"].contains(link.scheme ?? "") else { return }
        if let same = menu.items.first(where: { $0.identifier?.rawValue.hasSuffix("OpenLink") == true }) { menu.removeItem(same) }
        take(newTab, .tab, link)
        var at = menu.index(of: newTab) + 1
        for (title, kind) in [("Open Link in Split View", LinkPick.Kind.split), ("Open Link in Private Window", .privately)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            take(item, kind, link)
            menu.insertItem(item, at: at)
            at += 1
        }
        if at < menu.items.count, !menu.items[at].isSeparatorItem { menu.insertItem(.separator(), at: at) }
    }

    // Chromium's link menu adds the selection's items when the right click also selected text, where WebKit's has none, and its
    // Speech comes after Inspect, so this runs once Inspect is in place.
    func dressLinkSelection(_ menu: NSMenu) {
        guard menu.items.contains(where: { ($0.representedObject as? LinkPick)?.kind == .tab }), Self.named(menu, "Copy") == nil,
              let address = Self.named(menu, "CopyLink"), let web, let text = selection(), !text.isEmpty else { return }
        var at = menu.index(of: address) + 1
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        copy.target = web
        for item in [.separator(), copy, own("Copy Link to Highlight", #selector(highlightPicked(_:))), own("Print…", #selector(selectionPrintPicked(_:)))] {
            menu.insertItem(item, at: at)
            at += 1
        }
        let speech = NSMenuItem(title: "Speech", action: nil, keyEquivalent: "")
        speech.submenu = NSMenu(title: "Speech")
        for (title, action) in [("Start Speaking", #selector(NSTextView.startSpeaking(_:))), ("Stop Speaking", #selector(NSTextView.stopSpeaking(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = web
            speech.submenu?.addItem(item)
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        menu.addItem(speech)
    }

    // Chromium's selection menu prints after Copy Link to Highlight and its image menu copies and searches the image's address, so WebKit's menus add the same items.
    func dressSelectionAndImage(_ menu: NSMenu, element: NSObject?) {
        if let highlight = Self.named(menu, "CopyLinkWithHighlight"), !menu.items.contains(where: { $0.action == #selector(selectionPrintPicked(_:)) }) {
            menu.insertItem(own("Print…", #selector(selectionPrintPicked(_:))), at: menu.index(of: highlight) + 1)
        }
        guard let image = Self.named(menu, "CopyImage"), let address = Self.hit(element, "absoluteImageURL"),
              ["http", "https"].contains(address.scheme ?? "") else { return }
        let copy = own("Copy Image Address", #selector(imageAddressPicked(_:)))
        copy.representedObject = address
        let search = NSMenuItem(title: "Search Google for Image", action: nil, keyEquivalent: "")
        take(search, .image, address)
        menu.insertItem(copy, at: menu.index(of: image) + 1)
        menu.insertItem(search, at: menu.index(of: copy) + 1)
    }

    // Chromium's menu in a field holds the Edit menu's Undo, Redo, Paste and Match Style and Select All around Cut, Copy and Paste, so WebKit's gets them in that order.
    func dressFieldMenu(_ menu: NSMenu) {
        guard let paste = Self.named(menu, "Paste"), let web else { return }
        var start = menu.index(of: paste)
        while start > 0, !menu.items[start - 1].isSeparatorItem { start -= 1 }
        let matchStyle = NSMenuItem(title: "Paste and Match Style", action: NSSelectorFromString("pasteAsPlainText:"), keyEquivalent: "")
        matchStyle.target = web
        matchStyle.isEnabled = paste.isEnabled
        let all = NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        all.target = web
        menu.insertItem(matchStyle, at: menu.index(of: paste) + 1)
        menu.insertItem(all, at: menu.index(of: matchStyle) + 1)
        let undo = own("Undo", #selector(undoPicked(_:)))
        let redo = own("Redo", #selector(redoPicked(_:)))
        undo.isEnabled = web.undoManager?.canUndo == true
        redo.isEnabled = web.undoManager?.canRedo == true
        for (offset, item) in [undo, redo, .separator()].enumerated() { menu.insertItem(item, at: start + offset) }
    }

    func dressWords(_ menu: NSMenu, element: NSObject?) {
        for item in menu.items.reversed() {
            switch PageMenuWords.word(item.identifier?.rawValue, item.title) {
            case .keep: break
            case .drop: menu.removeItem(item)
            case .title(let title): item.title = title
            case .check(let title, let on):
                item.title = title
                item.state = on ? .on : .off
            // WebKit's search hands the text to the Mac's Search With service, which opens Safari, so Hush's item searches in a tab here.
            case .search:
                let at = menu.index(of: item)
                menu.removeItem(item)
                guard let text = selection(), let search = SelectionSearch.item(text, link: Self.link(of: element)) else { continue }
                let own = NSMenuItem(title: search.title, action: nil, keyEquivalent: "")
                take(own, .search, search.url)
                menu.insertItem(own, at: at)
            }
        }
    }

    // NSPasteboard.withUniqueName() is named after the clock tick alone, so two apps that ask at once share one and clear each other's.
    private static func ownPasteboard() -> NSPasteboard { NSPasteboard(name: .init("dev.hla.hush.selection.\(UUID().uuidString)")) }

    // WebKit writes the selection's text only for the legacy string type, so the item reads it through a pasteboard of its own.
    private func selection() -> String? {
        guard let web, web.responds(to: #selector(NSServicesMenuRequestor.writeSelection(to:types:))) else {
            Log.line("webkit: writeSelectionToPasteboard:types: is missing, so the page menu has no search")
            return nil
        }
        let board = Self.ownPasteboard()
        defer { board.releaseGlobally() }
        let legacy = NSPasteboard.PasteboardType("NSStringPboardType")
        guard (web as AnyObject).writeSelection?(to: board, types: [legacy]) == true else { return nil }
        return board.string(forType: legacy) ?? board.string(forType: .string)
    }

    // WebKit writes a selection as text, RTF or a web archive and never as HTML, so the print takes the archive, which keeps the selection's markup and images.
    func selectionArchive() -> Data? {
        guard let web, web.responds(to: #selector(NSServicesMenuRequestor.writeSelection(to:types:))) else { return nil }
        let board = Self.ownPasteboard()
        defer { board.releaseGlobally() }
        let archive = NSPasteboard.PasteboardType("com.apple.webarchive")
        guard (web as AnyObject).writeSelection?(to: board, types: [archive]) == true else { return nil }
        return board.data(forType: archive)
    }

    // WebKit's menu over a page's bare part has no Save As, Print or View Page Source, so Hush adds them where Chromium shows them.
    func dressPageMenu(_ menu: NSMenu) {
        guard onRefused == nil, PageMenuWords.bare(menu.items.map { ($0.identifier?.rawValue, $0.isSeparatorItem ? "" : $0.title) }) else { return }
        var at = menu.items.lastIndex { $0.title == "Inspect" || $0.identifier?.rawValue.hasSuffix("InspectElement") == true } ?? menu.items.count
        if at > 0, menu.items[at - 1].isSeparatorItem {
            menu.removeItem(at: at - 1)
            at -= 1
        }
        let items: [NSMenuItem] = [.separator(), own("Save As…", #selector(savePicked(_:))), own("Print…", #selector(printPicked(_:))), .separator(),
                                   own("View Page Source", canViewSource ? #selector(sourcePicked(_:)) : nil)]
        for item in items {
            menu.insertItem(item, at: at)
            at += 1
        }
    }

    // WebKit's PDF view pops its own menu on the window's content view past the UI delegate, so the page under the click adds Save As and Print to it, as Chromium's PDF menu has.
    static func dressPDFMenu(_ menu: NSMenu, _ event: NSEvent, _ view: NSView?) {
        guard let content = (event.window ?? view?.window)?.contentView, let frame = content.superview else { return }
        var view = content.hitTest(frame.convert(event.locationInWindow, from: nil))
        while let at = view, !(at is PageWebView) { view = at.superview }
        guard let page = (view as? PageWebView)?.owner, page.onRefused == nil else { return }
        guard page.displays(WebKitSPI.isDisplayingPDF) else {
            return Log.line("webkit: a page menu came past the UI delegate on a page that shows no PDF, so it shows whole")
        }
        let items: [NSMenuItem] = [page.own("Save As…", #selector(HushPage.savePicked(_:))), page.own("Print…", #selector(HushPage.printPicked(_:))), .separator()]
        for (at, item) in items.enumerated() { menu.insertItem(item, at: at) }
        PageMenuGate.arm(menu)
    }

    // AppKit dims an item with no action, which is how a page with no source shows View Page Source.
    private func own(_ title: String, _ action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func savePicked(_ sender: NSMenuItem) { if !closing { savePage() } }
    @objc private func printPicked(_ sender: NSMenuItem) { if !closing { printPage() } }
    @objc private func selectionPrintPicked(_ sender: NSMenuItem) { if !closing { printSelection() } }
    @objc private func sourcePicked(_ sender: NSMenuItem) { if !closing { viewSource() } }
    @objc private func undoPicked(_ sender: NSMenuItem) { if !closing { web?.undoManager?.undo() } }
    @objc private func redoPicked(_ sender: NSMenuItem) { if !closing { web?.undoManager?.redo() } }

    @objc private func imageAddressPicked(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address.absoluteString, forType: .string)
    }

    // WebKit's own Copy Link with Highlight lives only in its selection menu, so the link menu's item asks WebKit for the same directive.
    @objc private func highlightPicked(_ sender: NSMenuItem) {
        let directive = WebKitSPI.textFragmentDirective
        typealias Call = @convention(c) (NSObject, Selector, @escaping @convention(block) (AnyObject?) -> Void) -> Void
        guard let web, !closing, let ask = directive.imp(web, as: Call.self) else { return }
        ask(web, directive.selector) { made in
            let link = (made as? URL)?.absoluteString ?? made as? String
            MainActor.assumeIsolated {
                guard let link else { return Log.line("webkit: the selection gave no text fragment, so Copy Link to Highlight copied nothing") }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            }
        }
    }

    private func take(_ item: NSMenuItem, _ kind: LinkPick.Kind, _ link: URL) {
        item.representedObject = LinkPick(kind, link)
        item.target = self
        item.action = #selector(linkPicked(_:))
        item.isEnabled = true
    }

    @objc private func linkPicked(_ sender: NSMenuItem) {
        guard let pick = sender.representedObject as? LinkPick, !closing else { return }
        switch pick.kind {
        case .tab: openSeparately(pick.link, foreground: false, opening: .tab)
        case .split: openSeparately(pick.link, foreground: true, opening: .split)
        case .privately: Self.openPrivately(pick.link, self)
        case .search: openSeparately(pick.link, foreground: true, opening: .tab)
        case .image: if let search = ImageSearch.url(for: pick.link) { openSeparately(search, foreground: true, opening: .tab) }
        }
    }
}
