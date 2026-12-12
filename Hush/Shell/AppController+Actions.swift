import AppKit

// Menu items have no target, so the app delegate takes each action and passes it to the window the user is in.
extension AppController {
    @objc func findInPage(_ sender: Any?) { acting.findInPage(sender) }
    @objc func findNext(_ sender: Any?) { acting.findNext(sender) }
    @objc func findPrevious(_ sender: Any?) { acting.findPrevious(sender) }
}
