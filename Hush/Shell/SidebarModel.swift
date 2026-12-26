import AppKit
import HushCore

struct SidebarRow: Equatable {
    let id: String
    let title: String
    let icon: NSImage?
    let loaded: Bool
    var lent: String? = nil
    var acts = false
    // A chat acts in the tab for one turn without the user's Allow Claude to Act, so the badge shows it and the menu's check doesn't.
    var drives = false
    // What the chat in the tab waits on the user for, which the row's orange dot says.
    var waits: String? = nil
    var handTitle: String? = nil
    var doing: String? = nil
    var audio: TabAudio? = nil
    var away = false
    // The whole title, when the row shows it without the site's name.
    var tip: String? = nil
    // The Space a favorite's tab lives in, since its tile shows in every Space.
    var home: String? = nil
}

extension TabDrive {
    // The menus' words for the pill's Take over and Hand back.
    var handTitle: String? {
        switch self {
        case .driving: "Take Over from Claude"
        case .taken: "Hand Back to Claude"
        case .reading, .asking: nil
        }
    }
}

struct SidebarFolder: Equatable {
    let id: String
    let name: String
    let depth: Int
    // Every tab inside, subfolders included.
    let tabs: Int
    var color: NSColor? = nil
    // A color outside the palette has no name, so the Color row shows no check for it.
    var colorName: String? = nil
    var icon: String? = nil
}

struct SidebarSpace: Equatable {
    let id: String
    let name: String
    let color: NSColor
    let colorName: String?
    let icon: String?
    let removable: Bool
}

struct SidebarAgent: Equatable {
    let name: String
    let color: NSColor
    let paused: Bool
    let ask: AgentHost.Ask.Kind?
    // A call waits for the user to hand the page back.
    var waiting = false
    // This chat's ask for the user's OK, for a click in their tab or a change to their Spaces, waits on them.
    var wantsOK = false
    let shown: Bool
    let used: Date
    // Set on an Ask Claude run's row, whose pause, ask and shown come from the first task the run started.
    var run: SidebarRun? = nil
    var unread = false
    var working = false

    var group: ChatOrder.Group {
        switch run?.state {
        case .done?, .failed?, .stopped?: .finished
        case .running?, nil: ask != nil || waiting || wantsOK ? .needsYou : .running
        }
    }
}

// The Ask Claude card shows the row's state, so the state lives with the row.
extension SidebarAgent {
    typealias Status = (symbol: String, label: String, color: NSColor, spins: Bool)

    // A plain task can sit idle for minutes, so its icon spins only while its agent calls.
    var status: Status {
        switch run?.state {
        case .done?: ("checkmark.circle.fill", "Done", color, false)
        case .failed?: ("exclamationmark.circle.fill", "Failed", .systemRed, false)
        case .stopped?: ("stop.circle.fill", "Stopped", .secondaryLabelColor, false)
        case .running?, nil:
            ask != nil || wantsOK ? ("hand.raised.fill", "Needs you", .systemOrange, false)
                : paused ? ("pause.circle.fill", "You have the page", color, false)
                : run != nil || working ? ("progress.indicator", "Running", color, true) : ("circle.fill", "Running", color, false)
        }
    }
}

struct SidebarRun: Equatable {
    let title: String
    let state: ClaudeRun.State
    let hasTask: Bool
    let answer: String?
    let canRetry: Bool
    let canReplay: Bool
    // Whether the chat sits under Pinned in the title dropdown.
    let pinned: Bool
    // Whether the chat's script hands a broken replay to Claude, or nil when the chat holds no script.
    let handoff: Bool?
    let every: ScriptRepeat?
    // Minutes after local midnight a daily or weekly script runs at.
    let at: Int?
    let followUps: Bool
    // True for an imported chat, so its field says why it can't continue.
    let imported: Bool
    // Whether the chat has a recording to step through.
    let recorded: Bool
}

enum DownloadAction {
    case open, reveal, cancel, remove
    case drag(NSEvent, from: NSView)
}

struct SidebarClaudeRow: Equatable {
    let task: String
    let title: String
    let needsYou: Bool
    var waiting = false
    let shown: Bool
    let working: Bool
    var doing: String? = nil
    // The user took the page over and hasn't handed it back.
    var yours = false
    // Claude ended the task and its page waits for the user to close it.
    var done = false
}

struct SidebarModel: Equatable {
    var favorites: [SidebarRow] = []
    // Only the pinned tabs that show, in the order of shelf's tab lines.
    var pinned: [SidebarRow] = []
    var open: [SidebarRow] = []
    var shelf: [ShelfLine] = []
    // Every folder for Move to Folder, closed ones' subfolders too.
    var folders: [SidebarFolder] = []
    var active: String?
    var splits: [[String]] = []
    var spaces: [SidebarSpace] = []
    var space: String?
    var downloads: [DownloadList.Entry] = []
    // How full the Downloads button's ring is, nil with nothing running.
    var ring: Double?
    var media: SidebarMedia?
    // The tasks that need the user or whose page the user has open in the card.
    var claude: [SidebarClaudeRow] = []

    // The tab list reads none of the Downloads, ring, media and Claude fields, which their own views show.
    func sameList(as other: SidebarModel) -> Bool {
        func list(_ model: SidebarModel) -> SidebarModel {
            var model = model
            (model.downloads, model.ring, model.media, model.claude) = ([], nil, nil, [])
            return model
        }
        return list(self) == list(other)
    }
}

// The sidebar's views reach the app only through this protocol, so a request nobody handles fails to compile.
@MainActor
protocol SidebarActions: AnyObject {
    func selectTab(_ id: String)
    func closeFromList(_ id: String)
    func removePinned(_ id: String)
    func move(_ id: String, to place: TabPlace)
    func newFolder(in parent: String?, at index: Int)
    func toggleFolder(_ id: String)
    // A nil name means Escape. byKey is true when Return or Escape ended the edit.
    func renameFolder(_ id: String, to name: String?, byKey: Bool)
    func deleteFolder(_ id: String)
    func separateFolder(_ id: String)
    func setFolderColor(_ id: String, _ hex: String?)
    func askFolderIcon(_ id: String)
    func clearFolderIcon(_ id: String)
    func newTab(inFolder id: String)
    func copyFolderLinks(_ id: String)
    func chatWithFolder(_ id: String)
    func moveToFolder(_ id: String, into folder: String)
    func openNewTab()
    func openSpace(_ id: String)
    func togglePin(_ id: String)
    func splitTab(_ id: String)
    func splitCopy(_ id: String)
    func pageDrag(_ id: String, at windowPoint: NSPoint?)
    func pageDrop(_ id: String, at windowPoint: NSPoint)
    func separateTab(_ id: String)
    func dissolve(_ id: String)
    func toggleLend(tab id: String)
    func toggleLendActions(tab id: String)
    func toggleDrive(tab id: String)
    func resetPermissions(tab id: String)
    func toggleMute(tab id: String)
    func downloadAction(_ id: String, _ action: DownloadAction)
    func toggleDownloadsPanel()
    func stepSpace(by step: Int)
    // fresh is true on the first track of a gesture.
    func fingers(_ event: SpaceSwipe.Event, fresh: Bool)
    func askSpaceName(_ id: String)
    func askSpaceIcon(_ id: String)
    func clearSpaceIcon(_ id: String)
    func setSpaceColor(_ id: String, _ hex: String)
    func askSpaceSites(_ id: String)
    func askNewSpace()
    func askDeleteSpace(_ id: String)
    func moveSpace(_ id: String, to place: Int)
    func copyLink(tab id: String)
    func copyLinks(tabs ids: [String])
    func askAbout(tabs ids: [String])
    func closeSelection(_ ids: [String])
    func splitSelection(_ ids: [String])
    func moveSelection(_ ids: [String], toSpace space: String)
    func folderFromSelection(_ ids: [String])
    func duplicateTab(_ id: String)
    func closeTabs(below id: String)
    func moveTab(_ id: String, toSpace space: String)
    func moveFolder(_ id: String, toSpace space: String)
    func renameTab(_ id: String, to name: String?, byKey: Bool)
    func sweepOpenTabs()
    func goHome(_ id: String)
    func setHome(_ id: String)
    func media(_ command: MediaCommand)
    func toggleClaudePage(_ name: String)
    func claudeRowMenu(_ task: String) -> NSMenu?
    func endClaudeTask(_ name: String)
    func seeAllWhatsNew()
    func closeWhatsNew()
}
