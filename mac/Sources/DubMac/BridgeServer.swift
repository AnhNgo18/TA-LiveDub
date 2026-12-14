#if canImport(DubCore)
import DubCore
#endif
import AppKit
import CryptoKit
import Foundation
import Network

/// Máy chủ HTTP + WebSocket nhỏ ở 127.0.0.1:38600 cho extension Chrome (mục 6.3).
/// - Ghép đôi: `POST /v1/pair {extId}` → app hỏi người dùng → trả `token`.
/// - Mọi yêu cầu khác cần header `X-Dub-Token` (WebSocket: `?token=`) và `Origin: chrome-extension://<id đã ghép>`.
final class BridgeServer: ObservableObject {
    static let port: UInt16 = 38600

    struct VideoPayload {
        var videoId: String
        var url: String
        var title: String
        var durationSec: Double
        var lang: String
        var kind: String          // "manual" | "asr"
        var cues: [CaptionParser.Fragment]
    }

    struct StatePayload {
        var videoId: String
        var time: Double
        var playing: Bool
        var rate: Double
        var volume: Double
    }

    @Published private(set) var isRunning = false
    @Published private(set) var lastError: String?
    @Published private(set) var pairedExtId: String?
    @Published private(set) var socketCount = 0
    /// Lần cuối nhận trạng thái video (để biết extension còn sống).
    /// Không @Published: đổi 4 lần/giây, giao diện không cần vẽ lại theo.
    private(set) var lastStateAt: Date?
    /// Trạng thái video mới nhất (có thể tới trước cả /v1/video).
    private(set) var lastState: StatePayload?

    // Gọi trên main.
    var onVideo: (VideoPayload) -> Void = { _ in }
    var onState: (StatePayload) -> Void = { _ in }
    var onGone: (String) -> Void = { _ in }
    var onSettings: ([String: Any]) -> Void = { _ in }
    /// Thông tin trả cho `GET /v1/hello` và `/v1/debug`.
    var helloInfo: () -> [String: Any] = { [:] }
    var debugInfo: () -> [String: Any] = { [:] }

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "livedub.bridge")
    private var sockets: [ObjectIdentifier: WebSocketConn] = [:]   // chỉ dùng trên `queue`
    private let d = UserDefaults.standard
    private var token: String? { d.string(forKey: "bridgeToken") }
    private var pairing = false

    init() {
        pairedExtId = d.string(forKey: "bridgeExtId")
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            l.stateUpdateHandler = { [weak self] st in
                DispatchQueue.main.async {
                    switch st {
                    case .ready: self?.isRunning = true; self?.lastError = nil
                    case .failed(let e):
                        self?.isRunning = false
                        self?.lastError = "Không mở được cổng \(Self.port): \(e.localizedDescription)"
                        self?.listener = nil
                    case .cancelled: self?.isRunning = false
                    default: break
                    }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            lastError = "Không mở được cổng \(Self.port): \(error.localizedDescription)"
        }
    }

    func unpair() {
        d.removeObject(forKey: "bridgeToken")
        d.removeObject(forKey: "bridgeExtId")
        pairedExtId = nil
        queue.async {
            for s in self.sockets.values { s.close() }
            self.sockets.removeAll()
            DispatchQueue.main.async { self.socketCount = 0 }
        }
    }

    /// Gửi lệnh cho extension qua WebSocket: duck, unduck, pause, play, seek, status.
    func send(_ type: String, _ fields: [String: Any] = [:]) {
        var obj = fields
        obj["type"] = type
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        queue.async { for s in self.sockets.values { s.sendText(text) } }
    }

    // MARK: - Kết nối

    private func accept(_ conn: NWConnection) {
        // Chỉ nhận kết nối từ chính máy này.
        if case let .hostPort(host, _) = conn.endpoint, "\(host)" != "127.0.0.1", "\(host)" != "::1" {
            conn.cancel(); return
        }
        conn.start(queue: queue)
        readRequest(conn, buffer: Data())
    }

    private func readRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 64 << 20 { conn.cancel(); return }   // tối đa 64 MB
            if let req = HTTPRequest.parse(buf) {
                self.handle(req, conn)
            } else if done || err != nil {
                conn.cancel()
            } else {
                self.readRequest(conn, buffer: buf)
            }
        }
    }

    private func respond(_ conn: NWConnection, _ status: Int, _ json: [String: Any], origin: String?, close: Bool = true) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
        if let origin, origin.hasPrefix("chrome-extension://") {
            head += "Access-Control-Allow-Origin: \(origin)\r\n"
            head += "Access-Control-Allow-Headers: Content-Type, X-Dub-Token\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        }
        head += "Connection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Origin phải là extension đã ghép. Chrome không gửi Origin cho yêu cầu GET từ service worker của extension
    /// → cho qua khi không có Origin (vẫn bắt buộc đúng token). Trang web lạ luôn có Origin khác nên vẫn bị chặn.
    private func originOK(_ req: HTTPRequest) -> Bool {
        guard let id = pairedExtId else { return false }
        guard let o = req.headers["origin"] else { return req.method == "GET" }
        return o == "chrome-extension://\(id)"
    }

    private func authorized(_ req: HTTPRequest) -> Bool {
        guard originOK(req), let t = token else { return false }
        return req.headers["x-dub-token"] == t || req.query["token"] == t
    }

    private func handle(_ req: HTTPRequest, _ conn: NWConnection) {
        let origin = req.headers["origin"]
        // Chỉ extension Chrome mới được nói chuyện (trang web thường bị chặn).
        if let o = origin, !o.hasPrefix("chrome-extension://") {
            respond(conn, 403, ["error": "Chỉ extension TA-LiveDub được kết nối"], origin: nil); return
        }
        if origin == nil, req.method != "GET" {
            respond(conn, 403, ["error": "Chỉ extension TA-LiveDub được kết nối"], origin: nil); return
        }
        let o = origin ?? ""
        if req.method == "OPTIONS" { respond(conn, 204, [:], origin: o); return }

        switch (req.method, req.path) {
        case ("GET", "/v1/hello"):
            DispatchQueue.main.async {
                var info = self.helloInfo()
                info["app"] = "TA-LiveDub"
                info["paired"] = self.originOK(req) && self.token != nil && req.headers["x-dub-token"] == self.token
                self.queue.async { self.respond(conn, 200, info, origin: o) }
            }
        case ("POST", "/v1/pair"):
            pair(req, conn, origin: o)
        case ("GET", "/v1/ws"):
            guard authorized(req), let key = req.headers["sec-websocket-key"] else {
                respond(conn, 401, ["error": "Chưa ghép đôi"], origin: o); return
            }
            upgrade(conn, key: key)
        default:
            guard authorized(req) else { respond(conn, 401, ["error": "Chưa ghép đôi"], origin: o); return }
            let json = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
            switch (req.method, req.path) {
            case ("POST", "/v1/video"):
                guard let v = Self.video(json) else { respond(conn, 400, ["error": "Thiếu videoId"], origin: o); return }
                DispatchQueue.main.async { self.onVideo(v) }
                respond(conn, 200, ["ok": true, "cues": v.cues.count], origin: o)
            case ("POST", "/v1/state"):
                if let s = Self.state(json) { DispatchQueue.main.async { self.gotState(s) } }
                respond(conn, 200, ["ok": true], origin: o)
            case ("POST", "/v1/gone"):
                let id = json["videoId"] as? String ?? ""
                DispatchQueue.main.async { self.onGone(id) }
                respond(conn, 200, ["ok": true], origin: o)
            case ("POST", "/v1/settings"):
                DispatchQueue.main.async { self.onSettings(json) }
                respond(conn, 200, ["ok": true], origin: o)
            case ("GET", "/v1/debug"):
                DispatchQueue.main.async {
                    let info = self.debugInfo()
                    self.queue.async { self.respond(conn, 200, info, origin: o) }
                }
            default:
                respond(conn, 404, ["error": "Không có \(req.path)"], origin: o)
            }
        }
    }

    private func gotState(_ s: StatePayload) {
        lastStateAt = Date()
        lastState = s
        onState(s)
    }

    // MARK: - Ghép đôi

    private func pair(_ req: HTTPRequest, _ conn: NWConnection, origin: String) {
        let json = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
        guard let ext = json["extId"] as? String, !ext.isEmpty, origin == "chrome-extension://\(ext)" else {
            respond(conn, 400, ["error": "extId không khớp Origin"], origin: origin); return
        }
        // Đã ghép đúng extension này: trả lại token cũ (ví dụ extension bị xoá dữ liệu).
        if ext == pairedExtId, let t = token, req.headers["x-dub-token"] == t {
            respond(conn, 200, ["token": t], origin: origin); return
        }
        DispatchQueue.main.async {
            guard !self.pairing else {
                self.queue.async { self.respond(conn, 409, ["error": "Đang chờ người dùng trả lời"], origin: origin) }
                return
            }
            self.pairing = true
            let ok = self.askUser(ext)
            self.pairing = false
            guard ok else {
                self.queue.async { self.respond(conn, 403, ["error": "Người dùng không cho phép"], origin: origin) }
                return
            }
            let t = Self.newToken()
            self.d.set(t, forKey: "bridgeToken")
            self.d.set(ext, forKey: "bridgeExtId")
            self.pairedExtId = ext
            self.queue.async {
                // Extension cũ (nếu có) mất quyền.
                for s in self.sockets.values { s.close() }
                self.sockets.removeAll()
                self.respond(conn, 200, ["token": t], origin: origin)
            }
        }
    }

    private func askUser(_ ext: String) -> Bool {
        // Chỉ để kiểm thử tự động: LIVEDUB_AUTOPAIR=1 tự đồng ý.
        if ProcessInfo.processInfo.environment["LIVEDUB_AUTOPAIR"] == "1" { return true }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Cho phép extension kết nối?"
        a.informativeText = "Extension Chrome \"TA-LiveDub Companion\" (mã \(ext)) muốn gửi phụ đề video sang app để lồng tiếng.\n\nChỉ đồng ý nếu bạn vừa bấm \"Ghép đôi\" trong extension."
        a.addButton(withTitle: "Cho phép")
        a.addButton(withTitle: "Không")
        return a.runModal() == .alertFirstButtonReturn
    }

    static func newToken() -> String {
        var b = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - WebSocket

    private func upgrade(_ conn: NWConnection, key: String) {
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        let ws = WebSocketConn(conn)
        let id = ObjectIdentifier(ws)
        sockets[id] = ws
        DispatchQueue.main.async { self.socketCount = self.sockets.count }
        ws.onText = { [weak self] text in
            guard let self, let data = text.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            switch json["type"] as? String {
            case "state": if let s = Self.state(json) { DispatchQueue.main.async { self.gotState(s) } }
            case "gone": DispatchQueue.main.async { self.onGone(json["videoId"] as? String ?? "") }
            default: break
            }
        }
        ws.onClose = { [weak self] in
            guard let self else { return }
            self.sockets.removeValue(forKey: id)
            let n = self.sockets.count
            DispatchQueue.main.async { self.socketCount = n }
        }
        ws.start()
    }

    // MARK: - Đọc JSON

    static func num(_ v: Any?) -> Double? { CaptionParser.num(v) }

    static func video(_ j: [String: Any]) -> VideoPayload? {
        guard let id = j["videoId"] as? String, !id.isEmpty else { return nil }
        let cues = (j["cues"] as? [[String: Any]] ?? []).compactMap { c -> CaptionParser.Fragment? in
            guard let s = num(c["start"]), let e = num(c["end"]), let raw = c["text"] as? String else { return nil }
            // Làm sạch như phụ đề dán tay (bỏ ">>" đổi người nói, thẻ, entity); dòng chỉ có ký hiệu thì bỏ.
            let t = CaptionParser.clean(raw)
            guard !t.isEmpty else { return nil }
            return CaptionParser.Fragment(start: s, end: max(e, s + 0.05), text: t)
        }
        return VideoPayload(videoId: id, url: j["url"] as? String ?? "", title: j["title"] as? String ?? id,
                            durationSec: num(j["durationSec"]) ?? 0, lang: j["lang"] as? String ?? "",
                            kind: j["kind"] as? String ?? "manual", cues: cues)
    }

    static func state(_ j: [String: Any]) -> StatePayload? {
        guard let id = j["videoId"] as? String, let t = num(j["time"]) else { return nil }
        return StatePayload(videoId: id, time: t, playing: j["playing"] as? Bool ?? false,
                            rate: num(j["rate"]) ?? 1, volume: num(j["volume"]) ?? 1)
    }
}

// MARK: - HTTP tối giản

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]   // khoá chữ thường
    var body: Data

    /// Trả nil nếu chưa nhận đủ (header + Content-Length).
    static func parse(_ data: Data) -> HTTPRequest? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        let body = data[bodyStart..<(bodyStart + length)]
        let target = String(first[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for q in comps?.queryItems ?? [] { query[q.name] = q.value ?? "" }
        return HTTPRequest(method: String(first[0]), path: comps?.path ?? target, query: query,
                           headers: headers, body: Data(body))
    }

    static func reason(_ s: Int) -> String {
        [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
         404: "Not Found", 409: "Conflict"][s] ?? "OK"
    }
}

/// Một kết nối WebSocket phía máy chủ (RFC 6455): nhận khung có mặt nạ, gửi khung chữ không mặt nạ.
final class WebSocketConn {
    let conn: NWConnection
    var onText: (String) -> Void = { _ in }
    var onClose: () -> Void = {}
    private var buffer = Data()
    private var closed = false
    private var fragments = Data()

    init(_ conn: NWConnection) { self.conn = conn }

    func start() { receive() }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            guard let self else { return }
            if let data { self.buffer.append(data); self.parse() }
            if done || err != nil { self.close() } else if !self.closed { self.receive() }
        }
    }

    private func parse() {
        while true {
            let b = [UInt8](buffer.prefix(14))
            guard b.count >= 2 else { return }
            let fin = b[0] & 0x80 != 0
            let op = b[0] & 0x0F
            let masked = b[1] & 0x80 != 0
            var len = Int(b[1] & 0x7F)
            var off = 2
            if len == 126 { guard b.count >= 4 else { return }; len = Int(b[2]) << 8 | Int(b[3]); off = 4 }
            else if len == 127 {
                guard b.count >= 10 else { return }
                len = (2..<10).reduce(0) { $0 << 8 | Int(b[$1]) }
                off = 10
            }
            let maskLen = masked ? 4 : 0
            guard buffer.count >= off + maskLen + len else { return }
            let start = buffer.startIndex
            let mask = masked ? [UInt8](buffer[(start + off)..<(start + off + 4)]) : []
            var payload = [UInt8](buffer[(start + off + maskLen)..<(start + off + maskLen + len)])
            if masked { for i in payload.indices { payload[i] ^= mask[i % 4] } }
            buffer.removeFirst(off + maskLen + len)
            switch op {
            case 0x0, 0x1:
                fragments.append(contentsOf: payload)
                if fin {
                    if let s = String(data: fragments, encoding: .utf8) { onText(s) }
                    fragments.removeAll()
                }
            case 0x8: close(); return
            case 0x9: sendFrame(op: 0xA, payload: Data(payload))
            default: break
            }
        }
    }

    func sendText(_ s: String) { sendFrame(op: 0x1, payload: Data(s.utf8)) }

    private func sendFrame(op: UInt8, payload: Data) {
        guard !closed else { return }
        var f = Data([0x80 | op])
        if payload.count < 126 { f.append(UInt8(payload.count)) }
        else if payload.count < 65536 { f.append(126); f.append(UInt8(payload.count >> 8)); f.append(UInt8(payload.count & 0xFF)) }
        else { f.append(127); for i in (0..<8).reversed() { f.append(UInt8((payload.count >> (8 * i)) & 0xFF)) } }
        f.append(payload)
        conn.send(content: f, completion: .contentProcessed { _ in })
    }

    func close() {
        guard !closed else { return }
        closed = true
        conn.send(content: Data([0x88, 0x00]), completion: .contentProcessed { [conn] _ in conn.cancel() })
        onClose()
    }
}
