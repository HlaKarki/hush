import AppKit

// A page's full screen on the user's tab: the card fills the window, and the window goes full screen unless it already was.
@MainActor
final class FullScreenMode: PageFullScreenPresenter {
    private(set) weak var page: HushPage?
    private(set) var active = false
    // Every native enter and exit, kept in a test instance too, where they are only recorded.
    private(set) var calls: [String] = []
    var isShown: (HushPage) -> Bool = { _ in false }
    var onEnter: (() -> Void)?
    // The page in full screen, or nil once it leaves, so a split shows that pane alone meanwhile.
    var onSolo: ((HushPage?) -> Void)?
    private let shell: ShellView
    private weak var window: NSWindow?
    private weak var toast: Toast?
    private let testing: Bool
    private var sidebarWas = true
    private var tookWindow = false
    private var wantNative = false
    private var moving = false
    private var testNative = false

    init(shell: ShellView, window: NSWindow, toast: Toast?, testing: Bool) {
        self.shell = shell
        self.window = window
        self.toast = toast
        self.testing = testing
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowLeaving() }
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settled() }
            }
        }
    }

    func enterFullScreen(_ page: HushPage) {
        guard isShown(page) else { return page.leaveFullScreen() }
        if active, self.page === page { return }
        if active { end() }
        onEnter?()
        self.page = page
        active = true
        sidebarWas = shell.sidebarShown
        onSolo?(page)
        shell.fill(true)
        tookWindow = !isNative
        if tookWindow { setNative(true) }
        toast?.show("Press Esc to exit full screen", .note)
    }

    func exitFullScreen(_ page: HushPage) {
        guard active, self.page === page else { return }
        restore()
    }

    // The page's view must resize while it's still in the card, or the engine never finishes the exit.
    func end() {
        guard active else { return }
        page?.leaveFullScreen()
        restore()
        shell.window?.layoutIfNeeded()
    }

    private func restore() {
        guard active else { return }
        active = false
        page = nil
        onSolo?(nil)
        shell.fill(false)
        shell.showSidebar(sidebarWas)
        if tookWindow {
            tookWindow = false
            setNative(false)
        }
    }

    private var isNative: Bool { testing ? testNative : window?.styleMask.contains(.fullScreen) == true }

    // AppKit ignores a toggle while the window is still animating, so a wish made mid-move waits for settled().
    private func setNative(_ on: Bool) {
        wantNative = on
        guard !moving, isNative != on else { return }
        calls.append(on ? "enter" : "exit")
        if testing {
            testNative = on
            return
        }
        moving = true
        window?.toggleFullScreen(nil)
    }

    private func settled() {
        guard moving else { return }
        moving = false
        setNative(wantNative)
    }

    // The user took the window out of full screen, so the page leaves it too.
    private func windowLeaving() {
        guard !moving, active else { return }
        tookWindow = false
        end()
    }
}
