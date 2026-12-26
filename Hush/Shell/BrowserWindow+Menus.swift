import AppKit
import HushCore

extension BrowserWindow {
    // The main window's shortcuts act on Claude's page while the card shows it, so Back and Reload are about that page.
    // The page's own commands read it. A menu item the window enables itself returns nil.
    func claudeAnswers(_ action: Selector?, shown: HushPage?) -> Bool? {
        switch action {
        case #selector(reloadPage(_:)), #selector(forceReloadPage(_:)): shown != nil
        case #selector(stopLoading(_:)): shown?.isLoading ?? false
        case #selector(goBack(_:)): shown?.canGoBack ?? false
        case #selector(goForward(_:)): shown?.canGoForward ?? false
        case #selector(copyURL(_:)), #selector(copyMarkdownURL(_:)): shown?.url != nil
        case #selector(closeActiveTab(_:)), #selector(openLocation(_:)), #selector(newTab(_:)): true
        case #selector(findInPage(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)),
             #selector(printPage(_:)), #selector(savePage(_:)),
             #selector(toggleDevTools(_:)), #selector(showConsole(_:)), #selector(inspectElements(_:)),
             #selector(showNetwork(_:)), #selector(viewSource(_:)),
             #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)), #selector(toggleScreenSize(_:)),
             #selector(zapElements(_:)), #selector(capturePage(_:)), #selector(boostSite(_:)): false
        default: nil
        }
    }

    // AppKit validates an undo: item through its target, so a stand-in item with that action asks the same target.
    func validateUndo(_ item: NSMenuItem) -> Bool {
        if let zap = zap, zapsUndo {
            item.title = "Undo Zap"
            return zap.count > 0
        }
        if shieldFocused {
            item.title = "Undo"
            return true
        }
        if undoReopens {
            item.title = "Undo Close Tab"
            return current?.recentlyClosed(1).isEmpty == false
        }
        item.title = "Undo"
        let stand = NSMenuItem(title: "Undo", action: BrowserWindow.undoAction, keyEquivalent: "")
        guard let target = NSApp.target(forAction: BrowserWindow.undoAction, to: nil, from: stand) else { return false }
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(stand) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(stand) }
        return true
    }

    func validate(_ item: NSMenuItem) -> Bool {
        // Claude, extensions, new Zaps and Boosts and the regular profile's data stay out of a private window.
        if isPrivate {
            switch item.action {
            case #selector(toggleLend(_:)), #selector(app.toggleAskPanel(_:)), #selector(app.toggleRecording(_:)), #selector(zapElements(_:)),
                 #selector(boostSite(_:)), #selector(manageExtensions(_:)), #selector(app.importFromArc(_:)), #selector(app.addStoreExtension(_:)),
                 #selector(toggleDevMode(_:)), #selector(deleteBrowsingData(_:)), #selector(newSpace(_:)), #selector(deleteSpace(_:)),
                 #selector(editSpaceSites(_:)):
                return false
            default: break
            }
        }
        // The ask dims the window, so a menu command would change what it covers.
        if appAsk?.showing != nil { return false }
        if let task = claudeTask.flatMap(agents.listed), let answer = claudeAnswers(item.action, shown: task.window.shown) {
            return answer
        }
        switch item.action {
        case #selector(selectSpace(_:)):
            item.state = spaces.list.indices.contains(item.tag) && spaces.list[item.tag].id == current?.space.id ? .on : .off
            return true
        case #selector(moveSpaceLeft(_:)), #selector(moveSpaceRight(_:)):
            guard let current = current, let index = spaces.list.firstIndex(where: { $0.id == current.space.id }), index > 0 else { return false }
            return item.action == #selector(moveSpaceLeft(_:)) ? index > 1 : index < spaces.list.count - 1
        case #selector(deleteSpace(_:)):
            return openDialog?.showing == nil && current.map { $0.space.id != spaces.general.id } ?? false
        case #selector(newSpace(_:)): return openDialog?.showing == nil && spaces.list.count < SpaceStore.limit
        case #selector(editSpaceSites(_:)): return openDialog?.showing == nil && current != nil
        case #selector(nextSpace(_:)): return space(by: 1) != nil
        case #selector(previousSpace(_:)): return space(by: -1) != nil
        case #selector(expandPeek(_:)):
            item.title = "Open Peek in New Tab"
            return linkPeek != nil
        case #selector(app.setArchiveAfter(_:)):
            item.state = TimeInterval(item.tag) == app.archiveAfter ? .on : .off
            return true
        case #selector(selectSplitAt(_:)): return shownSplit?.indices.contains(item.tag) ?? false
        case #selector(togglePinTab(_:)):
            let pinned = front.map { $0.tabs.list.isPinned($0.id) } ?? false
            item.title = pinned ? "Unpin Tab" : "Pin Tab"
            return front != nil
        case #selector(duplicateShownTab(_:)): return front != nil
        case #selector(toggleLend(_:)):
            if let task = claudeTask.flatMap(agents.listed) {
                item.title = task.paused == nil || task.ask != nil ? "Take Over Claude's Page" : "Hand Back to Claude"
                return task.ask == nil && !task.isDone
            }
            let lend = page.flatMap { agents.lends.lend(for: $0) }
            if let drive = lend?.drive, drive.hasPill {
                item.title = drive.handTitle ?? "Take Over from Claude"
                return drive.handTitle != nil
            }
            item.title = lend == nil ? "Lend Tab to Claude" : "Stop Lending Tab"
            return page != nil
        case #selector(app.makeDefaultBrowser(_:)):
            let isDefault = AppController.isDefaultBrowser
            item.title = isDefault ? "\(AppController.appName) Is the Default Browser" : "Make \(AppController.appName) the Default Browser"
            // macOS's dialog would take focus from the user, so test instances never offer it.
            return !isDefault && !testing
        case #selector(app.toggleAskPanel(_:)):
            item.state = shell?.panelShown == true ? .on : .off
            return current != nil
        case #selector(app.toggleRecording(_:)):
            let shown = recordingView?.isHidden == false
            item.title = shown ? "Hide Recording" : "Show Recording"
            return shown || recordingTarget() != nil
        case #selector(zapElements(_:)):
            item.state = zap == nil ? .off : .on
            return zap != nil || coverBlocked == nil
        case #selector(capturePage(_:)):
            item.state = capture == nil ? .off : .on
            return capture != nil || coverBlocked == nil
        case #selector(app.importFromArc(_:)): return askFree
        case #selector(app.addStoreExtension(_:)): return app.storeOffer?.state.acts ?? false
        case #selector(runExtension(_:)): return validateExtension(item)
        case #selector(boostSite(_:)):
            item.state = boosting == nil ? .off : .on
            return boosting != nil || coverBlocked == nil
        case #selector(toggleDevMode(_:)):
            item.title = devHost.map { app.devMode?.shows($0) == true } == true ? "Turn Off Developer Mode" : "Turn On Developer Mode"
            return devHost.flatMap(DevModeFile.key) != nil
        case #selector(hideOrShowSidebar(_:)):
            item.title = shell?.sidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
            return true
        // A full screen page has the window to itself, so the sidebar can't slide out for the panel.
        case #selector(app.toggleDownloads(_:)): return fullScreen?.active != true
        case #selector(goBack(_:)): return canGoBack
        case #selector(goForward(_:)): return page?.canGoForward ?? false
        case #selector(closeActiveTab(_:)): return front != nil || isPrivate
        case #selector(addSplitView(_:)): return front != nil
        case #selector(removeFromSplitView(_:)), #selector(nextSplit(_:)), #selector(previousSplit(_:)): return shownSplit != nil
        case #selector(findInPage(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)): return page != nil
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)): return page != nil && page?.screen == nil
        case #selector(toggleScreenSize(_:)):
            item.state = page?.screen == nil ? .off : .on
            return page != nil && linkPeek == nil
        case #selector(copyURL(_:)), #selector(copyMarkdownURL(_:)): return page != nil
        case #selector(stopLoading(_:)): return page?.isLoading ?? false
        case #selector(clearOpenTabs(_:)): return !(current?.list.open.isEmpty ?? true)
        case #selector(printPage(_:)), #selector(savePage(_:)): return page.map { $0.webDialog == nil } ?? false
        case #selector(toggleDevTools(_:)), #selector(showConsole(_:)), #selector(inspectElements(_:)), #selector(showNetwork(_:)): return page != nil
        case #selector(viewSource(_:)): return page?.canViewSource ?? false
        default: return true
        }
    }
}
