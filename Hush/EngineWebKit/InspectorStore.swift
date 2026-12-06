import AppKit
import Synchronization
import WebKit

// Web Inspector's own pages open on WebKit's default store under ~/Library/WebKit, outside the box, so its configuration gets one store of Hush's there.
enum InspectorStore {
    static let folder = "Web Inspector"
    private(set) static var dir: URL?
    private(set) static var store: WKWebsiteDataStore?
    private static let controller = "WKInspectorViewController"
    private static let getter = NSSelectorFromString("webViewConfiguration")
    private static let saidOffMain = Atomic(false)

    // Every Space's inspector shows the same pages, so one store serves them all and is made only when the first one opens.
    @MainActor static func install(in dataDir: URL) {
        guard dir == nil else { return }
        guard let kind = NSClassFromString(controller), let method = ownMethod(of: kind) else {
            return Log.line("webkit: \(controller)'s webViewConfiguration is missing, so Web Inspector keeps WebKit's own store")
        }
        dir = dataDir.appending(path: folder, directoryHint: .isDirectory)
        // The getter hands back an autoreleased configuration, so it passes through unmanaged with no retain or release here.
        typealias Get = @convention(c) (AnyObject, Selector) -> Unmanaged<WKWebViewConfiguration>?
        let original = unsafeBitCast(method_getImplementation(method), to: Get.self)
        let get: @convention(block) (AnyObject) -> Unmanaged<WKWebViewConfiguration>? = { inspector in
            let made = original(inspector, getter)
            guard let made else { return nil }
            guard Thread.isMainThread else {
                if !saidOffMain.exchange(true, ordering: .relaxed) {
                    Log.line("webkit: Web Inspector's configuration was asked for off the main thread, so that page keeps WebKit's own store")
                }
                return made
            }
            MainActor.assumeIsolated { made.takeUnretainedValue().websiteDataStore = shared() }
            return made
        }
        method_setImplementation(method, imp_implementationWithBlock(get))
    }

    // A method the class only inherits would swap its superclass's for every subclass, so only the controller's own counts.
    private static func ownMethod(of kind: AnyClass) -> Method? {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(kind, &count) else { return nil }
        defer { free(methods) }
        return UnsafeBufferPointer(start: methods, count: Int(count)).first { method_getName($0) == getter }
    }

    @MainActor private static func shared() -> WKWebsiteDataStore {
        if let store { return store }
        let made = HushEngine.store(in: dir!)
        StoreWatch.own(made)
        store = made
        return made
    }
}
