import Foundation
import Network
import WebKit

// WebKit has no host resolver rules like Chromium's switch, so a test instance runs a local CONNECT proxy that sends each
// mapped host to its target on the same port, and the data stores send those hosts through it.
final class HostMap: @unchecked Sendable {
    private let rules: [(pattern: String, target: String)]
    private let queue = DispatchQueue(label: "hush.hostmap")
    private var listener: NWListener?
    private var port: NWEndpoint.Port?

    // The scenarios pass "MAP host target" pairs split by commas, where a host of * maps every host.
    init?(args: [String]) {
        let prefix = "--host-resolver-rules="
        guard let arg = args.last(where: { $0.hasPrefix(prefix) }) else { return nil }
        let parsed: [(pattern: String, target: String)] = arg.dropFirst(prefix.count).split(separator: ",").compactMap { rule in
            let words = rule.split(separator: " ")
            guard words.count == 3, words[0] == "MAP" else { return nil }
            return (String(words[1]).lowercased(), String(words[2]))
        }
        guard !parsed.isEmpty else { return nil }
        rules = parsed
    }

    private func target(for host: String) -> String? {
        let host = host.lowercased()
        return rules.first { $0.pattern == "*" || $0.pattern == host }?.target
    }

    private var starting: CheckedContinuation<Bool, Never>?

    func start() async -> Bool {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return false }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in
                starting = done
                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: self?.started(listener.port)
                    case .failed, .cancelled: self?.started(nil)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
        }
    }

    private func started(_ port: NWEndpoint.Port?) {
        guard let done = starting else { return }
        starting = nil
        self.port = port
        if let proxy { Self.proxies = [proxy] }
        done.resume(returning: port != nil)
    }

    private var proxy: ProxyConfiguration? {
        guard let port else { return nil }
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        let hosts = rules.map(\.pattern)
        if !hosts.contains("*") { proxy.matchDomains = hosts }
        return proxy
    }

    @MainActor
    func apply(to store: WKWebsiteDataStore) {
        guard let proxy else { return }
        store.proxyConfigurations = [proxy]
    }

    // The map starts before the first profile loads, so its proxy is set before any page fetches an icon.
    nonisolated(unsafe) private static var proxies: [ProxyConfiguration] = []

    // An icon comes through a session of its own, so it takes the map's proxy too and a mapped host's icon never goes to the network.
    // The shared session caches under ~/Library/Caches/<bundle id> and keeps cookies outside any Space, so icons come through an ephemeral one.
    // A kept cookie or cache tag would tell an icon's server that two visits are one person's, so the session keeps none.
    static func iconSession() -> URLSession {
        let conf = URLSessionConfiguration.ephemeral
        conf.httpCookieStorage = nil
        conf.httpShouldSetCookies = false
        conf.httpCookieAcceptPolicy = .never
        conf.urlCredentialStorage = nil
        conf.urlCache = nil
        conf.requestCachePolicy = .reloadIgnoringLocalCacheData
        conf.proxyConfigurations = proxies
        return URLSession(configuration: conf)
    }

    private func accept(_ client: NWConnection) {
        client.start(queue: queue)
        readHead(client, Data())
    }

    private func readHead(_ client: NWConnection, _ sofar: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { return client.cancel() }
            var head = sofar
            if let data { head.append(data) }
            guard let end = head.range(of: Data("\r\n\r\n".utf8)) else {
                if done || error != nil || head.count > 65_536 { return client.cancel() }
                return readHead(client, head)
            }
            let line = String(decoding: head[..<end.lowerBound], as: UTF8.self).split(separator: "\r\n").first ?? ""
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "CONNECT", let colon = words[1].lastIndex(of: ":"),
                  let port = NWEndpoint.Port(String(words[1][words[1].index(after: colon)...])) else {
                Log.line("host map: refused a request that isn't a CONNECT")
                return reply(client, "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n", close: true)
            }
            let host = String(words[1][..<colon])
            // lsof only samples and can miss a short connection, so each CONNECT logs its host and port for a test to read.
            Log.line("hostmap: \(host):\(port.rawValue)")
            let to = target(for: host) ?? host
            tunnel(client, to: .hostPort(host: NWEndpoint.Host(to), port: port), rest: head[end.upperBound...])
        }
    }

    private func reply(_ client: NWConnection, _ text: String, close: Bool) {
        client.send(content: Data(text.utf8), completion: .contentProcessed { _ in if close { client.cancel() } })
    }

    private func tunnel(_ client: NWConnection, to endpoint: NWEndpoint, rest: Data.SubSequence) {
        let upstream = NWConnection(to: endpoint, using: .tcp)
        upstream.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.reply(client, "HTTP/1.1 200 Connection Established\r\n\r\n", close: false)
                if !rest.isEmpty { upstream.send(content: Data(rest), completion: .idempotent) }
                self?.pump(client, into: upstream)
                self?.pump(upstream, into: client)
            case .failed, .waiting:
                upstream.cancel()
                self?.reply(client, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n", close: true)
            default: break
            }
        }
        upstream.start(queue: queue)
    }

    private func pump(_ from: NWConnection, into to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            if let data, !data.isEmpty { to.send(content: data, completion: .idempotent) }
            if done || error != nil {
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in to.cancel() })
                from.cancel()
                return
            }
            self?.pump(from, into: to)
        }
    }
}
