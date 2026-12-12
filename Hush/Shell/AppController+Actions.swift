import AppKit

// Menu items have no target, so the app delegate takes each action and passes it to the window the user is in.
extension AppController {
    @objc func findInPage(_ sender: Any?) { acting.findInPage(sender) }
    @objc func findNext(_ sender: Any?) { acting.findNext(sender) }
    @objc func findPrevious(_ sender: Any?) { acting.findPrevious(sender) }
    @objc func expandPeek(_ sender: Any?) { acting.expandPeek(sender) }
    @objc func recentTab(_ sender: Any?) { acting.recentTab(sender) }
    @objc func recentTabBack(_ sender: Any?) { acting.recentTabBack(sender) }
    @objc func previousTab(_ sender: Any?) { acting.previousTab(sender) }
    @objc func selectTabAt(_ sender: NSMenuItem) { acting.selectTabAt(sender) }
    @objc func hideOrShowSidebar(_ sender: Any?) { acting.hideOrShowSidebar(sender) }
    @objc func reloadPage(_ sender: Any?) { acting.reloadPage(sender) }
    @objc func forceReloadPage(_ sender: Any?) { acting.forceReloadPage(sender) }
    @objc func stopLoading(_ sender: Any?) { acting.stopLoading(sender) }
    @objc func toggleDevTools(_ sender: Any?) { acting.toggleDevTools(sender) }
    @objc func showConsole(_ sender: Any?) { acting.showConsole(sender) }
    @objc func inspectElements(_ sender: Any?) { acting.inspectElements(sender) }
    @objc func showNetwork(_ sender: Any?) { acting.showNetwork(sender) }
    @objc func devBarInspect(_ sender: Any?) { acting.devBarInspect(sender) }
    @objc func devBarConsole(_ sender: Any?) { acting.devBarConsole(sender) }
    @objc func devBarNetwork(_ sender: Any?) { acting.devBarNetwork(sender) }
    @objc func viewSource(_ sender: Any?) { acting.viewSource(sender) }
    @objc func toggleDevMode(_ sender: Any?) { acting.toggleDevMode(sender) }
    @objc func goBack(_ sender: Any?) { acting.goBack(sender) }
    @objc func goForward(_ sender: Any?) { acting.goForward(sender) }
    @objc func addSplitView(_ sender: Any?) { acting.addSplitView(sender) }
    @objc func removeFromSplitView(_ sender: Any?) { acting.removeFromSplitView(sender) }
    @objc func nextSplit(_ sender: Any?) { acting.nextSplit(sender) }
    @objc func previousSplit(_ sender: Any?) { acting.previousSplit(sender) }
    @objc func selectSplitAt(_ sender: NSMenuItem) { acting.selectSplitAt(sender) }
    @objc func closeActiveTab(_ sender: Any?) { acting.closeActiveTab(sender) }
    @objc func reopenTab(_ sender: Any?) { acting.reopenTab(sender) }
    @objc func zapElements(_ sender: Any?) { acting.zapElements(sender) }
    @objc func capturePage(_ sender: Any?) { acting.capturePage(sender) }
    @objc func boostSite(_ sender: Any?) { acting.boostSite(sender) }
    @objc func undoOrReopen(_ sender: Any?) { acting.undoOrReopen(sender) }
    @objc func togglePinTab(_ sender: Any?) { acting.togglePinTab(sender) }
    @objc func duplicateShownTab(_ sender: Any?) { acting.duplicateShownTab(sender) }
    @objc func toggleLend(_ sender: Any?) { acting.toggleLend(sender) }
    @objc func nextTab(_ sender: Any?) { acting.nextTab(sender) }
    @objc func clearOpenTabs(_ sender: Any?) { acting.clearOpenTabs(sender) }
}
