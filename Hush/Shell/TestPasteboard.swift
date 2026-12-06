import AppKit

// The engine and AppKit read and write the general pasteboard, so a test instance points it at a pasteboard of its own
// before the engine starts, and a scenario never touches what the user copied.
enum TestPasteboard {
    static let board = NSPasteboard(name: .init("dev.hla.hush.test.\(getpid())"))

    @MainActor
    static func install() {
        guard let method = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)) else {
            return Log.line("FAIL no generalPasteboard to point at the test pasteboard")
        }
        let own = board
        let general: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        method_setImplementation(method, imp_implementationWithBlock(general))
        // WebKit opens the general pasteboard by its name for a page's copy and paste, so that name leads here too.
        let named = NSSelectorFromString("pasteboardWithName:")
        guard let byName = class_getClassMethod(NSPasteboard.self, named) else {
            return Log.line("FAIL no pasteboardWithName: to point at the test pasteboard")
        }
        typealias Make = @convention(c) (AnyObject, Selector, NSPasteboard.Name) -> NSPasteboard
        let make = unsafeBitCast(method_getImplementation(byName), to: Make.self)
        let pick: @convention(block) (AnyObject, NSPasteboard.Name) -> NSPasteboard = { type, name in
            name == .general ? own : make(type, named, name)
        }
        method_setImplementation(byName, imp_implementationWithBlock(pick))
    }

    // A named pasteboard outlives the app until it is released, so each test run would leave one behind.
    static func release() { board.releaseGlobally() }
}
