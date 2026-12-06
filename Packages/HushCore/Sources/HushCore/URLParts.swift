import Foundation

extension URL {
    // The address with nothing from the first # on, so two links that differ only in their fragment match.
    public var withoutFragment: String {
        let text = absoluteString
        guard let hash = text.firstIndex(of: "#") else { return text }
        return String(text[..<hash])
    }

    // What a prompt or a dialog title names: the host, and the port only when the address spells one.
    public var site: String? {
        guard let host = host() else { return nil }
        return port.map { "\(host):\($0)" } ?? host
    }
}
