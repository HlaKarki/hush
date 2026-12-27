import AppKit
import WebKit

// One private WebKit method, looked up once. A missing one logs one `webkit:` line, and every call on it then does nothing, so the caller keeps its fallback.
@MainActor
struct SPI {
    let selector: Selector
    let present: Bool

    init(_ name: String, on type: AnyClass?, loses: String) {
        selector = NSSelectorFromString(name)
        present = type?.instancesRespond(to: selector) ?? false
        _ = WebKitSPI.check(present, "\(type.map { NSStringFromClass($0) } ?? "a class")'s \(name)", loses)
    }

    func imp<T>(_ object: NSObject, as type: T.Type) -> T? {
        present ? unsafeBitCast(object.method(for: selector), to: type) : nil
    }

    func bool(_ object: NSObject) -> Bool? {
        imp(object, as: (@convention(c) (NSObject, Selector) -> Bool).self)?(object, selector)
    }

    func uint(_ object: NSObject) -> UInt? {
        imp(object, as: (@convention(c) (NSObject, Selector) -> UInt).self)?(object, selector)
    }

    func int32(_ object: NSObject) -> Int32? {
        imp(object, as: (@convention(c) (NSObject, Selector) -> Int32).self)?(object, selector)
    }

    func object(_ object: NSObject) -> AnyObject? {
        present ? object.perform(selector)?.takeUnretainedValue() : nil
    }

    func set(_ object: NSObject, _ value: Bool) {
        imp(object, as: (@convention(c) (NSObject, Selector, Bool) -> Void).self)?(object, selector, value)
    }

    func set(_ object: NSObject, _ value: UInt) {
        imp(object, as: (@convention(c) (NSObject, Selector, UInt) -> Void).self)?(object, selector, value)
    }

    func send(_ object: NSObject, _ argument: Any?) {
        if present { _ = object.perform(selector, with: argument) }
    }

    func call(_ object: NSObject) {
        imp(object, as: (@convention(c) (NSObject, Selector) -> Void).self)?(object, selector)
    }
}

@MainActor
enum WebKitSPI {
    private static var noted: Set<String> = []

    static func check(_ present: Bool, _ name: String, _ loses: String) -> Bool {
        if !present, noted.insert(name).inserted { Log.line("webkit: \(name) is missing, so \(loses)") }
        return present
    }

    static let setFindDelegate = SPI("_setFindDelegate:", on: WKWebView.self, loses: "find reports no match count")
    static let setDrawsBackground = SPI("_setDrawsBackground:", on: WKWebView.self, loses: "a page draws white before its first commit")
    static let setPageMuted = SPI("_setPageMuted:", on: WKWebView.self, loses: "a test page can't be muted")
    static let mediaMutedState = SPI("_mediaMutedState", on: WKWebView.self, loses: "a test page's mute can't be confirmed")
    static let setAddsVisitedLinks = SPI("_setAddsVisitedLinks:", on: WKWebView.self, loses: "a page kept out of history still colors links as visited")
    static let webProcessIdentifier = SPI("_webProcessIdentifier", on: WKWebView.self, loses: "a busy page never leaves a process it shares")
    static let killProcessAndReset = SPI("_killWebContentProcessAndResetState", on: WKWebView.self, loses: "a hung page's process isn't ended")
    static let hideFindUI = SPI("_hideFindUI", on: WKWebView.self, loses: "WebKit's find mark stays after a find ends")
    static let committedURL = SPI("_committedURL", on: WKWebView.self, loses: "a page asked to leave shows its new address early")
    static let unreachableURL = SPI("_unreachableURL", on: WKWebView.self, loses: "a warning page's answer can't be matched to its address")
    static let tryClose = SPI("_tryClose", on: WKWebView.self, loses: "a close never asks Leave this page?")
    static let close = SPI("_close", on: WKWebView.self, loses: "a closed page runs no pagehide or unload")
    static let findString = SPI("_findString:options:maxCount:", on: WKWebView.self, loses: "find reads 1 of 1 for any hit")
    // A made mouseMoved: to the view or to its tracking observers hovers nothing, even in a window that reads as key, so moves use WebKit's testing call.
    static let simulateMouseMove = SPI("_simulateMouseMove:", on: WKWebView.self, loses: "hover and mouse moves do nothing")
    static let setShouldSuppressFirstResponderChanges = SPI("_setShouldSuppressFirstResponderChanges:", on: WKWebView.self,
                                                            loses: "a page's own focus() takes the window's focus from the command bar")
    static let rubberBanding = SPI("_rubberBandingEnabled", on: WKWebView.self, loses: "a trackpad gesture at a pinned edge of a frame past its room bounces instead of moving the frame")
    static let setRubberBanding = SPI("_setRubberBandingEnabled:", on: WKWebView.self, loses: "a trackpad gesture at a pinned edge of a frame past its room bounces instead of moving the frame")
    static let setInspectorAttachmentView = SPI("_setInspectorAttachmentView:", on: WKWebView.self, loses: "Web Inspector opens in its own window beside a screen size frame")
    static let pinnedState = SPI("_pinnedState", on: WKWebView.self, loses: "a swipe back works from any scroll position")
    static let sessionState = SPI("_sessionState", on: WKWebView.self, loses: "a busy page that leaves its content process loses its back list")
    static let restoreSessionState = SPI("_restoreSessionState:andNavigate:", on: WKWebView.self, loses: "a busy page that leaves its content process loses its back list")
    static let loadAlternateHTML = SPI("_loadAlternateHTMLString:baseURL:forUnreachableURL:", on: WKWebView.self, loses: "Hush's own error and warning pages don't show")
    static let isDisplayingPDF = SPI("_isDisplayingPDF", on: WKWebView.self, loses: "a PDF tab is titled by its address")
    static let isDisplayingStandaloneMedia = SPI("_isDisplayingStandaloneMediaDocument", on: WKWebView.self, loses: "a lone media file's tab is titled by its address")
    static let isDisplayingStandaloneImage = SPI("_isDisplayingStandaloneImageDocument", on: WKWebView.self, loses: "a lone image's tab is titled by its address")
    static let evaluateQuietly = SPI("_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:", on: WKWebView.self,
                                     loses: "Hush's own scripts mark every page as one the user used")
    static let callAsyncQuietly = SPI("_callAsyncJavaScript:arguments:inFrame:inContentWorld:withUserGesture:completionHandler:", on: WKWebView.self,
                                      loses: "Hush's own scripts mark every page as one the user used")
    static let nowPlayingInfo = SPI("_requestActiveNowPlayingSessionInfo:", on: WKWebView.self, loses: "a test can't read WebKit's Now Playing")
    static let textFragmentDirective = SPI("_textFragmentDirectiveFromSelectionWithCompletionHandler:", on: WKWebView.self,
                                           loses: "the link menu's Copy Link to Highlight copies nothing")
    static let printOperationForFrame = SPI("_printOperationWithPrintInfo:forFrame:", on: WKWebView.self, loses: "a frame's window.print() prints the whole page")
    private static let pageRefForTransition = SPI("_pageRefForTransitionToWKWebView", on: WKWebView.self,
                                                  loses: "a page's notifications can't be matched to it, and an agent's page loses its caret with the focus")
    static let doAfterMouseEvents = SPI("_doAfterProcessingAllPendingMouseEvents:", on: WKWebView.self, loses: "a press's claim on a menu lasts until the next input")

    static let setOcclusionDetection = SPI("_setWindowOcclusionDetectionEnabled:", on: WKWebView.self,
                                           loses: "every page stops drawing in a covered window, a test window and an agent's included")
    static let occlusionDetection = SPI("_windowOcclusionDetectionEnabled", on: WKWebView.self, loses: "a test can't read the occlusion switch")
    static let mainResourceData = SPI("_getMainResourceDataWithCompletionHandler:", on: WKWebView.self,
                                      loses: "Save Page As writes a PDF or an image as an archive and a PDF prints cut off at each page's top")

    static let backgroundWebView = SPI("_backgroundWebView", on: WKWebExtensionContext.self, loses: "a worker's state can't be read")

    // WebKit's navigation action says whether a click or a script made it.
    static let isRedirect = SPI("_isRedirect", on: WKNavigationAction.self, loses: "a task page's download goes to whoever has the page when the server answers")
    static let userInitiated = SPI("_isUserInitiated", on: WKNavigationAction.self, loses: "a blocked pop-up shows no prompt")
    static let blockedLoad = SPI("blockedLoad", on: NSClassFromString("_WKContentRuleListAction"), loses: "a load an extension's rules blocked isn't told to its face")
    static let absoluteLinkURL = SPI("absoluteLinkURL", on: NSClassFromString("_WKHitTestResult"), loses: "the status bubble never shows a link's address")

    static let inspector = SPI("_inspector", on: WKWebView.self, loses: "Web Inspector stays closed")
    static let setDeveloperExtras = SPI("_setDeveloperExtrasEnabled:", on: WKPreferences.self, loses: "Web Inspector can't open")
    static let setAllowsPiP = SPI("_setAllowsPictureInPictureMediaPlayback:", on: WKPreferences.self, loses: "WebKit's own Picture in Picture stays as it is")
    static let addVisitedLink = SPI("addVisitedLinkWithString:", on: NSClassFromString("_WKVisitedLinkStore"), loses: "a visited link shows as unvisited")
    static let removeVisitedLink = SPI("removeVisitedLinkWithURL:", on: NSClassFromString("_WKVisitedLinkStore"), loses: "a forgotten page's link stays visited")
    static let removeAllVisitedLinks = SPI("removeAll", on: NSClassFromString("_WKVisitedLinkStore"), loses: "deleted history's links stay visited")
    static let setVisitedLinkStore = SPI("_setVisitedLinkStore:", on: WKWebViewConfiguration.self, loses: "visited links share one store across profiles")
    static let addUserStyleSheet = SPI("_addUserStyleSheet:", on: WKUserContentController.self, loses: "find marks don't paint")
    static let removeUserScript = SPI("_removeUserScript:", on: WKUserContentController.self,
                                      loses: "a task that changes agents keeps the last one's page script from its next load on")
    static let setIntegrityPolicy = SPI("_setNetworkConnectionIntegrityPolicy:", on: WKWebpagePreferences.self,
                                        loses: "an address opened in a private window keeps its tracking codes")
    // WebKit's header names this bit SanitizeLookalikeCharacters, but it turns on the tracking code filter and nothing else.
    static let filtersLinks: UInt = 1 << 8

    static let holdsMenu: Bool = {
        let selector = NSSelectorFromString("_webView:getContextMenuFromProposedMenu:forElement:userInfo:completionHandler:")
        let declared = objc_getProtocol("WKUIDelegatePrivate").map {
            protocol_getMethodDescription($0, selector, false, true).name != nil
        } ?? false
        return check(declared, "WKUIDelegatePrivate's context menu ask", "an agent can't right click")
    }()

    // Reading the page ref through KVC hung WebKit's main thread in a probe, so it goes through the method itself.
    static func pageRef(of web: WKWebView) -> OpaquePointer? {
        pageRefForTransition.imp(web, as: (@convention(c) (AnyObject, Selector) -> OpaquePointer?).self)?(web, pageRefForTransition.selector)
    }

    private static let setKeepsInactiveSelection: (@convention(c) (OpaquePointer, Bool) -> Void)? = {
        let name = "WKPageSetMaintainsInactiveSelection"
        let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        _ = check(found != nil, name, "an agent's keys type nothing once its page loses the focus")
        return found.map { unsafeBitCast($0, to: (@convention(c) (OpaquePointer, Bool) -> Void).self) }
    }()

    // WebKit turns this off again on its own, so the view sets it each time it gives up the focus.
    static func keepSelection(in web: WKWebView, _ keep: Bool) {
        guard let page = pageRef(of: web) else { return }
        setKeepsInactiveSelection?(page, keep)
    }

    // The page's menu ask comes back before WebKit hears the press's mouse up handled, so that moment ends the press's claim.
    static func afterMouseEvents(_ web: WKWebView, _ action: @escaping () -> Void) {
        let block: @convention(block) () -> Void = action
        doAfterMouseEvents.imp(web, as: (@convention(c) (AnyObject, Selector, AnyObject) -> Void).self)?(web, doAfterMouseEvents.selector, block as AnyObject)
    }

    // WebKit forgets its mouse down at the up and drops a drag the page starts after that with no word, so the up waits until WebKit took every queued move.
    static func mouseEventsDone(_ web: WKWebView) async {
        guard doAfterMouseEvents.present else { return }
        // A page that draws no frame keeps WebKit's answer to a hover until the up itself flushes it, so the up goes after 2 s at most.
        await Race.first(within: 2, else: { Log.line("webkit: an agent's up went after 2 s with mouse events still queued") }, { done in
            afterMouseEvents(web) { done(()) }
        })
    }

    static let unusedWheel: Bool = {
        let selector = NSSelectorFromString("_webView:didNotHandleWheelEvent:")
        let declared = objc_getProtocol("WKUIDelegatePrivate").map {
            protocol_getMethodDescription($0, selector, false, true).name != nil
        } ?? false
        return check(declared, "WKUIDelegatePrivate's wheel event the page didn't use", "a frame past its room doesn't scroll with the wheel")
    }()

    static let beforeUnloadPanel: Bool = {
        let selector = NSSelectorFromString("_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:")
        let declared = objc_getProtocol("WKUIDelegatePrivate").map {
            protocol_getMethodDescription($0, selector, false, true).name != nil
        } ?? false
        return check(declared, "WKUIDelegatePrivate's beforeunload panel", "a page leaves without asking")
    }()
}

extension WKNavigationAction {
    // Nil when this WebKit can't say, so a caller picks the answer that fits what it guards.
    var userInitiated: Bool? { MainActor.assumeIsolated { WebKitSPI.userInitiated.bool(self) } }
}
