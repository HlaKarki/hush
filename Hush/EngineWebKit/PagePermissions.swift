import AppKit
import HushCore
import WebKit

// A site's ask on one of the user's tabs. Site is the host, plus the port when there is one. App names the Mac app a
// link wants to open, and such an ask has no kinds. An extension ask names the extension, and its kinds are
// Chromium's permission messages, which the extension's own words still use. A popups ask is for the pop-ups Hush blocked on the page.
struct PermissionAsk {
    let site: String
    let kinds: [String]
    var popups = false
    // A page with no host has no site to save a choice for, so its pop-up ask offers no Always Allow.
    var remembers = true
    var app: String? = nil
    var extensionName: String? = nil
    var verb: ExtensionVerb = .add
    // An add or remove ask with a value shows the All Spaces switch, set the way the value says.
    var everywhere: Bool? = nil
    var limits: [String] = []
    var under: CGRect? = nil
}

// Grant is an installed extension asking for one of its optional permissions, and update is a new version that asks for more than the old one.
enum ExtensionVerb: String {
    case add, remove, grant, update
}

// An extension's chrome.permissions.request, with Chromium's messages for only the permissions it asks for.
struct ExtensionGrantAsk {
    let id: String
    let name: String
    let messages: [String]
}

// Always only answers a popups ask, and everywhere is allow with the All Spaces switch on.
enum PermissionAnswer: String {
    case allow, deny, dismiss, always, everywhere
}

@MainActor
protocol PagePermissionPresenter: AnyObject {
    func ask(_ ask: PermissionAsk, from page: HushPage, reply: @escaping (PermissionAnswer) -> Void)
    // The page settled the ask itself after an answer, or when it left or hid, so only the UI has to go.
    func dropAsk(from page: HushPage)
}

// WebKit raises when a decision handler is freed uncalled, so every way out of a page's waiting ask answers it.
@MainActor
final class SiteAsk {
    enum Kind: String {
        case permission
        case popups = "pop-ups"
    }

    let kind: Kind
    private let once: AnswerOnce<PermissionAnswer>

    init(_ kind: Kind, settle: @escaping (PermissionAnswer) -> Void) {
        self.kind = kind
        once = AnswerOnce(settle)
    }

    func answer(_ reply: PermissionAnswer) { once.answer(reply) }
}

extension WKSecurityOrigin {
    // The host, and the port only when the origin has one, as a prompt or a dialog title names a site.
    var site: String { port == 0 ? host : "\(host):\(port)" }

    var origin: String? { SiteAnswers.origin(scheme: `protocol`, host: host, port: port) }

    // A task hears a refusal with the origin ending in a slash.
    var refused: String { origin.map { $0 + "/" } ?? "this page" }
}

// A window.open Hush turned down, kept so Open can load its address.
struct HeldPopup {
    let url: URL?
    let window: Bool
    let size: NSSize?
}

extension HushPage {
    // Only WebKit's private flag tells a script's window.open from a click's, so without it WebKit keeps its own silent block.
    static var tellsClick: Bool { WebKitSPI.userInitiated.present }

    private static let mostHeld = 25

    static func kinds(_ type: WKMediaCaptureType) -> [SiteAnswers.Kind] {
        switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
    }

    // MARK: Location, camera and microphone

    // WebKit keeps no answer, so the user's saved one answers first and the prompt asks only for the kinds that have none.
    func askSite(_ kinds: [SiteAnswers.Kind], top: WKSecurityOrigin, asking: WKSecurityOrigin, decide answer: @escaping (Bool) -> Void) {
        let names = kinds.map(\.rawValue)
        // A location, camera or microphone grant makes macOS ask for Hush itself on the user's screen, so a test instance never hands WebKit one.
        let macAsks = kinds != [.notifications]
        let decide: (Bool) -> Void = { [testing = profile.testing] grant in
            if grant, testing, macAsks { Log.line("FAIL a test instance was about to grant \(names.joined(separator: ", "))") }
            answer(grant && !(testing && macAsks))
        }
        guard let permissions else {
            decide(false)
            if kinds == [.location] { return locationDenied(for: asking) }
            guard let refuse else { return }
            Log.line("\(names.joined(separator: ", ")) ask from a task's page denied")
            return refuse(.permission(names, origin: asking.refused))
        }
        let origin = SiteAnswers.origin(scheme: top.protocol, host: top.host, port: top.port)
        switch profile.sitePermissions.verdict(for: kinds, at: origin) {
        case .allow:
            Log.line("permission allowed by a saved answer: \(names.joined(separator: ", "))")
            decide(true)
        case .deny:
            Log.line("permission denied by a saved answer: \(names.joined(separator: ", "))")
            decide(false)
        case .ask(let open):
            guard siteAsk == nil, appLink == nil else {
                Log.line("permission denied while another ask waits: \(names.joined(separator: ", "))")
                return decide(false)
            }
            let asked = open.map(\.rawValue)
            Log.line("permission ask from a page: \(asked.joined(separator: ", "))")
            let ask = SiteAsk(.permission) { [weak self] reply in
                Log.line("permission \(reply.rawValue): \(asked.joined(separator: ", "))")
                switch reply {
                case .allow, .always, .everywhere:
                    if let origin { self?.keepAnswer(.allow, for: open, at: origin) }
                    decide(true)
                case .deny:
                    if let origin { self?.keepAnswer(.deny, for: open, at: origin) }
                    decide(false)
                case .dismiss:
                    decide(false)
                }
            }
            wait(ask, PermissionAsk(site: top.site, kinds: asked), in: permissions)
        }
    }

    private func keepAnswer(_ answer: SiteAnswers.Answer, for kinds: [SiteAnswers.Kind], at origin: String) {
        profile.sitePermissions.keep(answer, for: kinds, at: origin)
        if kinds.contains(.notifications) { SiteNoteCenter.shared.tell(answer == .allow, for: origin, in: profile) }
    }

    private func wait(_ ask: SiteAsk, _ question: PermissionAsk, in presenter: PagePermissionPresenter) {
        siteAsk = ask
        presenter.ask(question, from: self) { [weak self] reply in
            guard let self, siteAsk === ask else { return }
            siteAsk = nil
            ask.answer(reply)
        }
    }

    // MARK: Pop-ups

    // Chromium lets a page open a window for 5 s after the user's press or key and asks after that.
    static let activation: TimeInterval = 5

    // True when Hush turns the window.open down, so the page's call answers null. Features come only with a pop-up window's ask.
    // A page Claude drives keeps WebKit's own gesture, so only a page the user has reads Hush's record of the user's input.
    func blocksPopup(_ action: WKNavigationAction, window features: WKWindowFeatures?) -> Bool {
        guard Self.tellsClick else { return false }
        let gesture = action.userInitiated != false
        if agentRig == nil || isUsers, let view = web as? PageWebView {
            let age = view.spendInput()
            if gesture { return false }
            Log.line("a window.open past WebKit's gesture, the user's last press or key \(age.map { String(format: "%.1f s ago", $0) } ?? "never")")
            if (age ?? .infinity) < Self.activation { return false }
        } else if gesture {
            return false
        }
        let origin = url.flatMap(SiteAnswers.origin)
        switch profile.sitePermissions.verdict(for: [.popups], at: origin) {
        case .allow: return false
        case .deny:
            Log.line("a pop-up no click opened was blocked by a saved answer")
            return true
        case .ask: break
        }
        let site = url?.site ?? "This page"
        guard let permissions else {
            Log.line("a pop-up no click opened was blocked on a page with no prompt")
            refuse?(.popup(site: site))
            return true
        }
        guard siteAsk?.kind != .permission, appLink == nil else {
            Log.line("a pop-up no click opened was blocked while another ask waits")
            return true
        }
        if heldPopups.count < Self.mostHeld {
            let size = features.flatMap { f in f.width.flatMap { w in f.height.map { NSSize(width: w.doubleValue, height: $0.doubleValue) } } }
            heldPopups.append(HeldPopup(url: action.request.url, window: features != nil, size: size))
        }
        // One ask covers every pop-up the page tried, as Chromium's blocked pop-up ask does.
        guard siteAsk == nil else { return true }
        Log.line("pop-ups from a page blocked, waiting for the user")
        let ask = SiteAsk(.popups) { [weak self] reply in
            guard let self else { return }
            Log.line("blocked pop-ups: \(reply.rawValue)")
            let held = heldPopups
            heldPopups = []
            guard reply == .allow || reply == .always else { return }
            if reply == .always, let origin { profile.sitePermissions.keep(.allow, for: [.popups], at: origin) }
            open(held)
        }
        wait(ask, PermissionAsk(site: site, kinds: [SiteAnswers.Kind.popups.rawValue], popups: true, remembers: origin != nil), in: permissions)
        return true
    }

    // Hush's own load opens files and hush:// pages, which no page may reach, so only a web address opens, with no opener.
    private func open(_ held: [HeldPopup]) {
        for popup in held {
            guard let target = popup.url, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else {
                Log.line("a blocked pop-up with no web address stayed closed")
                continue
            }
            guard popup.window, !keepsPopupsInside else {
                openSeparately(target, foreground: true, opening: .tab)
                continue
            }
            guard let page = makePopup?(profile.configuration(), popup.size) else { continue }
            Log.line("a blocked pop-up window opened")
            page.load(target)
        }
    }

    // MARK: Leaving

    // A new document, a sleep or a close ends what the old page asked, and nothing is kept for it.
    func dropAsks() {
        dropAppLink()
        fileChooser?.drop()
        guard let ask = siteAsk else { return heldPopups = [] }
        siteAsk = nil
        Log.line("\(ask.kind.rawValue) ask dropped")
        ask.answer(.dismiss)
        heldPopups = []
        permissions?.dropAsk(from: self)
    }
}
