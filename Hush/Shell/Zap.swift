import AppKit
import HushCore

// One run of Zap on the shown page: a picked element hides on its site for good, and the bar keeps the count.
@MainActor
final class ZapSession {
    let site: String
    let picker: ElementPicker
    private let zaps: Zaps
    private var active = true
    var onEnd: (() -> Void)?

    var page: HushPage? { picker.page }
    var layer: PickLayer { picker.layer }

    init?(page: HushPage, layer: PickLayer, zaps: Zaps) {
        guard let url = page.url, url.scheme == "http" || url.scheme == "https",
              let site = url.host().flatMap(ZapList.site) else { return nil }
        self.site = site
        self.zaps = zaps
        picker = ElementPicker(page: page, layer: layer)
        picker.onPick = { [weak self] in self?.hide($0) }
        layer.onDone = { [weak self] in self?.onEnd?() }
        layer.bar.onUndo = { [weak self] in _ = self?.undo() }
        refreshBar()
    }

    var count: Int { zaps.count(for: site) }

    private func hide(_ target: PageElement) {
        guard active else { return }
        zaps.add(target.selector, for: site)
        page?.applySiteCSS()
        refreshBar()
        Log.line("zap hid \(target.selector) on \(site)")
        picker.restart()
    }

    @discardableResult
    func undo() -> Bool {
        guard active, let selector = zaps.undo(for: site) else { return false }
        page?.applySiteCSS()
        refreshBar()
        Log.line("zap undid \(selector) on \(site)")
        return true
    }

    func stop() {
        active = false
        picker.stop()
    }

    private func refreshBar() {
        layer.bar.show(symbol: "eye.slash", text: count == 0 ? "Click what to hide on \(site)" : "\(count) hidden on \(site)",
                       tip: site, undo: count > 0, done: "Done")
    }
}
