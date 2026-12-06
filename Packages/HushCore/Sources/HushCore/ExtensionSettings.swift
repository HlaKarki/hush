// Chrome's chrome.privacy settings, which an extension holding the privacy permission reads and sets (types.ChromeSetting).
// Hush keeps each setting per profile, and the extension that set it last controls it until it clears it or goes.
public struct ExtensionSettings: Codable, Equatable, Sendable {
    // The four password and autofill switches under privacy.services, each on by default as in Chrome.
    public static let names: Set<String> = ["services.passwordSavingEnabled", "services.autofillEnabled",
                                            "services.autofillAddressEnabled", "services.autofillCreditCardEnabled"]

    public enum Level: String, Sendable {
        case controllable = "controllable_by_this_extension"
        case controlled = "controlled_by_this_extension"
        case byOthers = "controlled_by_other_extensions"
    }

    private struct Held: Codable, Equatable, Sendable {
        let id: String
        let value: Bool
    }

    // Each setting's holders in the order they set it, so a clear hands control back to the one before.
    private var held: [String: [Held]] = [:]

    public init() {}

    public func get(_ name: String, for id: String) -> (value: Bool, level: Level) {
        let list = held[name] ?? []
        let value = list.last?.value ?? true
        guard let last = list.last else { return (value, .controllable) }
        return (value, last.id == id ? .controlled : .byOthers)
    }

    // The value every extension and the browser read now.
    public func value(_ name: String) -> Bool { held[name]?.last?.value ?? true }

    // Answers whether the value everyone reads changed.
    @discardableResult
    public mutating func set(_ name: String, to value: Bool, by id: String) -> Bool {
        let before = self.value(name)
        var list = held[name] ?? []
        list.removeAll { $0.id == id }
        list.append(Held(id: id, value: value))
        held[name] = list
        return self.value(name) != before
    }

    @discardableResult
    public mutating func clear(_ name: String, by id: String) -> Bool {
        let before = value(name)
        held[name]?.removeAll { $0.id == id }
        if held[name]?.isEmpty == true { held[name] = nil }
        return value(name) != before
    }

    // An extension that goes gives up every setting it held, as Chrome reverts them. Answers the names whose value changed.
    public mutating func remove(_ id: String) -> [String] {
        held.keys.sorted().filter { clear($0, by: id) }
    }
}
