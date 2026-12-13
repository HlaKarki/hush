import AppKit
import WebKit

final class FrontendWatch: NSObject {
    private(set) var loaded = false
    @objc func inspectorFrontendLoaded(_ inspector: NSObject) { loaded = true }
}

enum DevToolsPanel {
    case elements, console, inspect, network
}

// No public call opens Web Inspector, so a page in the user's hands asks the web view's private inspector object.
extension HushPage {
    func toggleDevTools() {
        if inspectorShows { closeDevTools() } else { showInspector(.elements) }
    }

    func openDevTools(_ panel: DevToolsPanel) { showInspector(panel) }

    func toggleDevTools(_ panel: DevToolsPanel) {
        if inspectorShows, inspected == panel { closeDevTools() } else { showInspector(panel) }
    }

    func closeDevTools() {
        guard let web else { return }
        dropInspector(web)
    }

    var inspectorShows: Bool {
        if profile.testing { return InspectorAsks.shows(self) }
        guard inspectorArmed, let web, let inspector = Self.inspector(of: web) else { return false }
        return Self.flag(inspector, "isVisible")
    }

    // A view that leaves takes its inspector along, so no inspector stays attached to a view nobody holds.
    func detachInspector(_ view: WKWebView) {
        dropInspector(view)
        inspectorArmed = false
    }

    private func dropInspector(_ view: WKWebView) {
        inspected = nil
        if profile.testing { return InspectorAsks.close(self) }
        guard inspectorArmed, let inspector = Self.inspector(of: view), Self.flag(inspector, "isVisible") else { return }
        Self.call(inspector, "close")
        Log.line("Web Inspector closed")
    }

    private func showInspector(_ panel: DevToolsPanel) {
        guard onRefused == nil, !closing, let web else { return Log.line("no Web Inspector for this page") }
        arm(web)
        attachInspector()
        inspected = panel
        Log.line("Web Inspector asked for, \(panel)\(profile.testing ? ", recorded with nothing opened" : "")")
        // A test instance still looks the private calls up, so a WebKit that lost one says so in the log.
        let inspector = Self.inspector(of: web)
        if profile.testing { return InspectorAsks.show(self, "\(panel)") }
        guard let inspector else { return }
        switch panel {
        case .elements, .network:
            Self.call(inspector, "show")
        case .console:
            Self.call(inspector, "showConsole")
        case .inspect:
            Self.call(inspector, "show")
            if !Self.flag(inspector, "isElementSelectionActive") { Self.call(inspector, "toggleElementSelection") }
        }
    }

    // WebKit opens its inspector only for a page with developer extras on, and isInspectable alone leaves them off.
    private func arm(_ web: WKWebView) {
        guard !inspectorArmed else { return }
        inspectorArmed = true
        let preferences = web.configuration.preferences
        WebKitSPI.setDeveloperExtras.set(preferences, true)
        // An inspectable page shows in Safari's Develop menu, so a test instance's pages stay out of it.
        if !profile.testing { web.isInspectable = true }
    }

    // MARK: Page menu

    // WebKit lists Inspect Element only for a page with developer extras on, so Hush's own item stands in until then.
    func dressInspectItem(_ menu: NSMenu) {
        let own = menu.items.first { $0.identifier?.rawValue.hasSuffix("InspectElement") == true }
        guard onRefused == nil else {
            if let own { menu.removeItem(own) }
            return
        }
        if let own {
            inspectorArmed = true
            Log.line("page menu with WebKit's own Inspect Element")
            // WebKit's own item opens the inspector itself, so a test instance sends its pick to the record.
            if profile.testing {
                own.target = self
                own.action = #selector(inspectPicked(_:))
            }
            return
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        let item = NSMenuItem(title: "Inspect", action: #selector(inspectPicked(_:)), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    @objc private func inspectPicked(_ sender: NSMenuItem) { openDevTools(.inspect) }

    // MARK: Private WebKit calls

    private static let inspectorCalls = ["show", "showConsole", "close", "isVisible", "isElementSelectionActive", "toggleElementSelection"]
    private static let connectCalls = ["connect", "isConnected", "inspectorWebView", "setDelegate:"]

    // WebKit ignores the frontend's first bring to front after a connect, so the real inspector page loads with no window for a test to read.
    func connectedInspector(close: Bool) -> (store: WKWebsiteDataStore, loaded: Bool)? {
        guard profile.testing, let web else { return nil }
        arm(web)
        guard let inspector = Self.inspector(of: web), Self.connectCalls.allSatisfy({ inspector.responds(to: NSSelectorFromString($0)) }) else { return nil }
        if !Self.flag(inspector, "isConnected") {
            let watch = FrontendWatch()
            frontendWatch = watch
            inspector.perform(NSSelectorFromString("setDelegate:"), with: watch)
            Self.call(inspector, "connect")
        }
        guard let page = inspector.perform(NSSelectorFromString("inspectorWebView"))?.takeUnretainedValue() as? WKWebView else { return nil }
        let loaded = frontendWatch?.loaded == true
        // WebKit answers a connect late and loads the frontend then, which opens for real if the inspector closed before, so a close waits for that load.
        if close, loaded {
            Self.call(inspector, "close")
            inspector.perform(NSSelectorFromString("setDelegate:"), with: nil)
            frontendWatch = nil
        }
        return (page.configuration.websiteDataStore, loaded)
    }
    // Every inspector is one class, so its calls are checked on the first one.
    private static var inspectorShape: Bool?

    private static func inspector(of web: WKWebView) -> NSObject? {
        guard let inspector = WebKitSPI.inspector.object(web) as? NSObject else { return nil }
        if inspectorShape == nil {
            let gone = inspectorCalls.filter { !inspector.responds(to: NSSelectorFromString($0)) }
            inspectorShape = WebKitSPI.check(gone.isEmpty, "the inspector's \(gone.joined(separator: ", "))", "Web Inspector stays closed")
        }
        return inspectorShape == true ? inspector : nil
    }

    private static func call(_ inspector: NSObject, _ name: String) {
        let selector = NSSelectorFromString(name)
        typealias Call = @convention(c) (NSObject, Selector) -> Void
        unsafeBitCast(inspector.method(for: selector), to: Call.self)(inspector, selector)
    }

    private static func flag(_ inspector: NSObject, _ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(inspector.method(for: selector), to: Call.self)(inspector, selector)
    }
}
