import AppKit
import WebKit

// WebKit calls a test window and an agent's unseen window covered too, so only the user's own pages get the check that saves battery.
@MainActor
enum PageOcclusion {
    static let testSwitch = "--hush-occlusion"
    // A scenario can't cover a window on a screen, so this switch gives a test instance's own pages a real launch's check.
    static var likeRealLaunch = false

    static func settle(_ view: WKWebView, testing: Bool, driven: Bool) {
        guard WebKitSPI.setOcclusionDetection.present else { return }
        let on = (!testing || likeRealLaunch) && !driven
        guard detects(view) != on else { return }
        WebKitSPI.setOcclusionDetection.set(view, on)
        // WebKit reads the switch only when it next asks whether the view shows, and an unhide is what makes it ask.
        if view.window != nil { view.viewDidUnhide() }
    }

    static func detects(_ view: WKWebView) -> Bool? { WebKitSPI.occlusionDetection.bool(view) }
}
