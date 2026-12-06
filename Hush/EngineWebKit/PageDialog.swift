import AppKit

struct PageDialog {
    enum Kind: String {
        case alert, confirm, prompt, beforeUnload, signIn
    }

    let kind: Kind
    // Chromium's heading, usually "<origin> says".
    let title: String
    let message: String
    let defaultText: String?
}

enum PageDialogAnswer {
    case accept(text: String?)
    case signIn(user: String, password: String)
    case cancel
}

// Whoever owns a page shows its dialogs: the shell for the user's tabs, AgentHost for agent pages.
@MainActor
protocol PageDialogPresenter: AnyObject {
    func present(_ dialog: PageDialog, from page: HushPage, reply: @escaping (PageDialogAnswer) -> Void)
    // The engine settled the dialog itself (navigation, tab close), so only the UI has to go.
    func dismissDialog(from page: HushPage)
    // The page moved to another owner or its tab hid, so the dialog goes without an answer and stays open in the engine.
    func withdraw(from page: HushPage)
}

// WebKit's completion handler must run exactly once, and never after the engine has settled the dialog itself.
typealias DialogTicket = AnswerOnce<PageDialogAnswer>
