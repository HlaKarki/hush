import WebKit

enum ScriptWorld {
    // An element's name takes the place of a member of document or of its form in any world that leaves this on, so every world Hush makes comes from here.
    @MainActor static func make(_ name: String, handles: Bool = false) -> WKContentWorld {
        guard #available(macOS 27.0, *) else { return .world(name: name) }
        let setup = WKContentWorld.Configuration()
        setup.legacyBuiltinOverridesEnabled = false
        setup.jsHandleCreationEnabled = handles
        setup.isInspectable = false
        return WKContentWorld(configuration: setup)
    }
}
