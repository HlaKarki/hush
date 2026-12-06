import Foundation

public enum ExtensionStorage {
    // WebKit kept a controller's data at Library/WebKit/<bundle id>/WebExtensions/<IDENTIFIER IN CAPITALS>, so a profile from before the box
    // is found from its controller alone.
    public static func folder(library: URL, bundleID: String, controller: UUID) -> URL? {
        guard !bundleID.isEmpty, bundleID != ".", bundleID != "..", !bundleID.contains("/") else { return nil }
        return library.appending(path: "WebKit", directoryHint: .isDirectory)
            .appending(path: bundleID, directoryHint: .isDirectory)
            .appending(path: "WebExtensions", directoryHint: .isDirectory)
            .appending(path: controller.uuidString.uppercased(), directoryHint: .isDirectory)
    }

    // A profile's extension data sits in its folder beside its store, so the box holds it and a deleted profile's folder takes it along.
    public static func folder(inProfile profile: URL) -> URL { profile.appending(path: "WebExtensions", directoryHint: .isDirectory) }

    // WebKit names an extension's folder by its id, so only a plain id names one and nothing else in the profile can go.
    public static func folder(in storage: URL, of id: String) -> URL? {
        guard (1...64).contains(id.count), id.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) }) else { return nil }
        return storage.appending(path: id, directoryHint: .isDirectory)
    }

    // An id installed again holds live data in its folder, so only an id still out has a folder to sweep.
    public static func leftovers(_ removed: [String], installed: Set<String>, in storage: URL) -> [(id: String, folder: URL)] {
        Set(removed).subtracting(installed).sorted().compactMap { id in folder(in: storage, of: id).map { (id: id, folder: $0) } }
    }
}
