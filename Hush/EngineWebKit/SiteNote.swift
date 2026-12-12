import AppKit
import HushCore
import WebKit

// Found at run time, so a WebKit without this C API still launches and shows no site notifications.
private struct NoteAPI {
    typealias Ref = OpaquePointer
    let pageContext: @convention(c) (Ref) -> Ref?
    let manager: @convention(c) (Ref) -> Ref?
    let setProvider: @convention(c) (Ref, UnsafeRawPointer) -> Void
    let didShow: @convention(c) (Ref, UInt64) -> Void
    let didClick: @convention(c) (Ref, Ref) -> Void
    let didClose: @convention(c) (Ref, Ref) -> Void
    let id: @convention(c) (Ref) -> UInt64
    let coreID: @convention(c) (Ref) -> Ref?
    let dictionary: @convention(c) (Ref) -> Unmanaged<NSDictionary>?
    let array: @convention(c) (UnsafePointer<Ref?>, Int) -> Ref?
    let release: @convention(c) (Ref) -> Void
    // Only saved answers need these, so a WebKit without them still shows notifications.
    let removePolicies: (@convention(c) (Ref, Ref) -> Void)?
    let updatePolicy: (@convention(c) (Ref, Ref, Bool) -> Void)?
    let string: (@convention(c) (UnsafePointer<CChar>) -> Ref?)?
    let originFrom: (@convention(c) (Ref) -> Ref?)?
    let makeDictionary: (@convention(c) (UnsafePointer<Ref?>, UnsafePointer<Ref?>, Int) -> Ref?)?
    let boolean: (@convention(c) (Bool) -> Ref?)?

    static let loaded: NoteAPI? = {
        let me = UnsafeMutableRawPointer(bitPattern: -2)
        var missing: [String] = []
        func find<T>(_ name: String, _ type: T.Type) -> T? {
            guard let found = dlsym(me, name) else {
                missing.append(name)
                return nil
            }
            return unsafeBitCast(found, to: type)
        }
        func optional<T>(_ name: String, _ type: T.Type) -> T? { dlsym(me, name).map { unsafeBitCast($0, to: type) } }
        let api = NoteAPI(
            pageContext: find("WKPageGetContext", (@convention(c) (Ref) -> Ref?).self) ?? { _ in nil },
            manager: find("WKContextGetNotificationManager", (@convention(c) (Ref) -> Ref?).self) ?? { _ in nil },
            setProvider: find("WKNotificationManagerSetProvider", (@convention(c) (Ref, UnsafeRawPointer) -> Void).self) ?? { _, _ in },
            didShow: find("WKNotificationManagerProviderDidShowNotification", (@convention(c) (Ref, UInt64) -> Void).self) ?? { _, _ in },
            didClick: find("WKNotificationManagerProviderDidClickNotification_b", (@convention(c) (Ref, Ref) -> Void).self) ?? { _, _ in },
            didClose: find("WKNotificationManagerProviderDidCloseNotifications", (@convention(c) (Ref, Ref) -> Void).self) ?? { _, _ in },
            id: find("WKNotificationGetID", (@convention(c) (Ref) -> UInt64).self) ?? { _ in 0 },
            // The click and the close name a notification by this id, which the C API names for tests but WebKit's own calls take.
            coreID: find("WKNotificationCopyCoreIDForTesting", (@convention(c) (Ref) -> Ref?).self) ?? { _ in nil },
            dictionary: find("WKNotificationCopyDictionaryRepresentation", (@convention(c) (Ref) -> Unmanaged<NSDictionary>?).self) ?? { _ in nil },
            array: find("WKArrayCreate", (@convention(c) (UnsafePointer<Ref?>, Int) -> Ref?).self) ?? { _, _ in nil },
            release: find("WKRelease", (@convention(c) (Ref) -> Void).self) ?? { _ in },
            removePolicies: optional("WKNotificationManagerProviderDidRemoveNotificationPolicies", (@convention(c) (Ref, Ref) -> Void).self),
            updatePolicy: optional("WKNotificationManagerProviderDidUpdateNotificationPolicy", (@convention(c) (Ref, Ref, Bool) -> Void).self),
            string: optional("WKStringCreateWithUTF8CString", (@convention(c) (UnsafePointer<CChar>) -> Ref?).self),
            originFrom: optional("WKSecurityOriginCreateFromString", (@convention(c) (Ref) -> Ref?).self),
            makeDictionary: optional("WKDictionaryCreate", (@convention(c) (UnsafePointer<Ref?>, UnsafePointer<Ref?>, Int) -> Ref?).self),
            boolean: optional("WKBooleanCreate", (@convention(c) (Bool) -> Ref?).self))
        guard missing.isEmpty else {
            Log.line("webkit: no site notifications, since WebKit lacks \(missing.joined(separator: ", "))")
            return nil
        }
        return api
    }()

    func close(_ manager: Ref, _ uuid: Ref) {
        var item: Ref? = uuid
        guard let list = withUnsafePointer(to: &item, { array($0, 1) }) else { return }
        didClose(manager, list)
        release(list)
    }
}

@MainActor
final class SiteNote {
    fileprivate enum Source {
        case page(ref: OpaquePointer, id: UInt64, uuid: OpaquePointer)
        case worker(store: WKWebsiteDataStore, data: NSDictionary)
        case face(clicked: (Int?) -> Void, closed: (Bool) -> Void)
    }

    fileprivate let source: Source
    // The site's own tag is in the key, so nothing logs it.
    let key: String
    let title: String
    let message: String
    let context: String
    let origin: URL?
    // The page that posted it. A service worker's notification has none, so its site picks the tab through focus().
    let page: URL?
    fileprivate(set) var icon: NSImage?
    let iconURL: URL?
    // WebKit drops a worker's actions before the app sees them, so only an extension's banner carries buttons.
    let buttons: [(title: String, typed: Bool)]
    // WebKit has no renotify, so a replacement always stays quiet.
    let renotify = false
    let profile: String
    // The profile object itself, since a private profile has its regular profile's folder.
    weak var home: HushProfile?

    fileprivate init(_ data: NSDictionary, source: Source, page: URL?, profile: HushProfile) {
        self.source = source
        self.page = page
        self.profile = profile.folder
        home = profile
        buttons = []
        title = data["WebNotificationTitleKey"] as? String ?? ""
        message = data["WebNotificationBodyKey"] as? String ?? ""
        context = data["WebNotificationOriginKey"] as? String ?? ""
        origin = URL(string: context)
        iconURL = (data["WebNotificationIconURLKey"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let tag = data["WebNotificationTagKey"] as? String ?? ""
        let uuid = data["WebNotificationUUIDStringKey"] as? String ?? UUID().uuidString
        // A site that posts again under its tag replaces its own notification, as Chromium keys one.
        key = tag.isEmpty ? uuid : [profile.folder, context, tag].joined(separator: "\n")
    }

    init(key: String, title: String, message: String, context: String, icon: NSImage?, buttons: [String], profile: String, home: HushProfile? = nil,
         clicked: @escaping (Int?) -> Void, closed: @escaping (Bool) -> Void) {
        source = .face(clicked: clicked, closed: closed)
        self.key = key
        self.title = title
        self.message = message
        self.context = context
        origin = nil
        page = nil
        self.icon = icon
        iconURL = nil
        self.buttons = buttons.map { ($0, false) }
        self.profile = profile
        self.home = home
    }

    func banner(replaces: Bool) -> SiteBanner {
        SiteBanner(title: title, message: message, context: context, origin: origin, buttons: buttons, replaces: replaces, renotify: renotify)
    }

    func click(button: Int? = nil) {
        switch source {
        case .page(let ref, _, let uuid):
            guard let manager = SiteNoteCenter.shared.manager(of: ref) else { return }
            NoteAPI.loaded?.didClick(manager, uuid)
        case .worker(let store, let data):
            // A worker's own close() reaches no app, so a clicked notification leaves the list as a site that closes it on click expects.
            SiteNoteCenter.shared.drop(self)
            SiteNoteStore.answer(store, "_processPersistentNotificationClick:completionHandler:", data)
        case .face(let clicked, _): clicked(button)
        }
    }

    // WebKit's close carries only the notification's id, so a page or worker hears one close whoever closed the banner.
    func closed(byUser: Bool) {
        if case .face(_, let gone) = source { return gone(byUser) }
        tellClosed()
        SiteNoteCenter.shared.drop(self)
    }

    fileprivate func tellClosed() {
        switch source {
        case .page(let ref, _, let uuid):
            guard let manager = SiteNoteCenter.shared.manager(of: ref) else { return }
            NoteAPI.loaded?.close(manager, uuid)
        case .worker(let store, let data): SiteNoteStore.answer(store, "_processPersistentNotificationClose:completionHandler:", data)
        case .face: break
        }
    }

    private var released = false
    fileprivate func release() {
        guard !released else { return }
        released = true
        if case .page(_, _, let uuid) = source { NoteAPI.loaded?.release(uuid) }
    }

    fileprivate var webID: UInt64? {
        if case .page(_, let id, _) = source { return id }
        return nil
    }
}

// A freed view's context address comes back for the next view, so a manager is read only through a view still alive.
@MainActor
private final class Watched {
    weak var view: WKWebView?
    weak var page: HushPage?
    init(_ view: WKWebView, _ page: HushPage) {
        self.view = view
        self.page = page
    }
}

// Every site notification of every profile comes through here: a page's from the C provider on its context, a worker's from its profile's store.
@MainActor
final class SiteNoteCenter: NSObject {
    static let shared = SiteNoteCenter()
    var onShow: ((SiteNote) -> Void)?
    var onClose: ((String) -> Void)?
    // What WebKit still holds open, by key. A page's clicked notification stays, since its page can still close it or post over it.
    private var held: [String: SiteNote] = [:]
    private var watched: [NSValue: Watched] = [:]

    // Reading the page ref through KVC hung WebKit's main thread in a probe, so it goes through the method itself.
    private static func ref(of view: WKWebView) -> OpaquePointer? {
        typealias Read = @convention(c) (AnyObject, Selector) -> OpaquePointer?
        let spi = WebKitSPI.pageRefForTransition
        return spi.imp(view, as: Read.self)?(view, spi.selector)
    }

    private static func key(_ ref: OpaquePointer) -> NSValue { NSValue(pointer: UnsafeRawPointer(ref)) }

    fileprivate func manager(of ref: OpaquePointer) -> OpaquePointer? {
        guard let api = NoteAPI.loaded, watched[Self.key(ref)]?.view != nil, let context = api.pageContext(ref) else { return nil }
        return api.manager(context)
    }

    private func live() -> [(ref: OpaquePointer, page: HushPage)] {
        watched = watched.filter { $0.value.view != nil && $0.value.page != nil }
        return watched.compactMap { key, entry in entry.page.flatMap { page in key.pointerValue.map { (OpaquePointer($0), page) } } }
    }

    // WebKit names a notification's page only by its C ref, so each view a page builds is remembered by that ref.
    func watch(_ view: WKWebView, page: HushPage) {
        guard let api = NoteAPI.loaded, let ref = Self.ref(of: view), let context = api.pageContext(ref), let made = api.manager(context) else { return }
        let others = Set(live().compactMap { manager(of: $0.ref) })
        watched[Self.key(ref)] = Watched(view, page)
        guard !others.contains(made) else { return }
        // The permissions callback names its manager only by the client info, so each manager gets a table of its own.
        providers = providers.filter { others.contains($0.value) }
        serials += 1
        providers[serials] = made
        let table = Self.provider(serial: serials)
        api.setProvider(made, table)
        table.deallocate()
    }

    private var providers: [Int: OpaquePointer] = [:]
    private var serials = 0

    private func isTask(_ page: HushPage) -> Bool { page.onRefused != nil }

    // A new web process takes its first notification answers from here, so a task's page starts with none of the user's.
    fileprivate func answers(serial: Int) -> OpaquePointer? {
        guard let api = NoteAPI.loaded, let make = api.makeDictionary, let boolean = api.boolean, let string = api.string,
              let manager = providers[serial] else { return nil }
        let pages = live().filter { self.manager(of: $0.ref) == manager }.map(\.page)
        guard let profile = pages.first?.profile, !pages.contains(where: isTask) else { return nil }
        let saved = profile.sitePermissions.answers(for: .notifications)
        guard !saved.isEmpty else { return nil }
        var keys: [OpaquePointer?] = []
        var values: [OpaquePointer?] = []
        for (origin, allowed) in saved {
            guard let key = origin.withCString({ string($0) }), let value = boolean(allowed) else { continue }
            keys.append(key)
            values.append(value)
        }
        defer { (keys + values).compactMap { $0 }.forEach(api.release) }
        return make(keys, values, keys.count)
    }

    // A gone page's banner stays up, so answering it reaches no manager and only shows a tab still on that page.
    func unwatch(_ view: WKWebView) {
        guard let ref = Self.ref(of: view) else { return }
        watched[Self.key(ref)] = nil
    }

    fileprivate func shown(_ notification: OpaquePointer, on pageRef: OpaquePointer?) {
        guard let api = NoteAPI.loaded, let pageRef, let owner = manager(of: pageRef), let page = watched[Self.key(pageRef)]?.page,
              let data = api.dictionary(notification)?.takeRetainedValue(), let uuid = api.coreID(notification) else {
            return Log.line("a site notification from a page Hush doesn't know was dropped")
        }
        let id = api.id(notification)
        let note = SiteNote(data, source: .page(ref: pageRef, id: id, uuid: uuid), page: page.url, profile: page.profile)
        guard !isTask(page) else {
            Log.line("a task's page posted a notification, which was refused")
            api.close(owner, uuid)
            note.release()
            return page.onRefused?(.permission(["notifications"], origin: note.context + "/")) ?? ()
        }
        guard allowed(note, in: page.profile) else {
            api.close(owner, uuid)
            return note.release()
        }
        replace(with: note)
        // A page hears its notification's show event only once the app says it showed, as Chromium sends it at once.
        api.didShow(owner, id)
        post(note)
    }

    fileprivate func showWorker(_ data: NSDictionary, store: WKWebsiteDataStore, profile: HushProfile) {
        let note = SiteNote(data, source: .worker(store: store, data: data), page: nil, profile: profile)
        // WebKit takes the delegate's call as the show, so a dropped one gets the close a banner the user closed would send.
        guard allowed(note, in: profile) else { return note.tellClosed() }
        replace(with: note)
        post(note)
    }

    // A web process keeps the answers it started with until Hush tells it otherwise, and a worker's process can miss that, so every banner asks the saved answer.
    private func allowed(_ note: SiteNote, in profile: HushProfile) -> Bool {
        guard profile.sitePermissions.verdict(for: [.notifications], at: note.origin.flatMap(SiteAnswers.origin(of:))) == .allow else {
            Log.line("a site notification with no saved allow was dropped")
            return false
        }
        return true
    }

    // Chromium tells a page's old notification it closed when a new one takes its tag, so the page hears the same here.
    private func replace(with note: SiteNote) {
        guard let old = held.removeValue(forKey: note.key) else { return }
        if old.webID != nil { old.tellClosed() }
        old.release()
    }

    private func post(_ note: SiteNote) {
        held[note.key] = note
        guard let address = note.iconURL, address.scheme != "data" else {
            note.icon = HushPage.icon(from: note.iconURL.flatMap { try? Data(contentsOf: $0) })
            onShow?(note)
            return
        }
        Task {
            // WebKit hands over the icon's address and not its picture, so a slow one gets 3 s before the banner goes without it.
            note.icon = HushPage.icon(from: await HushPage.iconData(at: address, timeout: 3))
            guard held[note.key] === note else { return }
            onShow?(note)
        }
    }

    // A page's own close() or its leaving reaches the app only as a cancel, after which WebKit forgets the notification.
    fileprivate func cancelled(_ notification: OpaquePointer, destroyed: Bool) {
        guard let api = NoteAPI.loaded else { return }
        let id = api.id(notification)
        // WebKit numbers notifications from one counter for the whole app, so two pages never share an id.
        guard let (key, note) = held.first(where: { $0.value.webID == id }) else { return }
        held[key] = nil
        // WebKit sends the page no close event for its own close(), and still holds the notification here, so this one says it closed.
        if !destroyed { note.tellClosed() }
        note.release()
        onClose?(key)
    }

    // The face keeps its own notifications by id, so they skip the held list.
    func show(_ note: SiteNote) { onShow?(note) }
    func close(_ key: String) { onClose?(key) }

    fileprivate func drop(_ note: SiteNote) {
        if held[note.key] === note { held[note.key] = nil }
        note.release()
    }

    fileprivate func displayed(in store: WKWebsiteDataStore, origin: String?) -> [NSDictionary] {
        held.values.compactMap { note in
            guard case .worker(let from, let data) = note.source, from === store, note.origin.flatMap(SiteAnswers.origin(of:)) == origin else { return nil }
            return data
        }
    }

    // WebKit keeps a granted origin in each view's own context, so a reset tells every open page of the profile to forget it.
    func forgetAnswer(for origin: String, in profile: HushProfile) {
        guard let api = NoteAPI.loaded, let remove = api.removePolicies, withOrigin(origin, { site in
            var item: OpaquePointer? = site
            guard let list = withUnsafePointer(to: &item, { api.array($0, 1) }) else { return }
            defer { api.release(list) }
            for manager in managers(of: profile) { remove(manager, list) }
        }) else {
            return Log.line("webkit: no way to reset a notifications answer, so open pages keep it until they reload in a new process")
        }
    }

    // WebKit hands an answer only to the context of the view that asked, so every other open page of the profile hears it here.
    func tell(_ allowed: Bool, for origin: String, in profile: HushProfile) {
        guard let api = NoteAPI.loaded, let update = api.updatePolicy, withOrigin(origin, { site in
            for manager in managers(of: profile) { update(manager, site, allowed) }
        }) else {
            return Log.line("webkit: no way to pass a notifications answer to open pages, so each reads it once it loads in a new process")
        }
    }

    private func withOrigin(_ origin: String, _ body: (OpaquePointer) -> Void) -> Bool {
        guard let api = NoteAPI.loaded, let string = api.string, let originFrom = api.originFrom,
              let text = origin.withCString({ string($0) }) else { return false }
        defer { api.release(text) }
        guard let site = originFrom(text) else { return false }
        defer { api.release(site) }
        body(site)
        return true
    }

    // A task's page never hears the user's answers, so it reads its site as never answered and its own ask is turned down.
    private func managers(of profile: HushProfile) -> Set<OpaquePointer> {
        let pages = live()
        let tasks = Set(pages.filter { isTask($0.page) }.compactMap { manager(of: $0.ref) })
        return Set(pages.filter { $0.page.profile === profile }.compactMap { manager(of: $0.ref) }).subtracting(tasks)
    }

    // WebKit copies the provider when it's set, so the caller frees the table right after.
    private static func provider(serial: Int) -> UnsafeMutableRawPointer {
        let table = UnsafeMutableRawPointer.allocate(byteCount: 72, alignment: 8)
        table.initializeMemory(as: UInt8.self, repeating: 0, count: 72)
        table.storeBytes(of: UnsafeRawPointer(bitPattern: serial), toByteOffset: 8, as: UnsafeRawPointer?.self)
        let show: @convention(c) (OpaquePointer?, OpaquePointer?, UnsafeRawPointer?) -> Void = { page, notification, _ in
            guard let notification else { return }
            MainActor.assumeIsolated { SiteNoteCenter.shared.shown(notification, on: page) }
        }
        let cancel: @convention(c) (OpaquePointer?, UnsafeRawPointer?) -> Void = { notification, _ in
            guard let notification else { return }
            MainActor.assumeIsolated { SiteNoteCenter.shared.cancelled(notification, destroyed: false) }
        }
        let destroyed: @convention(c) (OpaquePointer?, UnsafeRawPointer?) -> Void = { notification, _ in
            guard let notification else { return }
            MainActor.assumeIsolated { SiteNoteCenter.shared.cancelled(notification, destroyed: true) }
        }
        let permissions: @convention(c) (UnsafeRawPointer?) -> OpaquePointer? = { info in
            OpaquePointer(bitPattern: MainActor.assumeIsolated { Int(bitPattern: SiteNoteCenter.shared.answers(serial: Int(bitPattern: info))) })
        }
        // The table is WKNotificationProviderV0: version, client info, then show, cancel, destroyed, add and remove manager, permissions, clear.
        table.storeBytes(of: unsafeBitCast(show, to: UnsafeRawPointer.self), toByteOffset: 16, as: UnsafeRawPointer.self)
        table.storeBytes(of: unsafeBitCast(cancel, to: UnsafeRawPointer.self), toByteOffset: 24, as: UnsafeRawPointer.self)
        table.storeBytes(of: unsafeBitCast(destroyed, to: UnsafeRawPointer.self), toByteOffset: 32, as: UnsafeRawPointer.self)
        table.storeBytes(of: unsafeBitCast(permissions, to: UnsafeRawPointer.self), toByteOffset: 56, as: UnsafeRawPointer.self)
        return table
    }

    // WebKit denies an ask outside a click even for a site with an answer, so a site that asks at load would nag the user on every load.
    static func addKeptAnswer(to configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(keptAnswerScript)
    }

    private static let keptAnswerScript = WKUserScript(source: keptAnswer, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    private static let keptAnswer = """
        (() => {
          const N = window.Notification;
          if (typeof N !== "function" || typeof N.requestPermission !== "function") return;
          const ask = N.requestPermission;
          N.requestPermission = function (callback) {
            const now = N.permission;
            if (now === "default") return ask.apply(this, arguments);
            const answer = Promise.resolve(now);
            if (typeof callback === "function") answer.then(callback);
            return answer;
          };
        })()
        """

    // Hush posts a banner itself through the shell's Notifier, which a test instance only records, so any post that reaches macOS here fails the run.
    static func keepOffMac() {
        let post: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
            Log.line("FAIL site notification reached macOS in a test instance")
        }
        let add: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { _, _, _ in
            Log.line("FAIL site notification reached macOS in a test instance")
        }
        let ask: @convention(block) (AnyObject, UInt, AnyObject?) -> Void = { _, _, _ in
            Log.line("FAIL a test instance asked macOS to show notifications")
        }
        let guards: [(String, String, AnyObject)] = [
            ("_NSConcreteUserNotificationCenter", "deliverNotification:", post as AnyObject),
            ("_NSConcreteUserNotificationCenter", "scheduleNotification:", post as AnyObject),
            ("NSUserNotificationCenter", "deliverNotification:", post as AnyObject),
            ("NSUserNotificationCenter", "scheduleNotification:", post as AnyObject),
            ("UNUserNotificationCenter", "addNotificationRequest:withCompletionHandler:", add as AnyObject),
            ("UNUserNotificationCenter", "requestAuthorizationWithOptions:completionHandler:", ask as AnyObject),
        ]
        for (name, selector, block) in guards {
            guard let found = NSClassFromString(name), let method = class_getInstanceMethod(found, NSSelectorFromString(selector)) else {
                Log.line("FAIL no \(name) \(selector) to guard")
                continue
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
    }
}

// WebKit hands a worker's notifications only to its store's delegate, so each profile's store gets one.
@MainActor
final class SiteNoteStore: NSObject {
    private weak var profile: HushProfile?

    init?(profile: HushProfile) {
        let set = NSSelectorFromString("set_delegate:")
        guard NoteAPI.loaded != nil, WebKitSPI.check(profile.store.responds(to: set), "WKWebsiteDataStore's set_delegate:", "a service worker's notifications never show") else { return nil }
        self.profile = profile
        super.init()
        profile.store.perform(set, with: self)
    }

    @objc(websiteDataStore:showNotification:)
    func show(_ store: WKWebsiteDataStore, notification: NSObject) {
        guard let profile, let data = notification.value(forKey: "dictionaryRepresentation") as? NSDictionary else { return }
        SiteNoteCenter.shared.showWorker(data, store: store, profile: profile)
    }

    // A worker's getNotifications() reads this list, so a replaced or answered notification leaves it.
    @objc(websiteDataStore:getDisplayedNotificationsForWorkerOrigin:completionHandler:)
    func displayed(_ store: WKWebsiteDataStore, origin: WKSecurityOrigin, completionHandler: @escaping ([NSDictionary]) -> Void) {
        let site = SiteAnswers.origin(scheme: origin.protocol, host: origin.host, port: origin.port)
        completionHandler(SiteNoteCenter.shared.displayed(in: store, origin: site))
    }

    fileprivate static func answer(_ store: WKWebsiteDataStore, _ name: String, _ data: NSDictionary) {
        let selector = NSSelectorFromString(name)
        guard WebKitSPI.check(store.responds(to: selector), "WKWebsiteDataStore's \(name)", "the worker never hears the answer") else { return }
        typealias Call = @convention(c) (AnyObject, Selector, NSDictionary, @escaping @convention(block) (Bool) -> Void) -> Void
        unsafeBitCast(store.method(for: selector), to: Call.self)(store, selector, data) { handled in
            if !handled { Log.line("a service worker didn't take a notification answer") }
        }
    }
}
