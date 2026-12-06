import AppKit

// The shell's side of what a page asks for, each with the one object that adopts it. HushPage holds each weakly.

// Back past the start of a page's history, which the shell may turn into leaving the tab.
@MainActor
protocol PageBackPresenter: AnyObject {
    func canLeaveBack(_ page: HushPage) -> Bool
    func leaveBack(_ page: HushPage)
}

@MainActor
protocol PageFullScreenPresenter: AnyObject {
    func enterFullScreen(_ page: HushPage)
    func exitFullScreen(_ page: HushPage)
}

// A video in Picture in Picture. WebKit's panel content draws into `view`, which nothing shows until the shell hosts it.
struct PagePiP {
    let view: NSView
    var size: NSSize
    var playing: Bool
    let byHush: Bool
}

@MainActor
protocol PagePiPPresenter: AnyObject {
    func pipShown(_ page: HushPage)
    func pipChanged(_ page: HushPage)
    func pipEnded(_ page: HushPage)
}

@MainActor
protocol PageMenuPresenter: AnyObject {
    // show() runs AppKit's own popup and its tracking loop.
    func present(_ menu: NSMenu, show: () -> Void)
}
