import AppKit
import HushCore

// The main menu's commands that the command bar can run, with the titles and enabled states they have right now.
@MainActor
enum MenuCommands {
    struct Entry {
        let command: Command
        let item: NSMenuItem
    }

    // The bar's own field would take the editing commands, New Tab is the bar itself, and the window list names no command.
    private static let skipped: Set<Selector> = [
        Selector(("undo:")), Selector(("redo:")), #selector(NSText.cut(_:)), #selector(NSText.copy(_:)),
        #selector(NSText.paste(_:)), Selector(("pasteAndMatchStyle:")), #selector(NSText.selectAll(_:)),
        #selector(AppController.newTab(_:)), #selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(AppController.undoOrReopen(_:)),
    ]

    // A title can miss the word a person types for it, so these actions answer to more words.
    private static let keywords: [Selector: [String]] = [
        #selector(AppController.showWhatsNew(_:)): ["changelog", "release", "notes", "updates"],
    ]

    static func list(_ menu: NSMenu) -> [Entry] {
        var found: [Entry] = []
        walk(menu, path: "", name: menu.title, into: &found)
        return found
    }

    private static func walk(_ menu: NSMenu, path: String, name: String, into found: inout [Entry]) {
        // AppKit fills a delegate's menu only when it opens or a Cmd key comes in, so a bar opened by a click asks the delegate itself.
        menu.delegate?.menuNeedsUpdate?(menu)
        // update() runs validateMenuItem, which sets each item's current title and enabled state.
        menu.update()
        // An alternate is the item above it with Option held, so listing it would show that command twice.
        for (index, item) in menu.items.enumerated() where !item.isSeparatorItem && !item.isHidden && !item.isAlternate {
            let id = path.isEmpty ? "\(index)" : "\(path).\(index)"
            if let submenu = item.submenu {
                walk(submenu, path: id, name: item.title, into: &found)
                continue
            }
            guard item.isEnabled, let action = item.action, !skipped.contains(action) else { continue }
            let key = shortcut(item)
            found.append(Entry(command: Command(id: id, title: item.title, detail: key.isEmpty ? name : "\(name), \(key)",
                                                keywords: keywords[action] ?? []),
                               item: item))
        }
    }

    static func shortcut(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        return ShortcutLabel.text(key: item.keyEquivalent, function: flags.contains(.function), control: flags.contains(.control),
                                  option: flags.contains(.option), shift: flags.contains(.shift), command: flags.contains(.command))
    }

    // A control's tooltip takes its shortcut from the menu item that runs the same action, so the two can't disagree.
    static func tip(_ title: String, _ action: Selector, tag: Int? = nil) -> String {
        guard let menu = NSApp.mainMenu, let item = visible(action, tag: tag, in: menu) else { return title }
        let key = shortcut(item)
        return key.isEmpty ? title : "\(title) \(key)"
    }

    // A hidden item only gives an action a second key, so the tooltip names the one the menu shows.
    private static func visible(_ action: Selector, tag: Int?, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items where !item.isHidden {
            if let submenu = item.submenu, let found = visible(action, tag: tag, in: submenu) { return found }
            if item.action == action, tag == nil || item.tag == tag { return item }
        }
        return nil
    }

    // A command runs only if it can still run, since the page may have changed since the bar listed it.
    static func run(_ item: NSMenuItem) {
        guard let menu = item.menu else { return NSSound.beep() }
        menu.update()
        let index = menu.index(of: item)
        guard index >= 0, item.isEnabled else { return NSSound.beep() }
        menu.performActionForItem(at: index)
    }
}
