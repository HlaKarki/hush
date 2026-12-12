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
        case #selector(showMainWindow(_:)): return main.window != nil
        case #selector(reportHiccup(_:)): return true
        case #selector(undoOrReopen(_:)): return acting.validateUndo(item)
        case #selector(toggleLittleLinks(_:)):
            item.state = littleLinks ? .on : .off
            return true
        default: break
        }
        // A Little window in front answers before the main window.
        if let little { return littleAllows(item, little) }
        return acting.validate(item)
    }
}
