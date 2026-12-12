import AppKit
import HushCore

enum WindowKind {
    case main, `private`
}

// One browser window's state: its shell, shown Space and overlays. AppController keeps what the app shares.
@MainActor
final class BrowserWindow {
    unowned let app: AppController
    let kind: WindowKind

    init(app: AppController, kind: WindowKind) {
        self.app = app
        self.kind = kind
    }

    var window: NSWindow?
    var addressField: NSTextField?
    var shell: ShellView?
    var lights: WindowLights?
    var stage: PageStage?
    var findWasShown = false
    var claudeChromeHidden = false
    var cardDialog: CardDialog?
    var appAsk: AppAsk?
    var recordingLater: Later<RecordingView>?
    var page: HushPage? {
        didSet { if page !== oldValue { app.showDevBar() } }
    }
    // Every page the card shows, which is several for a split, with the focused one as page.
    var shownPanes: [HushPage] = []
    var panesPending = false
    var syncedAddress: String?
    var spaceTabs: [String: SpaceTabs] = [:]
    // A Space's open waits on its profile and then on its restore, so a second caller waits for the first one's Space.
    var opening: [String: Task<SpaceTabs, Error>] = [:]
    var current: SpaceTabs? { didSet { app.settleFrontSoon() } }
    // A favorite of another Space showing in the card, while the Space in front keeps its own shown tab behind it.
    var guest: (tabs: SpaceTabs, id: String)? { didSet { app.settleFrontSoon() } }
    var wantedGuest: String?
    // The Space the user asked for last, so a slow first load can't take the window back from a later switch.
    var wanted: String?
    var sidebarRefreshQueued = false
    var swipe: AppController.Swipe?
    // The list shows this Space's rows while a swipe looks at it, so a refresh in between keeps them.
    var previewSpace: Space?
    // A committed swipe waits for its Space's profile, so fingers in that time do nothing.
    var committing: String?
    lazy var sidebarBuilder = SidebarModelBuilder(host: app)
    var commandBar: CommandBar?
    var barJob = AppController.BarJob.tab
    // What the bar held when Cmd+T closed it, so the next Cmd+T brings it back.
    var keptBar: CommandBar.Kept?
    var barCommands: [MenuCommands.Entry] = []
    // The page URL of each closed or archived tab command, so removing its row can forget the page.
    var barPages: [String: String] = [:]
    // Recently Closed commands newest first, since the menu lists them in its own order.
    var barClosed: [Command] = []
    var barSites: [SearchSite] = []
    var cardLater: Later<AnswerCard>?
    // A chat opened from Agents that wasn't asked on the shown tab, so the panel shows it until the page changes.
    var looseChat: String?
    // The title's history floats under the header until the user opens a chat, clicks outside it or leaves the tab.
    var historyShown = false
    // Each tab keeps its panel the way the user left it. A split counts as its first tab, and "" stands for no tab.
    var panelKey: String?
    var sidebarHide: Timer?
    var shownTileHomes: Set<String> = []
    var toast: Toast?
    var emptyLater: Later<EmptyCard>?
    // The bar lists the closed tabs and opens a typed address itself, so the empty note waits under it until it closes.
    var noteUnderBar = false
    var switcherView: TabSwitcherView?
    var splitDropView: SplitDropView?
    var findLater: Later<FindBar>?
    weak var findPage: HushPage?
    // Each search bumps this, so answers to an older search can't overwrite the count.
    var findAsk = 0
    var boosting: String?
    weak var boostPage: HushPage?
    var zap: ZapSession?
    var capture: CaptureSession?
    var peekLater: Later<LinkPeekView>?
    // The Peek dims the page under it, so the page's link status pill stays away while the Peek shows.
    var linkPeek: AppController.LinkPeek? { didSet { stage?.statusHeld = linkPeek != nil } }
    var switcher: TabSwitcher?
    var switches = 0
    // The pages asked for a thumbnail by the open switch, which lets go of each when it ends.
    var switchAsked: [HushPage] = []
    // The user moves between Spaces mid-task, so Ctrl+Tab reads one list for the window instead of each Space's own.
    var recentTabs = RecentTabs()
    var permissionPrompt: PermissionPrompt?
    var pageClick: (page: HushPage, point: NSPoint, at: TimeInterval)?
    var fullScreen: FullScreenMode?
    var extensionPopups: ExtensionPopups?
    // The task whose page shows in the card, so the sidebar row, the strip and Cmd+W read one name.
    var claudeTask: String?
    var frontLater: DispatchWorkItem?
    // The old list's picture is a main-thread draw, so the refresh that swaps the list takes it and the page is asked to show first.
    var pagingForward: Bool?
}
