import AppKit
import WebKit

// A view whose configuration names no store opens on WebKit's default one, outside every profile and the box, so a test instance fails on one.
enum StoreWatch {
    private static let made = NSHashTable<WKWebsiteDataStore>.weakObjects()
    // Only a test instance starts the watch, so the user's build keeps no list.
    private static var watching = false
    static let testSwitch = "--hush-default-store-view"

    static func own(_ store: WKWebsiteDataStore) { if watching { made.add(store) } }

    // WebKit builds some views itself, so the watch sits on WKWebView's own init.
    static func install() {
        guard !watching else { return }
        watching = true
        let selector = #selector(WKWebView.init(frame:configuration:))
        guard let method = class_getInstanceMethod(WKWebView.self, selector) else {
            return Log.line("FAIL webkit: WKWebView has no initWithFrame:configuration:, so no test sees which store a view opens")
        }
        // An init consumes its receiver and hands back an owned result, so both pass through unmanaged with no retain or release here.
        typealias Make = @convention(c) (Unmanaged<WKWebView>, Selector, CGRect, Unmanaged<WKWebViewConfiguration>) -> Unmanaged<WKWebView>?
        let original = unsafeBitCast(method_getImplementation(method), to: Make.self)
        let make: @convention(block) (Unmanaged<WKWebView>, CGRect, Unmanaged<WKWebViewConfiguration>) -> Unmanaged<WKWebView>? = { view, frame, conf in
            let result = original(view, selector, frame, conf)
            if let result { MainActor.assumeIsolated { check(result.takeUnretainedValue()) } }
            return result
        }
        method_setImplementation(method, imp_implementationWithBlock(make))
    }

    @MainActor private static func check(_ view: WKWebView) {
        let store = view.configuration.websiteDataStore
        guard store.isPersistent, !made.contains(store) else { return }
        Log.line("FAIL webkit: a \(type(of: view)) opened on a store Hush didn't make, such as WebKit's default one outside every profile")
    }
}
