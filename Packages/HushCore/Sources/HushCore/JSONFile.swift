import Foundation

// Every store's file read and write, so a file the user broke is kept the same way wherever it lives.
public enum JSONFile {
    // A missing file reads as all nil. An unreadable one moves aside, since writing over it would lose what the user can still fix.
    public static func read<T: Decodable>(_ type: T.Type, from file: URL, decoder: JSONDecoder = JSONDecoder()) -> (value: T?, aside: URL?, error: Error?) {
        guard let data = try? Data(contentsOf: file) else { return (nil, nil, nil) }
        do {
            return (try decoder.decode(type, from: data), nil, nil)
        } catch {
            return (nil, moveAside(file), error)
        }
    }

    @discardableResult
    public static func moveAside(_ file: URL) -> URL {
        let aside = file.deletingPathExtension().appendingPathExtension("broken.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        return aside
    }

    public static func write<T: Encodable>(_ value: T, to file: URL, pretty: Bool = true) throws {
        let encoder = JSONEncoder()
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        try encoder.encode(value).write(to: file, options: .atomic)
    }
}
