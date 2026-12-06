import Foundation

// The profiles Hush made, since WebKit lists no data stores by name, with the deleted ones whose files are still on the disk.
public struct ProfileList: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let folder: String
        public let name: String
        // nil when the folder is the store's id, as every profile the list made itself is.
        public var store: String?
        // WebKit refuses to remove a store it still holds, so a deleted profile stays listed until its files are gone.
        public var removing: Bool?

        public var storeID: UUID? { UUID(uuidString: store ?? folder) }
    }

    private var all: [Entry] = []

    public init() {}

    public init(data: Data) throws { all = try JSONDecoder().decode([Entry].self, from: data) }

    public var data: Data { (try? JSONEncoder().encode(all)) ?? Data() }

    public var entries: [Entry] { all.filter { $0.removing != true } }
    public var waiting: [Entry] { all.filter { $0.removing == true } }

    // A spaces file can name a folder the earlier Chromium build made, like Default, so that folder keeps its name and gets a store id of its own.
    // A folder that waits for its removal still holds the deleted profile's data, so a profile asked for there gets a folder of its own.
    public mutating func add(name: String, folder: String? = nil, id: UUID = UUID()) -> Entry {
        let asked = folder.flatMap { folder in waiting.contains { $0.folder == folder } ? nil : folder }
        let entry = Entry(folder: asked ?? id.uuidString, name: name, store: asked == nil ? nil : id.uuidString)
        all.append(entry)
        return entry
    }

    // A folder the list never made can still hold files, so it waits too.
    public mutating func remove(_ folder: String) {
        if let index = all.firstIndex(where: { $0.folder == folder && $0.removing != true }) {
            all[index].removing = true
        } else if !all.contains(where: { $0.folder == folder }) {
            all.append(Entry(folder: folder, name: "", store: nil, removing: true))
        }
    }

    // A folder made again after its delete holds the new profile's files, so only the old store goes.
    public func clearsFolder(_ entry: Entry) -> Bool { !entries.contains { $0.folder == entry.folder } }

    public mutating func cleared(_ entry: Entry) {
        all.removeAll { $0 == entry && $0.removing == true }
    }
}
