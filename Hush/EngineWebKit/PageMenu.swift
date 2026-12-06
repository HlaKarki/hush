import AppKit
import HushCore

// WebKit pops its page menu itself, so Hush trims the menu on its way to AppKit.
@MainActor
enum PageMenuGate {
    static weak var presenter: PageMenuPresenter?
    // An engine whose page can pop a menu past its delegate says here whether an agent is behind that menu.
    static var refusedForAgent: (NSMenu, NSView?) -> Bool = { _, _ in false }
    // An engine whose page pops a menu past its delegate, as WebKit's PDF view does, can dress and arm that menu here.
    static var unarmed: (NSMenu, NSEvent, NSView?) -> Void = { _, _, _ in }
    private typealias PopUp = @convention(c) (AnyObject, Selector, NSMenu, NSEvent, NSView?) -> Void
    private static let selector = #selector(NSMenu.popUpContextMenu(_:with:for:))
    private static var original: PopUp?
    private static var kept: [Int]?
    private static var armedCount = 0

    static func install() {
        guard original == nil else { return }
        guard let method = class_getClassMethod(NSMenu.self, selector) else {
            return Log.line("FAIL no NSMenu popUpContextMenu to gate, so page menus show every item")
        }
        let gate: @convention(block) (AnyObject, NSMenu, NSEvent, NSView?) -> Void = { owner, menu, event, view in
            MainActor.assumeIsolated { popUp(owner, menu, event, view) }
        }
        original = unsafeBitCast(method_setImplementation(method, imp_implementationWithBlock(gate)), to: PopUp.self)
    }

    // The menu pops in the same main-queue turn, so the arm never outlives that turn.
    static func arm(_ menu: NSMenu) {
        kept = PageMenuItems.keep(separators: menu.items.map(\.isSeparatorItem))
        armedCount = menu.items.count
        DispatchQueue.main.async { kept = nil }
    }

    private static func popUp(_ owner: AnyObject, _ menu: NSMenu, _ event: NSEvent, _ view: NSView?) {
        let show = { original?(owner, selector, menu, event, view) ?? () }
        if refusedForAgent(menu, view) { return }
        if kept == nil { unarmed(menu, event, view) }
        // A test instance's MenuGuard sits under show, so a menu with nothing armed fails the run there.
        guard let keep = kept else { return show() }
        kept = nil
        if menu.items.count == armedCount {
            for index in menu.items.indices.reversed() where !keep.contains(index) { menu.removeItem(at: index) }
        } else {
            Log.line("FAIL the page menu has \(menu.items.count) items, not the \(armedCount) it was armed with, so it shows whole")
        }
        guard let presenter else { return show() }
        presenter.present(menu, show: show)
    }
}
