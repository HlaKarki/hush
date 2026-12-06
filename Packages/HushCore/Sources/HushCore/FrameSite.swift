import Foundation

// An approval's bar names the frame its control sits in when that frame is another site's, since a page can frame a
// stranger's button. Sites split on private suffixes too, so two github.io pages are two sites, unlike `Site`.
public enum FrameSite {
    public static func line(page: URL?, frame: URL?) -> String? {
        guard let frame else { return nil }
        let home = web(page)
        guard let framed = web(frame) else { return home == nil ? nil : "In a frame from another site" }
        return framed.site == home?.site ? nil : "In a frame from \(framed.host)"
    }

    // An opaque origin has no protocol or host, so it stands as its bare scheme, and one no URL can hold could be any site, so it stands as `null`.
    public static func origin(protocol kind: String, host: String, port: Int, scheme: String?) -> URL {
        let site = kind.isEmpty || host.isEmpty ? "\(scheme ?? "data"):" : "\(kind)://\(host)\(port > 0 ? ":\(port)" : "")"
        return URL(string: site) ?? URL(string: "null")!
    }

    private static func web(_ url: URL?) -> (site: String, host: String)? {
        guard let url, let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "blob" { return web(URL(string: String(url.absoluteString.dropFirst("blob:".count)))) }
        guard scheme == "http" || scheme == "https", var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return (PublicSuffixList.shared.registrableDomain(host) ?? host, host)
    }
}
