import AppKit
import HushCore

extension BrowserWindow {
    @objc func findInPage(_ sender: Any?) {
        guard page != nil, cardDialog?.showing == nil, let bar = findLater?.view else { return NSSound.beep() }
        let opening = bar.isHidden
        bar.isHidden = false
        toast?.settle()
        window?.makeFirstResponder(bar.field)
        bar.field.currentEditor()?.selectAll(nil)
        if opening, !bar.field.stringValue.isEmpty { find(bar.field.stringValue, forward: true) }
    }

    @objc func findNext(_ sender: Any?) { stepFind(forward: true) }
    @objc func findPrevious(_ sender: Any?) { stepFind(forward: false) }

    func stepFind(forward: Bool) {
        guard let bar = app.findBar, !bar.isHidden else { return findInPage(nil) }
        find(bar.field.stringValue, forward: forward)
    }

    func find(_ text: String, forward: Bool) {
        guard let bar = app.findBar, let page else { return NSSound.beep() }
        if let searched = findPage, searched !== page { searched.stopFind() }
        findPage = page
        findAsk += 1
        let ask = findAsk
        page.find(text, forward: forward) { [weak self, weak bar] matches, active, marked in
            guard self?.findAsk == ask else { return }
            bar?.show(matches: matches, active: active, marked: marked)
        }
    }

    func closeFind(focusPage focus: Bool) {
        guard let bar = app.findBar, !bar.isHidden else { return }
        findAsk += 1
        findPage?.stopFind()
        findPage = nil
        bar.isHidden = true
        bar.clear()
        if focus { app.focusPage() }
    }
}
