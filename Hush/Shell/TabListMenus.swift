import AppKit
import HushCore

// The context menus of the list, its rows and its folders.
extension TabListView {
    func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        let chosen = selection
        if chosen.count > 1, chosen.contains(id) {
            if offersClaude {
                menu.addItem(ClosureItem("Ask Claude About \(chosen.count) Tabs") { [weak self] in self?.sidebar?.actions?.askAbout(tabs: chosen) })
            }
            menu.addItem(ClosureItem("Copy \(chosen.count) Links") { [weak self] in self?.sidebar?.actions?.copyLinks(tabs: chosen) })
            if chosen.count <= TabList.splitLimit {
                menu.addItem(ClosureItem("Open in Split View") { [weak self] in self?.sidebar?.actions?.splitSelection(chosen) })
            }
            menu.addItem(ClosureItem("New Folder with \(chosen.count) Tabs") { [weak self] in
                self?.gliding(.move) { self?.sidebar?.actions?.folderFromSelection(chosen) }
            })
            if let move = moveToSpace(from: model.space, title: "Move \(chosen.count) Tabs to Space", pick: { [weak self] in self?.sidebar?.actions?.moveSelection(chosen, toSpace: $0) }) {
                menu.addItem(move)
            }
            menu.addItem(.separator())
            menu.addItem(ClosureItem("Close \(chosen.count) Tabs") { [weak self] in self?.sidebar?.actions?.closeSelection(chosen) })
            return menu
        }
        dropPicks()
        menu.addItem(ClosureItem("Copy Link") { [weak self] in self?.sidebar?.actions?.copyLink(tab: id) })
        menu.addItem(ClosureItem("Duplicate Tab") { [weak self] in self?.sidebar?.actions?.duplicateTab(id) })
        let favorite = model.favorites.contains { $0.id == id }
        if !favorite {
            menu.addItem(ClosureItem("Rename Tab") { [weak self] in self?.rows[id]?.beginRename() })
        }
        let shownSplit = model.active.flatMap { active in model.splits.first { $0.contains(active) } }
        let shownFavorite = model.favorites.contains { $0.id == model.active }
        if let active = model.active, active != id, shownSplit?.contains(id) != true, !favorite, !shownFavorite {
            menu.addItem(ClosureItem("Open in Split View") { [weak self] in self?.sidebar?.actions?.splitTab(id) })
        }
        if inSplit(id) {
            menu.addItem(ClosureItem("Separate All Tabs") { [weak self] in self?.sidebar?.actions?.dissolve(id) })
        }
        let home = model.favorites.first { $0.id == id }?.home ?? model.space
        if let move = moveToSpace(from: home, pick: { [weak self] in self?.sidebar?.actions?.moveTab(id, toSpace: $0) }) { menu.addItem(move) }
        if !model.folders.isEmpty, !favorite {
            let folders = NSMenu()
            for folder in model.folders {
                let item = ClosureItem(folder.name) { [weak self] in self?.gliding(.move) { self?.sidebar?.actions?.moveToFolder(id, into: folder.id) } }
                item.indentationLevel = min(folder.depth, 15)
                folders.addItem(item)
            }
            let move = NSMenuItem(title: "Move to Folder", action: nil, keyEquivalent: "")
            move.submenu = folders
            menu.addItem(move)
        }
        menu.addItem(.separator())
        let pinned = model.pinned.contains { $0.id == id }
        let row = (model.favorites + model.pinned + model.open).first { $0.id == id }
        if favorite {
            // Removing keeps the tab as the first pinned one, so nothing closes.
            menu.addItem(ClosureItem("Remove from Favorites") { [weak self] in
                self?.gliding(.move) { self?.sidebar?.actions?.move(id, to: .pinned(folder: nil, index: 0)) }
            })
        } else {
            menu.addItem(ClosureItem(pinned ? "Unpin Tab" : "Pin Tab") { [weak self] in self?.gliding(.move) { self?.sidebar?.actions?.togglePin(id) } })
            menu.addItem(ClosureItem("Add to Favorites") { [weak self] in self?.gliding(.move) { self?.sidebar?.actions?.move(id, to: .favorite(.max)) } })
        }
        if let line = model.shelf.first(where: { $0.id == id }) {
            menu.addItem(ClosureItem("New Folder") { [weak self] in self?.sidebar?.actions?.newFolder(in: line.folder, at: line.index + 1) })
        }
        if pinned || favorite, row?.away == true {
            let kind = favorite ? "Favorite" : "Pinned"
            menu.addItem(ClosureItem("Back to \(kind) URL") { [weak self] in self?.sidebar?.actions?.goHome(id) })
            menu.addItem(ClosureItem("Update \(kind) URL") { [weak self] in self?.sidebar?.actions?.setHome(id) })
        }
        if pinned, row?.loaded == false {
            menu.addItem(ClosureItem("Remove Tab") { [weak self] in self?.sidebar?.actions?.removePinned(id) })
        } else {
            menu.addItem(ClosureItem("Close Tab") { [weak self] in self?.sidebar?.actions?.closeFromList(id) })
        }
        if let index = model.open.firstIndex(where: { $0.id == id }), index + 1 < model.open.count {
            menu.addItem(ClosureItem("Close Tabs Below") { [weak self] in self?.sidebar?.actions?.closeTabs(below: id) })
        }
        menu.addItem(.separator())
        if row?.loaded == true {
            menu.addItem(ClosureItem(row?.audio == .muted ? "Unmute Tab" : "Mute Tab") { [weak self] in self?.sidebar?.actions?.toggleMute(tab: id) })
            menu.addItem(.separator())
        }
        if offersClaude {
            if let title = row?.handTitle {
                menu.addItem(ClosureItem(title) { [weak self] in self?.sidebar?.actions?.toggleDrive(tab: id) })
            }
            menu.addItem(ClosureItem(row?.lent == nil ? "Lend to Claude" : "Stop Lending") { [weak self] in self?.sidebar?.actions?.toggleLend(tab: id) })
            if row?.lent != nil {
                let acts = ClosureItem("Allow Claude to Act") { [weak self] in self?.sidebar?.actions?.toggleLendActions(tab: id) }
                acts.state = row?.acts == true ? .on : .off
                menu.addItem(acts)
            }
            menu.addItem(.separator())
        }
        menu.addItem(ClosureItem("Reset Site Permissions") { [weak self] in self?.sidebar?.actions?.resetPermissions(tab: id) })
        return menu
    }

    func folderMenu(for id: String) -> NSMenu {
        let menu = NSMenu()
        let look = looks[id]
        let empty = look?.tabs == 0
        // A view item draws no title, so the title is only what a test and VoiceOver find the colors by.
        let color = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
        color.view = SpaceColorPicker(colors: SpaceColor.palette, picked: look?.colorName) { [weak self] hex in
            self?.sidebar?.actions?.setFolderColor(id, hex)
        }
        menu.addItem(color)
        if look?.color != nil { menu.addItem(ClosureItem("Remove Color") { [weak self] in self?.sidebar?.actions?.setFolderColor(id, nil) }) }
        menu.addItem(ClosureItem("Change Icon…") { [weak self] in self?.sidebar?.actions?.askFolderIcon(id) })
        if look?.icon != nil { menu.addItem(ClosureItem("Use Folder Icon") { [weak self] in self?.sidebar?.actions?.clearFolderIcon(id) }) }
        menu.addItem(.separator())
        menu.addItem(ClosureItem("New Tab in Folder") { [weak self] in self?.sidebar?.actions?.newTab(inFolder: id) })
        menu.addItem(ClosureItem("New Subfolder") { [weak self] in self?.sidebar?.actions?.newFolder(in: id, at: .max) })
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Rename Folder") { [weak self] in self?.folderRows[id]?.beginRename() })
        if offersClaude {
            menu.addItem(ClosureItem("Chat With Folder", dim: empty) { [weak self] in self?.sidebar?.actions?.chatWithFolder(id) })
        }
        menu.addItem(ClosureItem("Copy All Links", dim: empty) { [weak self] in self?.sidebar?.actions?.copyFolderLinks(id) })
        if let move = moveToSpace(from: model.space, pick: { [weak self] in self?.sidebar?.actions?.moveFolder(id, toSpace: $0) }) { menu.addItem(move) }
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Separate Tabs", dim: empty) { [weak self] in self?.sidebar?.actions?.separateFolder(id) })
        menu.addItem(ClosureItem("Delete Folder") { [weak self] in self?.sidebar?.actions?.deleteFolder(id) })
        return menu
    }

    // With one Space there's nowhere to move to, so the menu goes without the item.
    func moveToSpace(from home: String?, title: String = "Move to Space", pick: @escaping (String) -> Void) -> NSMenuItem? {
        let others = model.spaces.filter { $0.id != home }
        guard !others.isEmpty else { return nil }
        let spaces = NSMenu()
        for space in others { spaces.addItem(ClosureItem(space.name) { pick(space.id) }) }
        let move = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        move.submenu = spaces
        return move
    }

    // Rows bring their own menus, so this one shows on bare list, and the Space's name takes the Space's menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        if !spaceTitle.isHidden, spaceTitle.frame.contains(convert(event.locationInWindow, from: nil)),
           let space = model.spaces.first(where: { $0.id == model.space }) {
            return sidebar?.spaceMenu(for: space)
        }
        let menu = NSMenu()
        menu.addItem(ClosureItem("New Folder") { [weak self] in self?.sidebar?.actions?.newFolder(in: nil, at: .max) })
        return menu
    }
}
