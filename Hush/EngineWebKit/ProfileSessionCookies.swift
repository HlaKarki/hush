import Foundation
import WebKit

extension HushProfile {
    private var sessionCookieFile: URL? { dir?.appending(path: "session-cookies.plist") }

    // WebKit keeps session cookies only while its network process runs, so a quit writes them down and the next launch puts them back, as Chromium's session restore does.
    func keepSessionCookies() async {
        guard let file = sessionCookieFile else { return }
        let cookies = await store.httpCookieStore.allCookies().filter(\.isSessionOnly)
        let kept: [[String: Any]] = cookies.compactMap { cookie in
            guard let properties = cookie.properties else { return nil }
            var plain: [String: Any] = [:]
            for (key, value) in properties {
                if let url = value as? URL { plain[key.rawValue] = url.absoluteString } else if value is String || value is NSNumber || value is Date { plain[key.rawValue] = value }
            }
            return plain
        }
        guard !kept.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: kept, format: .binary, options: 0)
            try data.write(to: file, options: .atomic)
            Log.line("kept \(kept.count) session cookies of \(name)")
        } catch {
            Log.line("FAIL session cookies write failed for \(name): \(error.localizedDescription)")
        }
    }

    // The file goes once read, so a crash before the next quit can't bring old session cookies back twice.
    func restoreSessionCookies() async {
        guard let file = sessionCookieFile, let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        guard let kept = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String: Any]] else { return }
        let cookies = kept.compactMap { entry in
            HTTPCookie(properties: Dictionary(uniqueKeysWithValues: entry.map { (HTTPCookiePropertyKey($0.key), $0.value) }))
        }
        for cookie in cookies { await store.httpCookieStore.setCookie(cookie) }
        Log.line("put back \(cookies.count) session cookies of \(name)")
    }
}
