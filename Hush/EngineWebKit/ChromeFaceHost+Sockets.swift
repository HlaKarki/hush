import HushCore
import WebKit

extension ChromeFaceHost {
    func relayID(_ face: Face, _ key: ObjectIdentifier, _ sid: Int) -> Int? {
        face.sockets.first { $0.value.port == key && $0.value.sid == sid }?.key
    }

    func open(_ face: Face, sid: Int, url: String, protocols: [String], on key: ObjectIdentifier) {
        let id = face.id
        let name = face.failRelay ? "missing.html" : "relay.html"
        if face.relay == nil, let config = face.context.webViewConfiguration, let page = URL(string: "\(ProfileExtensions.scheme)://\(id)/\(ChromeFace.folder)/\(name)") {
            face.failRelay = false
            let made = FaceRelay(configuration: config, url: page)
            made?.onNews = { [weak self] rid, news in self?.relayed(rid, news, of: id) }
            // A relay page that fails its load ends while the worker runs on, so each socket it held closes for the worker as a dropped one does.
            made?.onEnded = { [weak self, weak face, weak made] in
                guard let self, let face, face.relay === made else { return }
                face.relay = nil
                for rid in face.sockets.keys.sorted() {
                    self.relayed(rid, ["type": "error"], of: id)
                    self.relayed(rid, ["type": "close", "code": 1006, "reason": "", "wasClean": false], of: id)
                }
            }
            face.relay = made
        }
        nextSocket += 1
        let rid = nextSocket
        face.sockets[rid] = (key, sid)
        guard let relay = face.relay else { return relayed(rid, ["type": "close", "code": 1006, "reason": "", "wasClean": false], of: id) }
        relay.open(rid, url: url, protocols: protocols)
    }

    func relayed(_ rid: Int, _ news: [String: Any], of id: String) {
        guard let face = faces[id], let socket = face.sockets[rid] else { return }
        var told = news
        told["rid"] = nil
        told["ws"] = socket.sid
        face.ports[socket.port]?.port.sendMessage(told) { _ in }
        guard news["type"] as? String == "close" else { return }
        face.sockets[rid] = nil
        endRelayIfIdle(face)
        restSoon(face)
    }

    // A hidden page holds a web process's memory, so the relay goes once its last socket has.
    func endRelayIfIdle(_ face: Face) {
        guard face.relay != nil, face.sockets.isEmpty else { return }
        face.relay?.end()
        face.relay = nil
    }
}
