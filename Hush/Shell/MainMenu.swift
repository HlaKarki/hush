import AppKit
import HushCore

@MainActor
enum MainMenu {
    static func build(spaces: [Space], history: NSMenuDelegate, extensions: NSMenuDelegate) -> NSMenu {
        let bar = NSMenu()
        bar.addItem(submenu("Hush", [
            item("About Hush", #selector(AppController.showAbout(_:))),
            item("What's New in Hush", #selector(AppController.showWhatsNew(_:))),
            hidden(item("Restart to Update", #selector(AppController.restartToUpdate(_:)))),
            item("Make \(AppController.appName) the Default Browser", #selector(AppController.makeDefaultBrowser(_:))),
            .separator(),
            item("Report a Hiccup", #selector(AppController.reportHiccup(_:)), "h", [.command, .control]),
            .separator(),
            item("Hide Hush", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Hush", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        bar.addItem(submenu("File", [
            item("New Tab", #selector(AppController.newTab(_:)), "t"),
            item("New Little Window", #selector(AppController.newLittleWindow(_:)), "n", [.command, .option]),
            item("New Private Window", #selector(AppController.newPrivateWindow(_:)), "N"),
            item("Open Links from Other Apps in Little Windows", #selector(AppController.toggleLittleLinks(_:))),
            item("Open Location…", #selector(AppController.openLocation(_:)), "l"),
            item("Open Peek in New Tab", #selector(AppController.expandPeek(_:)), "o"),
            .separator(),
            item("Close Tab", #selector(AppController.closeActiveTab(_:)), "w"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "W"),
            .separator(),
            item("Save Page As…", #selector(AppController.savePage(_:)), "S"),
            item("Print…", #selector(AppController.printPage(_:)), "p"),
            .separator(),
            item("Import from Arc…", #selector(AppController.importFromArc(_:))),
        ]))
        bar.addItem(submenu("Edit", [
            item("Undo", #selector(AppController.undoOrReopen(_:)), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Copy URL", #selector(AppController.copyURL(_:)), "C"),
            item("Copy URL as Markdown", #selector(AppController.copyMarkdownURL(_:)), "C", [.command, .option]),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste and Match Style", Selector(("pasteAndMatchStyle:")), "V", [.command, .option]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(AppController.findInPage(_:)), "f"),
            item("Find Next", #selector(AppController.findNext(_:)), "g"),
            item("Find Previous", #selector(AppController.findPrevious(_:)), "G"),
        ]))
        bar.addItem(submenu("View", [
            item("Hide Sidebar", #selector(AppController.hideOrShowSidebar(_:)), "s"),
            item("Ask Claude", #selector(AppController.toggleAskPanel(_:)), "e"),
            item("Show Recording", #selector(AppController.toggleRecording(_:)), "e", [.command, .option]),
            item("Downloads", #selector(AppController.toggleDownloads(_:)), "l", [.command, .option]),
            .separator(),
            item("Actual Size", #selector(AppController.actualSize(_:)), "0"),
            item("Zoom In", #selector(AppController.zoomIn(_:)), "="),
            hidden(item("Zoom In", #selector(AppController.zoomIn(_:)), "+")),
            item("Zoom Out", #selector(AppController.zoomOut(_:)), "-"),
            .separator(),
            item("Reload Page", #selector(AppController.reloadPage(_:)), "r"),
            item("Force Reload Page", #selector(AppController.forceReloadPage(_:)), "R"),
            item("Stop", #selector(AppController.stopLoading(_:)), "."),
            .separator(),
            item("Zap Elements", #selector(AppController.zapElements(_:)), "z", [.command, .option]),
            item("Capture", #selector(AppController.capturePage(_:)), "2", [.command, .shift]),
            item("Boost This Site", #selector(AppController.boostSite(_:)), "b", [.command, .option]),
            .separator(),
            submenu("Developer", [
                item("Developer Tools", #selector(AppController.toggleDevTools(_:)), "i", [.command, .option]),
                item("JavaScript Console", #selector(AppController.showConsole(_:)), "j", [.command, .option]),
                item("Network", #selector(AppController.showNetwork(_:))),
                item("Inspect Elements", #selector(AppController.inspectElements(_:)), "c", [.command, .option]),
                item("View Source", #selector(AppController.viewSource(_:)), "u", [.command, .option]),
                item("Screen Size", #selector(AppController.toggleScreenSize(_:)), "r", [.command, .control]),
                .separator(),
                item("Turn Off Developer Mode", #selector(AppController.toggleDevMode(_:))),
            ]),
        ]))
        // Hidden items give an action a second shortcut without a second menu row.
        bar.addItem(submenu("Tabs", [
            // Shift makes the key a "T", so Shift shortcuts use the uppercase letter instead of a Shift mask.
            item("Reopen Closed Tab", #selector(AppController.reopenTab(_:)), "T"),
            item("Pin Tab", #selector(AppController.togglePinTab(_:)), "D"),
            item("Duplicate Tab", #selector(AppController.duplicateShownTab(_:)), "d"),
            item("Lend Tab to Claude", #selector(AppController.toggleLend(_:)), "L"),
            item("Clear Open Tabs", #selector(AppController.clearOpenTabs(_:)), "K"),
            submenu("Archive Tabs After", archiveChoices),
            .separator(),
            item("Next Tab", #selector(AppController.nextTab(_:)), "\u{f701}", [.command, .option]),
            item("Previous Tab", #selector(AppController.previousTab(_:)), "\u{f700}", [.command, .option]),
            hidden(item("Next Tab", #selector(AppController.nextTab(_:)), "}")),
            hidden(item("Previous Tab", #selector(AppController.previousTab(_:)), "{")),
            item("Next Recent Tab", #selector(AppController.recentTab(_:)), "\t", .control),
            // Shift+Tab arrives as backtab, so the hidden item matches it and the visible one only shows the shortcut.
            item("Previous Recent Tab", #selector(AppController.recentTabBack(_:)), "\t", [.control, .shift]),
            hidden(item("Previous Recent Tab", #selector(AppController.recentTabBack(_:)), "\u{19}", [.control, .shift])),
            hidden(item("Previous Recent Tab", #selector(AppController.recentTabBack(_:)), "`", .control)),
            .separator(),
            // A real Ctrl+Shift+= matches an "=" item and not a "+" one, so these use the unshifted key.
            item("Add Split View", #selector(AppController.addSplitView(_:)), "=", [.control, .shift]),
            item("Remove from Split View", #selector(AppController.removeFromSplitView(_:)), "-", [.control, .shift]),
            item("Next Split", #selector(AppController.nextSplit(_:)), "]", [.control, .shift]),
            item("Previous Split", #selector(AppController.previousSplit(_:)), "[", [.control, .shift]),
        ] + (1...4).map { number in
            let entry = hidden(item("Split \(number)", #selector(AppController.selectSplitAt(_:)), "\(number)", [.control, .shift]))
            entry.tag = number - 1
            return entry
        } + (1...9).map { number in
            let entry = hidden(item("Tab \(number)", #selector(AppController.selectTabAt(_:)), "\(number)"))
            entry.tag = number - 1
            return entry
        }))
        let recentlyClosed = submenu("Recently Closed", [])
        recentlyClosed.isHidden = true
        let archived = submenu("Archived Tabs", [])
        archived.isHidden = true
        let historyMenu = submenu("History", [
            item("Back", #selector(AppController.goBack(_:)), "["),
            item("Forward", #selector(AppController.goForward(_:)), "]"),
            .separator(),
            recentlyClosed,
            archived,
            item("Show Full History", #selector(AppController.showHistory(_:)), "y"),
            // Delete arrives as U+007F, which the menu draws as forward delete, so the hidden item matches it and this one shows ⌫.
            item("Delete Browsing Data…", #selector(AppController.deleteBrowsingData(_:)), "\u{8}", [.command, .shift]),
            hidden(item("Delete Browsing Data…", #selector(AppController.deleteBrowsingData(_:)), "\u{7f}", [.command, .shift])),
        ])
        historyMenu.submenu?.delegate = history
        bar.addItem(historyMenu)
        // Arc's shortcuts: Ctrl+1 to Ctrl+9 pick a Space by its place in spaces.json.
        bar.addItem(submenu("Spaces", [
            item("New Space…", #selector(AppController.newSpace(_:))),
            item("Delete Space…", #selector(AppController.deleteSpace(_:))),
            item("Edit Sites…", #selector(AppController.editSpaceSites(_:))),
            item("Move Space Left", #selector(AppController.moveSpaceLeft(_:))),
            item("Move Space Right", #selector(AppController.moveSpaceRight(_:))),
            .separator(),
            item("Next Space", #selector(AppController.nextSpace(_:)), "\u{f703}", [.command, .option]),
            item("Previous Space", #selector(AppController.previousSpace(_:)), "\u{f702}", [.command, .option]),
            .separator(),
        ] + spaceItems(spaces)))
        let extensionsMenu = submenu("Extensions", [
            item("Manage Extensions", #selector(AppController.manageExtensions(_:))),
            item("Find Extensions", #selector(AppController.findExtensions(_:))),
            item("Add Extension to Hush", #selector(AppController.addStoreExtension(_:))),
        ])
        extensionsMenu.submenu?.delegate = extensions
        bar.addItem(extensionsMenu)
        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Main Window", #selector(AppController.showMainWindow(_:)), "n"),
        ])
        bar.addItem(window)
        NSApp.windowsMenu = window.submenu
        return bar
    }

    static func refreshSpaces(_ spaces: [Space]) {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "Spaces" })?.submenu else { return }
        menu.items.filter { $0.action == #selector(AppController.selectSpace(_:)) }.forEach(menu.removeItem)
        spaceItems(spaces).forEach(menu.addItem)
    }

    private static func spaceItems(_ spaces: [Space]) -> [NSMenuItem] {
        spaces.prefix(SpaceStore.limit).enumerated().map { index, space in
            let entry = item(space.name, #selector(AppController.selectSpace(_:)), "\(index + 1)", .control)
            entry.tag = index
            return entry
        }
    }

    // Arc's archive choices, with each item's tag holding the seconds and 0 for Never.
    private static var archiveChoices: [NSMenuItem] {
        let choices = [("12 Hours", 12 * 3600), ("24 Hours", 24 * 3600), ("7 Days", 7 * 86400), ("30 Days", 30 * 86400)]
        let timed = choices.map { title, seconds in
            let choice = item(title, #selector(AppController.setArchiveAfter(_:)))
            choice.tag = seconds
            return choice
        }
        return timed + [.separator(), item("Never", #selector(AppController.setArchiveAfter(_:)))]
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private static func item(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
