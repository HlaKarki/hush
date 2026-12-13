import AppKit
import HushCore

// One run of Capture on the shown page: a click shoots the boxed part and a drag shoots the dragged area.
@MainActor
final class CaptureSession {
    let site: String
    let picker: ElementPicker
    private var active = true
    private var shooting = false
    var onEnd: (() -> Void)?
    var onShot: ((Data, CGSize) -> Void)?
    var onFail: ((String) -> Void)?

    var page: HushPage? { picker.page }
    var layer: PickLayer { picker.layer }

    init?(page: HushPage, layer: PickLayer) {
        guard let url = page.url, url.scheme == "http" || url.scheme == "https",
              let site = url.host().flatMap(ZapList.site) else { return nil }
        self.site = site
        picker = ElementPicker(page: page, layer: layer)
        picker.onPick = { [weak self] in self?.shoot($0.rect) }
        layer.onArea = { [weak self] in self?.shoot($0) }
        layer.onDone = { [weak self] in self?.onEnd?() }
        layer.tint = .controlAccentColor
        layer.bar.show(symbol: "camera.viewfinder", text: "Click a part or drag an area to capture", tip: site, undo: nil, done: "Cancel")
    }

    // The shot is the whole viewport, so the rect is cut out of it, and clicks wait until the shot is back.
    func shoot(_ rect: CGRect) {
        guard active, !shooting, let page else { return }
        shooting = true
        let view = page.screenSize ?? layer.bounds.size
        let rect = rect.offsetBy(dx: page.shownOffset.x, dy: page.shownOffset.y)
        Task { [weak self] in
            let shot: Result<CGImage, Error>
            do { shot = .success(try await page.screenshot(trueSize: true)) } catch { shot = .failure(error) }
            guard let self, active else { return }
            shooting = false
            switch shot {
            case .failure(let error):
                onFail?("\(error)")
            case .success(let image):
                guard let crop = CaptureCrop.pixels(rect: rect, view: view, image: CGSize(width: image.width, height: image.height)),
                      let part = image.cropping(to: crop),
                      let png = NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:]) else { return NSSound.beep() }
                onShot?(png, CGSize(width: part.width, height: part.height))
            }
        }
    }

    func stop() {
        active = false
        picker.stop()
    }
}
