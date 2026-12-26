import AppKit
import HushCore
import UserNotifications

// macOS denies the old NSUserNotificationCenter for Hush and drops each post with no error, so Hush's asks go through
// UNUserNotificationCenter, which asks the user once whether Hush may show banners.
// A test instance only records what it would post, so a test never shows a banner or that question on the user's Mac.
@MainActor
final class Notifier {
    struct Posted {
        let target: NoteTarget
        let title: String
        let subtitle: String
        let body: String
        var buttons: [SiteBanner.Button] = []
        var sound = false
        var icon: NSImage?
    }

    // What the user did with a site's banner: its body, one of the site's own buttons, or its close button.
    enum SiteAnswer: Equatable {
        case click
        case button(Int)
        case dismissed
    }

    private(set) var posted: [Posted] = []
    var onClick: ((NoteTarget) -> Void)?
    var onSite: ((Int, SiteAnswer) -> Void)?
    private let testing: Bool
    private let chain = NotificationChain()
    private var unconfirmed: [String: Int] = [:]
    private var posts = 0
    // macOS reads a banner's buttons from a category set ahead of the post, keyed here by the buttons it holds.
    private var categories: [String: UNNotificationCategory] = [:]

    init(testing: Bool) {
        self.testing = testing
        chain.onAnswer = { [weak self] target, action in self?.answered(target, action) }
        if !testing { chain.claim() }
    }

    private func answered(_ target: NoteTarget, _ action: String) {
        guard case .site(let number) = target else {
            guard action == UNNotificationDefaultActionIdentifier else { return }
            Log.line("banner clicked: \(target.id)")
            onClick?(target)
            return
        }
        let answer: SiteAnswer? = switch action {
        case UNNotificationDefaultActionIdentifier: .click
        case UNNotificationDismissActionIdentifier: .dismissed
        default: SiteBanner.button(of: action).map(SiteAnswer.button)
        }
        // macOS takes a banner down at any answer, and a banner the site already closed has nobody left to tell.
        guard let answer, posted.contains(where: { $0.target == target }) else { return }
        posted.removeAll { $0.target == target }
        unconfirmed[target.id] = nil
        Log.line("banner \(answer == .click ? "clicked" : answer == .dismissed ? "dismissed" : "button pressed"): \(target.id)")
        onSite?(number, answer)
    }

    func post(task: String, space: String, ask: AgentHost.Ask) {
        let title = ask.kind == .handoff ? "Claude needs you" : "Claude wants your OK"
        deliver(Posted(target: .task(task), title: title, subtitle: "\(task) in \(space)", body: ask.text), sound: true)
    }

    func post(waiting task: String, space: String) {
        deliver(Posted(target: .task(task), title: "Claude is waiting for you", subtitle: "\(task) in \(space)",
                       body: "Hand the page back when you're done with it."), sound: true)
    }

    func post(waiting run: String, question: String) {
        deliver(Posted(target: .chat(run), title: "Claude is waiting for you", subtitle: question,
                       body: "Hand the tab back when you're done with it."), sound: true)
    }

    // A chat that acts in the user's own tab asks there, so its banner opens the chat and the tab with it.
    func post(ok run: String, question: String, summary: String) {
        deliver(Posted(target: .chat(run), title: "Claude wants your OK", subtitle: question, body: summary), sound: true)
    }

    // Claude's ask to change the user's Spaces belongs to no task, and only one waits at a time.
    func post(edit space: String, lines: [String]) {
        deliver(Posted(target: .edit, title: "Claude wants your OK", subtitle: space, body: lines.joined(separator: "\n")), sound: true)
    }

    // A finished chat is news rather than a request, so its banner makes no sound. A new turn's banner replaces the last.
    func post(run: String, failed: Bool, question: String, body: String) {
        let title = failed ? "Claude couldn't answer" : "Claude answered"
        deliver(Posted(target: .chat(run), title: title, subtitle: question, body: body), sound: false)
    }

    // A site's notification names its site where Hush's own banners name the chat or the task.
    func post(site number: Int, banner: SiteBanner, icon: NSImage?) {
        deliver(Posted(target: .site(number), title: banner.title, subtitle: banner.site, body: banner.body,
                       buttons: banner.buttons, sound: banner.sound, icon: icon), sound: banner.sound, category: banner.category)
    }

    func withdraw(site number: Int) { withdraw(.site(number)) }

    func withdraw(task: String) { withdraw(.task(task)) }

    func withdraw(run: String) { withdraw(.chat(run)) }

    func withdrawEdit() { withdraw(.edit) }

    // A removed chat's banner would open nothing, so it goes with the chat.
    func keepChats(_ names: Set<String>) {
        for note in posted {
            if case .chat(let name) = note.target, !names.contains(name) { withdraw(run: name) }
        }
    }

    // A test clicks a banner through the same entry point a click on a real one reaches.
    func click(_ target: NoteTarget) { _ = chain.answer(target.info, UNNotificationDefaultActionIdentifier) }

    func answer(site number: Int, _ answer: SiteAnswer) {
        let action = switch answer {
        case .click: UNNotificationDefaultActionIdentifier
        case .dismissed: UNNotificationDismissActionIdentifier
        case .button(let index): SiteBanner.action(for: index)
        }
        _ = chain.answer(NoteTarget.site(number).info, action)
    }

    private func deliver(_ note: Posted, sound: Bool, category: String? = nil) {
        posted.removeAll { $0.target == note.target }
        posted.append(note)
        let id = note.target.id
        // A banner's text can quote a page, so the log names only its target.
        Log.line("banner posted: \(id)")
        guard !testing else { return }
        posts += 1
        let post = posts
        unconfirmed[id] = post
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { self?.send(note, sound: sound, category: category, post: post, allowed: status) }
        }
    }

    // Every site category reports its banner's close button, which a banner with no category never does.
    private func register(_ key: String, _ buttons: [SiteBanner.Button]) -> String {
        if let made = categories[key] { return made.identifier }
        let actions = buttons.map { UNNotificationAction(identifier: SiteBanner.action(for: $0.index), title: $0.title, options: []) }
        let made = UNNotificationCategory(identifier: "site-\(categories.count + 1)", actions: actions, intentIdentifiers: [],
                                          options: [.customDismissAction])
        categories[key] = made
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories.values))
        return made.identifier
    }

    // macOS moves an attachment's file into its own store, so the icon goes out as a PNG of its own in the temporary folder.
    private func attachment(_ icon: NSImage) -> UNNotificationAttachment? {
        guard let tiff = icon.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hush-banner-\(UUID().uuidString).png")
        guard (try? png.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "icon", url: file)
    }

    // A banner that was replaced or taken down while macOS or the user answered is no longer wanted, so only the newest post of a target goes on.
    private func send(_ note: Posted, sound: Bool, category: String?, post: Int, allowed: UNAuthorizationStatus) {
        let id = note.target.id
        guard unconfirmed[id] == post else { return }
        let center = UNUserNotificationCenter.current()
        switch allowed {
        case .denied:
            unconfirmed[id] = nil
            Log.line("banner not shown: \(id), notifications are off for Hush in System Settings")
        case .notDetermined:
            Log.line("banner permission asked")
            center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                DispatchQueue.main.async {
                    Log.line("banner permission \(granted ? "allowed" : "not allowed")")
                    self?.send(note, sound: sound, category: category, post: post, allowed: granted ? .authorized : .denied)
                }
            }
        default:
            let content = UNMutableNotificationContent()
            content.title = note.title
            content.subtitle = note.subtitle
            content.body = note.body
            if sound { content.sound = .default }
            content.userInfo = note.target.info
            if let category { content.categoryIdentifier = register(category, note.buttons) }
            if let icon = note.icon, let attached = attachment(icon) { content.attachments = [attached] }
            chain.claim()
            center.add(UNNotificationRequest(identifier: note.target.request, content: content, trigger: nil)) { [weak self] error in
                let refusal = error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" }
                DispatchQueue.main.async { self?.answered(id, post, refusal) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.answered(id, post, "no answer in 3 s") }
        }
    }

    private func answered(_ id: String, _ post: Int, _ refusal: String?) {
        guard unconfirmed[id] == post else { return }
        unconfirmed[id] = nil
        Log.line(refusal.map { "banner not confirmed by macOS: \(id), \($0)" } ?? "banner delivered: \(id)")
    }

    private func withdraw(_ target: NoteTarget) {
        guard posted.contains(where: { $0.target == target }) else { return }
        posted.removeAll { $0.target == target }
        let id = target.id
        unconfirmed[id] = nil
        Log.line("banner taken down: \(id)")
        guard !testing else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [target.request])
        center.removeDeliveredNotifications(withIdentifiers: [target.request])
    }
}

// What a banner is about: a task that asks for the user, a chat that finished, Claude's ask to change the user's Spaces, or a site's own notification.
enum NoteTarget: Equatable, Sendable {
    case task(String)
    case chat(String)
    case edit
    // The engine's id for a site's notification can hold the site's own tag, so a banner carries a number Hush counts.
    case site(Int)

    var id: String {
        switch self {
        case .task(let name): "ask-\(name)"
        case .chat(let name): "chat-\(name)"
        case .edit: "edit"
        case .site(let number): "site-\(number)"
        }
    }

    // A site's banner stays up after a quit, so its name to macOS carries the launch and the next launch's banners never replace it.
    static let launch = String(UInt32.random(in: 0...UInt32.max), radix: 16)
    var request: String {
        if case .site(let number) = self { return "site-\(Self.launch)-\(number)" }
        return id
    }

    var info: [String: String] {
        switch self {
        case .task(let name): ["task": name]
        case .chat(let name): ["run": name]
        case .edit: ["edit": "ask"]
        case .site(let number): ["site": String(number), "launch": Self.launch]
        }
    }

    init?(_ info: [AnyHashable: Any]?) {
        if let name = info?["task"] as? String {
            self = .task(name)
        } else if let name = info?["run"] as? String {
            self = .chat(name)
        } else if info?["edit"] != nil {
            self = .edit
        } else if let number = (info?["site"] as? String).flatMap(Int.init), info?["launch"] as? String == Self.launch {
            self = .site(number)
        } else {
            return nil
        }
    }
}

// macOS hands every banner's click to the center's one delegate, so the chain takes the center before each post and
// passes on whatever isn't about one of Hush's banners to the delegate it found there.
final class NotificationChain: NSObject, UNUserNotificationCenterDelegate {
    private weak var other: (any UNUserNotificationCenterDelegate)?
    var onAnswer: (@MainActor (NoteTarget, _ action: String) -> Void)?

    @MainActor
    func claim() {
        let center = UNUserNotificationCenter.current()
        if center.delegate === self { return }
        if let found = center.delegate {
            other = found
            Log.line("banner delegate taken from \(type(of: found))")
        }
        center.delegate = self
    }

    @MainActor
    func answer(_ info: [AnyHashable: Any], _ action: String) -> Bool {
        guard let target = NoteTarget(info) else { return false }
        onAnswer?(target, action)
        return true
    }

    // Without this, macOS hides Hush's own banners while Hush is the frontmost app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        if NoteTarget(notification.request.content.userInfo) != nil { return done([.banner, .list, .sound]) }
        if other?.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: done) == nil { done([]) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        guard NoteTarget(info) != nil else {
            // The engine that posted it is gone, so macOS bringing Hush forward is all a click on it can do.
            if info["site"] != nil {
                DispatchQueue.main.async { Log.line("banner from an earlier launch answered") }
                return done()
            }
            if other?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: done) == nil { done() }
            return
        }
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            _ = MainActor.assumeIsolated { self.answer(info, action) }
            done()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        other?.userNotificationCenter?(center, openSettingsFor: notification)
    }
}
