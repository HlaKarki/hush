import AppKit
import HushCore

extension AppController {
    // A Little window in front holds only its own page, so the main window's tab and Space commands wait until the user is back there.
    func littleAllows(_ item: NSMenuItem, _ little: LittleWindow) -> Bool {
        let shown = little.page
        switch item.action {
        case #selector(expandPeek(_:)):
            item.title = "Open in \(little.space.name)"
            return shown != nil && shown?.webDialog == nil
        case #selector(printPage(_:)): return shown?.address != nil && shown?.webDialog == nil
        case #selector(reloadPage(_:)), #selector(forceReloadPage(_:)): return shown?.address != nil
        case #selector(stopLoading(_:)): return shown?.isLoading ?? false
        case #selector(goBack(_:)): return shown?.canGoBack ?? false
        case #selector(goForward(_:)): return shown?.canGoForward ?? false
        case #selector(copyURL(_:)), #selector(copyMarkdownURL(_:)): return shown?.url != nil
        case #selector(closeActiveTab(_:)), #selector(openLocation(_:)), #selector(newTab(_:)), #selector(newLittleWindow(_:)),
             #selector(makeDefaultBrowser(_:)), #selector(showAbout(_:)):
            return true
        default: return false
        }
    }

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
             #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)),
             #selector(zapElements(_:)), #selector(capturePage(_:)), #selector(boostSite(_:)): false
        default: nil
        }
    }

    // AppKit validates an undo: item through its target, so a stand-in item with that action asks the same target.
    func validateUndo(_ item: NSMenuItem) -> Bool {
        if let zap, main.zapsUndo {
            item.title = "Undo Zap"
            return zap.count > 0
        }
        if main.undoReopens {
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

    @objc func reportHiccup(_ sender: Any?) {
        let toast = little?.toast ?? toast
        Tracer.save(reason: "asked") { [weak self] file in
            guard let file else {
                toast?.show("Couldn't save the report", .problem)
                return
            }
            toast?.show("Saved a report of the last \(Int(TraceLimits.window / 60)) minutes", .done, action: "Show in Finder") { self?.opener.reveal(file.path) }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showMainWindow(_:)): return window != nil
        case #selector(reportHiccup(_:)): return true
        case #selector(undoOrReopen(_:)): return validateUndo(item)
        case #selector(toggleLittleLinks(_:)):
            item.state = littleLinks ? .on : .off
            return true
        default: break
        }
        // A Little window in front answers before the main window, and Claude's page before the user's tab.
        if let little { return littleAllows(item, little) }
        if let task = claudeTask.flatMap({ agents.live[$0] }), let answer = claudeAnswers(item.action, shown: task.window.shown) {
            return answer
        }
        // The ask dims the main window, so a menu command would change what it covers.
        if appAsk?.showing != nil { return false }
        switch item.action {
        case #selector(selectSpace(_:)):
            item.state = spaces.list.indices.contains(item.tag) && spaces.list[item.tag].id == current?.space.id ? .on : .off
            return true
        case #selector(moveSpaceLeft(_:)), #selector(moveSpaceRight(_:)):
            guard let current, let index = spaces.list.firstIndex(where: { $0.id == current.space.id }), index > 0 else { return false }
            return item.action == #selector(moveSpaceLeft(_:)) ? index > 1 : index < spaces.list.count - 1
        case #selector(deleteSpace(_:)):
            return cardDialog?.showing == nil && current.map { $0.space.id != spaces.general.id } ?? false
        case #selector(newSpace(_:)): return cardDialog?.showing == nil && spaces.list.count < SpaceStore.limit
        case #selector(editSpaceSites(_:)): return cardDialog?.showing == nil && current != nil
        case #selector(nextSpace(_:)): return space(by: 1) != nil
        case #selector(previousSpace(_:)): return space(by: -1) != nil
        case #selector(expandPeek(_:)):
            item.title = "Open Peek in New Tab"
            return linkPeek != nil
        case #selector(setArchiveAfter(_:)):
            item.state = TimeInterval(item.tag) == archiveAfter ? .on : .off
            return true
        case #selector(selectSplitAt(_:)): return main.shownSplit?.indices.contains(item.tag) ?? false
        case #selector(togglePinTab(_:)):
            let pinned = front.map { $0.tabs.list.isPinned($0.id) } ?? false
            item.title = pinned ? "Unpin Tab" : "Pin Tab"
            return front != nil
        case #selector(duplicateShownTab(_:)): return front != nil
        case #selector(toggleLend(_:)):
            item.title = page.flatMap { agents.lends.lend(for: $0) } == nil ? "Lend Tab to Claude" : "Stop Lending Tab"
            return page != nil
        case #selector(makeDefaultBrowser(_:)):
            let isDefault = Self.isDefaultBrowser
            item.title = isDefault ? "\(Self.appName) Is the Default Browser" : "Make \(Self.appName) the Default Browser"
            // macOS's dialog would take focus from the user, so test instances never offer it.
            return !isDefault && !testing
        case #selector(toggleAskPanel(_:)):
            item.state = shell?.panelShown == true ? .on : .off
            return current != nil
        case #selector(toggleRecording(_:)):
            let shown = recordingView?.isHidden == false
            item.title = shown ? "Hide Recording" : "Show Recording"
            return shown || recordingTarget() != nil
        case #selector(zapElements(_:)):
            item.state = zap == nil ? .off : .on
            return zap != nil || main.coverBlocked == nil
        case #selector(capturePage(_:)):
            item.state = capture == nil ? .off : .on
            return capture != nil || main.coverBlocked == nil
        case #selector(importFromArc(_:)): return askFree
        case #selector(addStoreExtension(_:)): return storeOffer?.state.acts ?? false
        case #selector(boostSite(_:)):
            item.state = boosting == nil ? .off : .on
            return boosting != nil || main.coverBlocked == nil
        case #selector(toggleDevMode(_:)):
            item.title = main.devHost.map { devMode?.shows($0) == true } == true ? "Turn Off Developer Mode" : "Turn On Developer Mode"
            return main.devHost.flatMap(DevModeFile.key) != nil
        case #selector(hideOrShowSidebar(_:)):
            item.title = shell?.sidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
            return true
        // A full screen page has the window to itself, so the sidebar can't slide out for the panel.
        case #selector(toggleDownloads(_:)): return fullScreen?.active != true
        case #selector(goBack(_:)): return main.canGoBack
        case #selector(goForward(_:)): return page?.canGoForward ?? false
        case #selector(closeActiveTab(_:)), #selector(addSplitView(_:)): return front != nil
        case #selector(removeFromSplitView(_:)), #selector(nextSplit(_:)), #selector(previousSplit(_:)): return main.shownSplit != nil
        case #selector(findInPage(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)): return page != nil
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)): return page != nil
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
