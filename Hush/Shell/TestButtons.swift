import AppKit

// A test can't hold the user's mouse button, so a test instance answers NSEvent's pressed buttons from `held` when a scenario sets it.
// It goes in before any other swizzle of the same method, so code that wraps the buttons later reads this as the hardware.
enum TestButtons {
    nonisolated(unsafe) static var held: Int?

    @MainActor
    static func install() {
        let selector = #selector(getter: NSEvent.pressedMouseButtons)
        guard let method = class_getClassMethod(NSEvent.self, selector) else {
            return Log.line("FAIL no pressedMouseButtons to stand in for")
        }
        typealias Read = @convention(c) (AnyObject, Selector) -> Int
        let hardware = unsafeBitCast(method_getImplementation(method), to: Read.self)
        let read: @convention(block) (AnyObject) -> Int = { owner in held ?? hardware(owner, selector) }
        method_setImplementation(method, imp_implementationWithBlock(read))
    }
}
