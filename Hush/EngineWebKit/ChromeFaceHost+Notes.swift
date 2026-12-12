import AppKit
import HushCore
import WebKit

extension ChromeFaceHost {
    func noteKey(_ id: String, _ note: String) -> String { "ext-\(id)-\(note)" }

    func fields(of asked: [String: Any]) -> [String: Any] {
        asked.filter { ["type", "title", "message", "contextMessage", "buttons", "items", "progress", "iconPath", "iconData"].contains($0.key) && !($0.value is NSNull) }
    }

    func show(_ face: Face, _ nid: String) {
        guard let note = face.notes[nid], let owner else { return }
        let id = face.id
        let type = note["type"] as? String
        // macOS draws neither a list nor a bar, so a list's items and a progress note's percent become lines of the message.
        let items = type == "list" ? (note["items"] as? [[String: Any]] ?? []).prefix(10).map { item in
            [item["title"] as? String, item["message"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        } : []
        let percent = type == "progress" ? ((note["progress"] as? NSNumber)?.intValue).map { "\(min(max($0, 0), 100))%" } : nil
        let message = ([note["message"] as? String] + items + [percent, note["contextMessage"] as? String]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        let made = SiteNote(key: noteKey(id, nid), title: note["title"] as? String ?? "", message: message,
                            context: owner.name(of: id) ?? "", icon: icon(note, of: id),
                            buttons: Array(strings(note["buttons"]).prefix(2)), profile: profile, home: owner.profile,
                            clicked: { [weak self] button in
                                // macOS takes the banner down at a click, so the note leaves getAll with it.
                                self?.faces[id]?.notes[nid] = nil
                                if let button { self?.push(id, "notifications.onButtonClicked", [nid, button]) }
                                else { self?.push(id, "notifications.onClicked", [nid]) }
                            },
                            closed: { [weak self] byUser in
                                guard self?.faces[id]?.notes.removeValue(forKey: nid) != nil else { return }
                                self?.push(id, "notifications.onClosed", [nid, byUser])
                            })
        owner.engine?.siteNotes.show(made)
    }

    func icon(_ note: [String: Any], of id: String) -> NSImage? {
        if let text = note["iconData"] as? String {
            // An image past 1 MB is no icon, so Hush never decodes one.
            guard text.utf8.count <= (Self.iconMost / 3 + 1) * 4, let data = Data(base64Encoded: text), data.count <= Self.iconMost else { return nil }
            return NSImage(data: data)
        }
        guard let path = note["iconPath"] as? String, let root = owner?.path(of: id) else { return nil }
        let base = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
        let file = base.appending(path: String(path.drop { $0 == "/" })).standardizedFileURL
        // The path comes from the extension, so a file outside its own folder never loads.
        guard file.path.hasPrefix(base.path + "/") else { return nil }
        return NSImage(contentsOf: file)
    }
}
