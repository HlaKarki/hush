import Foundation
import HushCore

// Something a page asked for that Hush turned down, so an agent hears why its page didn't do what it expected.
enum PageRefusal {
    case permission([String], origin: String)
    case signIn(authority: String)
    case externalApp(String)
    case fileChooser
    case extensionAsk(String)
    case popup(site: String)
    case menu(origin: String)
}

// What the engine says about the shown page's connection. A local page and Hush's own pages report none.
enum PageSecurity: String {
    case none, secure, insecure
}

// Why a page's renderer went away.
enum PageCrash: String {
    case crashed
    case outOfMemory = "out_of_memory"
}

struct PageDownload {
    enum State: String {
        case started, done, failed
    }

    let id: String
    let url: String
    let path: String
    let state: State
    // Why a failed download stopped: cancelled or interrupted.
    let reason: String?
}

// A download from the user's own tab, reported on every update so the sidebar shows its progress.
struct HushDownload {
    let id: String
    let path: String
    let logName: String
    let state: DownloadList.State
    let received: Int64
    let total: Int64
    // True when macOS's privacy settings keep Hush out of the folder, so the user needs a switch, not a retry.
    var blocked = false
    // True for a download in a private window, whose row shows only there.
    var isPrivate = false
}
