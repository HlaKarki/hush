import Foundation

// One message from an app's helper to an extension.
public enum NativeMessage {
    // The thread that reads a helper runs out of stack near 460 nested objects, so a message stops at under half of that.
    public static let maxDepth = 200

    public static func read(_ body: Data) -> Any? {
        guard JSONNesting.fits(body, within: maxDepth) else { return nil }
        return try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
    }
}
