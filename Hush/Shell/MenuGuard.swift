import AppKit

// AppKit puts a menu on a screen wherever its view sits, so a menu a test instance popped would show over the user's work.
@MainActor
enum MenuGuard {
    struct Pop {
        let entry: String
        let items: [String]
        let view: String
        let window: String
    }

    private(set) static var pops: [Pop] = []

    // It goes in before PageMenuGate wraps popUpContextMenu, so a menu the gate lets through lands here too.
    static func install() {
        let context: @convention(block) (AnyObject, NSMenu, NSEvent, NSView?) -> Void = { _, menu, _, view in
            MainActor.assumeIsolated { record("popUpContextMenu:withEvent:forView:", menu, view) }
        }
        let font: @convention(block) (AnyObject, NSMenu, NSEvent, NSView?, NSFont?) -> Void = { _, menu, _, view, _ in
            MainActor.assumeIsolated { record("popUpContextMenu:withEvent:forView:withFont:", menu, view) }
        }
        let positioning: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, _, _, view in
            MainActor.assumeIsolated { record("popUpMenuPositioningItem:atLocation:inView:", menu, view) }
            return false
        }
        let swaps: [(String, Method?, AnyObject)] = [
            ("popUpContextMenu:withEvent:forView:", class_getClassMethod(NSMenu.self, #selector(NSMenu.popUpContextMenu(_:with:for:))), context as AnyObject),
            ("popUpContextMenu:withEvent:forView:withFont:", class_getClassMethod(NSMenu.self, #selector(NSMenu.popUpContextMenu(_:with:for:with:))), font as AnyObject),
            ("popUpMenuPositioningItem:atLocation:inView:", class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))), positioning as AnyObject),
        ]
        for (name, method, block) in swaps {
            guard let method else {
                Log.line("FAIL no NSMenu \(name) to guard, so a test instance could pop a real menu")
                continue
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
        // A path past those three still starts tracking, so the guard ends it at once and says where it came from.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                menu.cancelTrackingWithoutAnimation()
                record("menu tracking", menu, nil)
            }
        }
    }

    private static func record(_ entry: String, _ menu: NSMenu, _ view: NSView?) {
        let window = view?.window.map { "\(type(of: $0)) at \(Int($0.frame.minX)),\(Int($0.frame.minY))" } ?? "no window"
        let pop = Pop(entry: entry, items: menu.items.map { $0.isSeparatorItem ? "" : $0.title },
                      view: view.map { "\(type(of: $0))" } ?? "no view", window: window)
        pops.append(pop)
        let titles = pop.items.filter { !$0.isEmpty }.prefix(12).joined(separator: ", ")
        Log.line("FAIL native menu in a test instance: \(entry) with \(titles.isEmpty ? "no items" : titles) from \(pop.view) in \(window)")
    }
}
