import AppKit

// The Extensions menu's items after the three fixed ones: one submenu per extension in the shown Space, built when the menu opens.
@MainActor
final class ExtensionsMenu: NSObject, NSMenuDelegate {
    static let fixed = 3

    struct Row: Equatable {
        let id: String
        let name: String
        let on: Bool
        let acts: Bool
        let options: Bool
        let pinned: Bool
        let icon: NSImage?

        static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.on == rhs.on && lhs.acts == rhs.acts && lhs.options == rhs.options && lhs.pinned == rhs.pinned
        }
    }

    private let window: () -> BrowserWindow?
    private var built: [Row] = []

    init(window: @escaping () -> BrowserWindow?) {
        self.window = window
    }

    static func rows(in window: BrowserWindow) -> [Row] {
        guard let browser = window.shownBrowser else { return [] }
        let actions = browser.actions
        return browser.profile.installedExtensions().map { item in
            let action = actions.first { $0.id == item.id }
            return Row(id: item.id, name: item.name, on: item.enabled, acts: action != nil,
                       options: item.enabled && browser.profile.extensionHasOptions(item.id), pinned: action?.pinned != nil, icon: action?.icon)
        }
    }

    // AppKit asks again on every Cmd key while the command bar holds the items it listed, so the items change only with the rows.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let rows = window().map { Self.rows(in: $0) } ?? []
        guard rows != built || (menu.items.count > Self.fixed) != !rows.isEmpty else { return }
        built = rows
        while menu.items.count > Self.fixed { menu.removeItem(at: Self.fixed) }
        guard !rows.isEmpty else { return }
        menu.addItem(.separator())
        rows.forEach { menu.addItem(Self.submenu($0)) }
    }

    private static func submenu(_ row: Row) -> NSMenuItem {
        let inner = NSMenu(title: row.name)
        if row.on {
            if row.acts { inner.addItem(item("Open \(row.name)", #selector(AppController.runExtension(_:)), row.id)) }
            if row.options { inner.addItem(item("\(row.name) Options", #selector(AppController.extensionOptions(_:)), row.id)) }
            if row.acts {
                let pin = item("Show \(row.name) in Toolbar", #selector(AppController.pinExtension(_:)), row.id)
                pin.state = row.pinned ? .on : .off
                inner.addItem(pin)
            }
            if !inner.items.isEmpty { inner.addItem(.separator()) }
        }
        inner.addItem(item(row.on ? "Turn Off \(row.name)" : "Turn On \(row.name)", #selector(AppController.toggleExtension(_:)), row.id))
        let holder = NSMenuItem(title: row.name, action: nil, keyEquivalent: "")
        holder.submenu = inner
        holder.image = row.icon.map { icon in
            let small = icon.copy() as! NSImage
            small.size = NSSize(width: 16, height: 16)
            return small
        }
        return holder
    }

    private static func item(_ title: String, _ action: Selector, _ id: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.representedObject = id
        return entry
    }
}
