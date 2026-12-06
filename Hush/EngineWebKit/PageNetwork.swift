import Foundation
import HushCore
import WebKit

// WebKit has no network domain for hush-agent, so a driven page reports each load through WebKit's private resource load delegate.
@MainActor
final class PageNetwork: NSObject {
    private let send: ([String: JSON]) -> Void
    private let listening: () -> Bool
    // A redirect sends a new request for the same load, so each load answers under the id of its newest hop.
    private var hops: [UInt64: Int] = [:]

    init(send: @escaping ([String: JSON]) -> Void, listening: @escaping () -> Bool) {
        self.send = send
        self.listening = listening
    }

    private static let setter = NSSelectorFromString("_setResourceLoadDelegate:")

    // The delegate reads a private class by key, and a key it lacks would throw, so every one is asked for first.
    private static let available: Bool = {
        let info: AnyClass? = NSClassFromString("_WKResourceLoadInfo")
        let keys = ["resourceLoadID", "resourceType", "originalURL", "originalHTTPMethod", "parentFrame"]
        let present = WKWebView.instancesRespond(to: setter) && info.map { cls in keys.allSatisfy { cls.instancesRespond(to: NSSelectorFromString($0)) } } == true
        return WebKitSPI.check(present, "WKWebView's resource load delegate", "an agent hears no requests or responses")
    }()

    func watch(_ view: WKWebView) {
        guard Self.available else { return }
        view.perform(Self.setter, with: self)
    }

    // A load the view still had in flight never completes here, so its hop goes with the view.
    func unwatch(_ view: WKWebView) {
        hops = [:]
        guard Self.available else { return }
        view.perform(Self.setter, with: nil)
    }

    static func watched(_ view: WKWebView) -> Bool {
        let getter = NSSelectorFromString("_resourceLoadDelegate")
        guard available, view.responds(to: getter) else { return false }
        return view.perform(getter)?.takeUnretainedValue() != nil
    }

    @objc(webView:resourceLoad:didSendRequest:)
    func sent(_ webView: WKWebView, info: NSObject, request: NSURLRequest) {
        guard listening(), let load = Self.load(info) else { return }
        hops[load] = 0
        send(request: request, info: info, id: "\(load)", from: nil)
    }

    @objc(webView:resourceLoad:didPerformHTTPRedirection:newRequest:)
    func redirected(_ webView: WKWebView, info: NSObject, response: URLResponse, request: NSURLRequest) {
        guard listening(), let load = Self.load(info), let hop = hops[load] else { return }
        let from = Self.id(load, hop)
        send(response: response, id: from)
        hops[load] = hop + 1
        send(request: request, info: info, id: Self.id(load, hop + 1), from: from)
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func received(_ webView: WKWebView, info: NSObject, response: URLResponse) {
        guard listening(), let load = Self.load(info), let hop = hops[load] else { return }
        send(response: response, id: Self.id(load, hop))
    }

    // A load from the memory cache reports only its end, with no request and no response, so it goes out as a request that finished.
    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func completed(_ webView: WKWebView, info: NSObject, error: NSError?, response: URLResponse?) {
        guard let load = Self.load(info) else { return }
        let hop = hops.removeValue(forKey: load)
        guard listening() else { return }
        let id: String
        if let hop {
            id = Self.id(load, hop)
        } else {
            id = "\(load)"
            send(request: nil, info: info, id: id, from: nil)
        }
        if let error {
            send(["type": "requestfailed", "id": JSON(id), "error": JSON(error.localizedDescription)])
        } else {
            send(["type": "requestfinished", "id": JSON(id)])
        }
    }

    private func send(request: NSURLRequest?, info: NSObject, id: String, from: String?) {
        let url = request?.url ?? info.value(forKey: "originalURL") as? URL
        var event: [String: JSON] = [
            "type": "request", "id": JSON(id), "url": JSON(url?.absoluteString ?? ""),
            "method": JSON(request?.httpMethod ?? info.value(forKey: "originalHTTPMethod") as? String ?? "GET"),
            "resourceType": JSON(Self.kind((info.value(forKey: "resourceType") as? NSNumber)?.intValue ?? -1)),
            "main": JSON(info.value(forKey: "parentFrame") == nil),
            "headers": Self.headers(request?.allHTTPHeaderFields ?? [:]),
        ]
        if let from { event["from"] = JSON(from) }
        // A control line holds at most 1 MiB, so a big body stays behind and the agent hears it was cut.
        if let body = request?.httpBody {
            if body.count <= 65_536 { event["postData"] = JSON(String(decoding: body, as: UTF8.self)) } else { event["postDataCut"] = true }
        }
        send(event)
    }

    private func send(response: URLResponse, id: String) {
        let http = response as? HTTPURLResponse
        var fields: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] { fields["\(key)"] = "\(value)" }
        send(["type": "response", "id": JSON(id), "url": JSON(response.url?.absoluteString ?? ""), "status": JSON(http?.statusCode ?? 0),
              "headers": Self.headers(fields), "mime": JSON(response.mimeType)])
    }

    private static func load(_ info: NSObject) -> UInt64? {
        (info.value(forKey: "resourceLoadID") as? NSNumber)?.uint64Value
    }

    private static func id(_ load: UInt64, _ hop: Int) -> String {
        hop == 0 ? "\(load)" : "\(load).\(hop)"
    }

    private static func headers(_ fields: [String: String]) -> JSON {
        .object(Dictionary(fields.prefix(100).map { ($0.key.lowercased(), JSON(String($0.value.prefix(4000)))) }, uniquingKeysWith: { first, _ in first }))
    }

    // WebKit's private resource type order, which eight kinds' loads matched on WebKit 22625, under the names Playwright gives them.
    private static func kind(_ raw: Int) -> String {
        switch raw {
        case 0: "manifest"
        case 1, 9: "ping"
        case 2: "cspviolationreport"
        case 3: "document"
        case 4: "image"
        case 5: "fetch"
        case 6: "font"
        case 7: "media"
        case 10: "script"
        case 11: "stylesheet"
        case 12: "xhr"
        default: "other"
        }
    }
}
