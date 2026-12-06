import AppKit

// The page menu on every page. The user's Hush shows AppKit's popup, and a test instance records it and makes the pick a
// test armed, the way the user's click would while the menu tracks.
@MainActor
final class PageMenus: PageMenuPresenter {
    private let testing: Bool
    private(set) var items: [String]?
    private(set) var picked: String?
    var pick: String?

    init(testing: Bool) {
        self.testing = testing
    }

    func present(_ menu: NSMenu, show: () -> Void) {
        guard testing else { return show() }
        items = menu.items.map { $0.isSeparatorItem ? "" : $0.title }
        picked = nil
        guard let title = pick else { return }
        pick = nil
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            return Log.line("the page menu has no \(title)")
        }
        picked = title
        menu.performActionForItem(at: index)
    }
}
