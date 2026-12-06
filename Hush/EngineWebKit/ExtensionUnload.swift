import Foundation
import HushCore
import ObjectiveC
import WebKit

extension ProfileExtensions {
    // Chromium closes every tab that shows an extension it unloads, so each goes as its own window.close() would, which opens no command bar over a Space it empties.
    @discardableResult
    func closePages(of id: String, hidden: [WKWebView] = []) -> FreeWait {
        let open = browsers.flatMap(\.pages).filter { shows($0, of: id) }
        let views = open.compactMap(\.web)
        let wait = FreeWait(id: id, sleeping: open.count - views.count, holding: holdFrees)
        for view in views { wait.watch(view) }
        for view in hidden { wait.watch(view, hidden: true) }
        for page in open { page.close() }
        return wait
    }
}

// WebKit starts the new worker in a process an old page still holds, where it runs the old version's scripts, so an update waits until each closed view is freed.
@MainActor
final class FreeWait {
    private let id: String
    private let sleeping: Int
    private let holding: Bool
    // The log counts only the views it watched, so a view left out of the wait shows in the line.
    private var open = 0
    private var hidden = 0
    private var left = 0
    private var held: [WKWebView] = []
    private var answer: CheckedContinuation<Bool, Never>?

    fileprivate init(id: String, sleeping: Int, holding: Bool) {
        self.id = id
        self.sleeping = sleeping
        self.holding = holding
    }

    // A sleeping tab holds no view, so only a live one is watched.
    fileprivate func watch(_ view: WKWebView, hidden: Bool = false) {
        if hidden { self.hidden += 1 } else { open += 1 }
        left += 1
        let token = Freed(self)
        objc_setAssociatedObject(view, Unmanaged.passUnretained(token).toOpaque(), token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if holding { held.append(view) }
    }

    func wait() async {
        guard open + hidden + sleeping > 0 else { return }
        let start = Date()
        var all = true
        if left > 0 {
            all = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                answer = done
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.finish(false) } }
            }
        }
        held = []
        let closed = Prose.and([Self.count(open, "open page"), Self.count(sleeping, "sleeping page"), Self.count(hidden, "hidden page")].compactMap { $0 })
        Log.line("extension \(id): closed its \(closed) before the update, \(all ? "freed" : "still held") after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }

    fileprivate func freed() {
        left -= 1
        if left == 0 { finish(true) }
    }

    private func finish(_ all: Bool) {
        answer?.resume(returning: all)
        answer = nil
    }

    private static func count(_ n: Int, _ noun: String) -> String? { n == 0 ? nil : "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

private final class Freed {
    private let wait: FreeWait
    init(_ wait: FreeWait) { self.wait = wait }
    // Nothing promises WebKit frees a view on the main thread, so the count moves only there.
    deinit {
        let wait = self.wait
        DispatchQueue.main.async { MainActor.assumeIsolated { wait.freed() } }
    }
}

extension WKWebExtensionContext {
    // WebKit says nothing public about whether a worker runs, so Hush reads the background view it drops at the unload.
    var backgroundRuns: Bool? { WebKitSPI.backgroundWebView.present ? backgroundView != nil : nil }

    var backgroundView: NSObject? { WebKitSPI.backgroundWebView.object(self) as? NSObject }
}

@MainActor
enum WorkerClock {
    private static var blind = false

    // WebKit unloads an idle worker after 30 s, so a busy worker's beat comes well inside that and restarts the count before it runs out.
    static let beat = 10_000

    // WebKit starts its unload count again when asked to load a worker that runs, so a beat keeps a busy worker and never wakes one that went.
    static func keep(_ context: WKWebExtensionContext) {
        switch context.backgroundRuns {
        case true?: context.loadBackgroundContent { _ in }
        case false?: break
        case nil:
            guard !blind else { return }
            blind = true
            Log.line("webkit: Hush can't tell whether a worker runs, so an extension's calls don't keep its worker loaded")
        }
    }
}
