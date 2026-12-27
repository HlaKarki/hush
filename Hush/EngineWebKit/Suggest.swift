import Foundation
import HushCore

// WebKit has no suggest service, so the command bar asks the search engine's suggest server itself, one question at a time per
// browser, with a session that keeps no cookies, cache or credentials.
@MainActor
final class SuggestFetch {
    static let flag = "--hush-suggest="
    // A test instance asks only the server a test named, so a test never sends what it typed to a real search engine.
    private(set) static var origin: URL?
    private(set) static var testing = false
    private static var failedHosts: Set<String> = []

    static func configure(testing: Bool, args: [String]) {
        self.testing = testing
        origin = testing ? args.last { $0.hasPrefix(flag) }.flatMap { URL(string: String($0.dropFirst(flag.count))) } : nil
    }

    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
    }

    // Answers false when nothing will be asked, so the caller's history answer is the last one.
    func ask(_ text: String, site: SearchSite?, answer: @escaping @MainActor ([Suggestion]) -> Void) -> Bool {
        cancel()
        guard SearchSuggest.suitable(text), !Self.testing || Self.origin != nil,
              let url = SearchSuggest.endpoint(for: text, site: site, origin: Self.origin) else { return false }
        task = Task { [weak self] in
            // Chromium waits 100 ms after a key before it asks, so a fast typist sends one question.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let terms = await Self.fetch(url)
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            answer(SearchSuggest.suggestions(terms ?? [], for: text, site: site))
        }
        return true
    }

    private static func fetch(_ url: URL) async -> [String]? {
        let host = url.host() ?? ""
        if testing, host != origin?.host() {
            Log.line("FAIL suggest fetch to \(host) in a test instance")
            return nil
        }
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let terms = SearchSuggest.terms(from: data, charset: response.textEncodingName) { return terms }
            failed(host, "status \(status) with \(data.count) bytes")
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            failed(host, "\((error as NSError).domain) \((error as NSError).code)")
        }
        return nil
    }

    // A failing server fails on every key, so its host is logged once a launch, and the text never is.
    private static func failed(_ host: String, _ why: String) {
        guard failedHosts.insert(host).inserted else { return }
        Log.line("suggest: \(host) gave no suggestions: \(why)")
    }

    // The default agent names this app and the Mac's system build, so the request says only that a Mac asks.
    private nonisolated static let session: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.httpCookieStorage = nil
        setup.httpShouldSetCookies = false
        setup.httpCookieAcceptPolicy = .never
        setup.urlCredentialStorage = nil
        setup.urlCache = nil
        setup.requestCachePolicy = .reloadIgnoringLocalCacheData
        setup.timeoutIntervalForRequest = 5
        setup.timeoutIntervalForResource = 10
        setup.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"]
        return URLSession(configuration: setup)
    }()
}

extension HushBrowser {
    // History answers first and the search engine's suggestions follow, the two steps Chromium's autocomplete answers in.
    func suggest(_ text: String, keyword: String = "", preventInline: Bool, onUpdate: @escaping ([Suggestion], Bool) -> Void) {
        let site = keyword.isEmpty ? nil : profile.siteSearches().first { $0.keyword == keyword }
        ranking?.cancel()
        suggestions.cancel()
        if !keyword.isEmpty, site == nil { return onUpdate([], true) }
        let pages = keyword.isEmpty ? profile.visitedPages : []
        // Ranking 20,000 pages held the main thread about 150 ms a key, so it runs off it and a key typed since drops its answer.
        ranking = Task { [weak self] in
            let found = await Task.detached { Self.history(text, in: pages, preventInline: preventInline) }.value
            guard !Task.isCancelled, let self else { return }
            // A question carries the typed text to the search engine before Return, so a private window asks none.
            let asked = !self.profile.isPrivate && self.suggestions.ask(text, site: site) { onUpdate(found + $0, true) }
            onUpdate(found, !asked)
        }
    }

    func deleteSuggestion(url: String) -> Bool { profile.forget(url) }

    private nonisolated static func history(_ text: String, in pages: [VisitedPage], preventInline: Bool) -> [Suggestion] {
        guard !pages.isEmpty else { return [] }
        var found = HistoryRank.matches(text, in: pages, now: Date()).map {
            Suggestion(url: $0.url, text: HistoryContents.shown($0.url, typed: text), detail: $0.title, kind: "history-url", relevance: $0.relevance, canBeDefault: false,
                       deletable: true)
        }
        if !preventInline, let fill = HistoryRank.fill(text, in: pages) {
            found.removeAll { $0.url == fill.url }
            found.insert(Suggestion(url: fill.url, text: HistoryContents.shown(fill.url, typed: text), detail: fill.title, kind: "history-url", relevance: 1500,
                                    canBeDefault: true, inline: fill.rest, deletable: true), at: 0)
        }
        return found
    }
}
