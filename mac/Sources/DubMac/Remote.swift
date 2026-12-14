import Foundation
#if canImport(Darwin)
import Darwin
#endif

// Chép từ TA-LiveSub Mac (Sources/LiveSubCore/Remote.swift, bản 3.0.0); chỉ thay RemoteJobs bằng việc "chat" / "speak"
// mà TA-LiveDub dùng. Sửa giao thức thì sửa cả hai bên.

/// Kết nối tới TA-LiveSub Server ("Máy ngoài"): máy khác trong mạng nhà chạy model dịch và giọng đọc.
///
/// Cùng giao thức với bản Windows (`talivesub/remote.py`), server không cần sửa gì:
/// một kết nối TCP luôn mở (cổng 8765), chia thành khung `[loại u8][mã việc u32][độ dài u32][dữ liệu]`
/// (số nguyên little-endian). App gửi việc dạng JSON; server trả chữ dịch dần, chữ dịch hoàn chỉnh,
/// rồi âm thanh từng đoạn (PCM int16 mono, cùng định dạng máy chủ giọng đọc của app).
public enum RemoteProto {
    public static let port: UInt16 = 8765
    public static let version = 1
    static let maxFrame = 64_000_000
    static let headerSize = 9

    // app → server
    static let hello: UInt8 = 1, job: UInt8 = 2, cancel: UInt8 = 3, ping: UInt8 = 4
    // server → app
    static let welcome: UInt8 = 20, pong: UInt8 = 21, textPartial: UInt8 = 22, textFinal: UInt8 = 23,
               skip: UInt8 = 24, audioStart: UInt8 = 25, audioChunk: UInt8 = 26, audioEnd: UInt8 = 27,
               error: UInt8 = 28, done: UInt8 = 29

    static func frame(_ kind: UInt8, job: UInt32, payload: Data = Data()) -> Data {
        var d = Data(capacity: headerSize + payload.count)
        d.append(kind)
        appendU32(&d, job)
        appendU32(&d, UInt32(payload.count))
        d.append(payload)
        return d
    }

    static func appendU32(_ d: inout Data, _ v: UInt32) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
    }

    static func u32(_ d: Data, _ at: Int) -> UInt32 {
        let i = d.startIndex + at
        return UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
    }

    static func json(_ obj: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    static func parse(_ d: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }
}

public struct RemoteError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Các hàm gọi lại cho một việc; chạy trên luồng đọc của kết nối (giao diện tự chuyển về main thread).
open class RemoteJobHandlers {
    public init() {}
    open func partial(_ text: String) {}
    open func final(_ result: String, info: [String: Any]) {}
    open func skip(_ reason: String) {}
    open func audioStart(_ sampleRate: Int) {}
    open func audio(_ pcm: Data) {}
    open func audioEnd(_ info: [String: Any]) {}
    open func error(_ message: String) {}
    open func done() {}
}

// MARK: - Socket TCP (POSIX, chặn; mỗi kết nối có một luồng đọc riêng)

final class TCPSocket {
    let fd: Int32
    private init(fd: Int32) { self.fd = fd }

    /// Nối tới host:port, chờ tối đa `timeout` giây.
    static func connect(host: String, port: UInt16, timeout: Double) throws -> TCPSocket {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else {
            throw RemoteError("Không tìm thấy máy \(host)")
        }
        defer { freeaddrinfo(res) }
        let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { throw RemoteError("Không tạo được kết nối") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))   // mất kết nối không làm sập app
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var err: Int32 = 0
        if Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) != 0 {
            if errno == EINPROGRESS {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let r = poll(&p, 1, Int32(max(1, timeout * 1000)))
                if r <= 0 {
                    err = ETIMEDOUT
                } else {
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                }
            } else {
                err = errno
            }
        }
        if err != 0 {
            Darwin.close(fd)
            let why = err == ETIMEDOUT ? "hết thời gian chờ" : String(cString: strerror(err))
            throw RemoteError("Không kết nối được \(host):\(port) (\(why))")
        }
        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
        return TCPSocket(fd: fd)
    }

    /// Thời gian chờ đọc (0 = chờ mãi).
    func setReadTimeout(_ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    func sendAll(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = Darwin.send(fd, p, left, 0)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                p += n
                left -= n
            }
            return true
        }
    }

    /// Đọc đúng n byte; nil nếu mất kết nối hoặc hết thời gian chờ.
    func recvExact(_ n: Int) -> Data? {
        var buf = Data(count: n)
        var got = 0
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            while got < n {
                let r = Darwin.recv(fd, base + got, min(n - got, 1 << 20), 0)
                if r < 0 && errno == EINTR { continue }
                if r <= 0 { return false }
                got += r
            }
            return true
        }
        return ok ? buf : nil
    }

    /// Đánh thức luồng đang chờ đọc (recv trả 0). Đóng hẳn fd thì gọi `close()`.
    func shutdown() { _ = Darwin.shutdown(fd, SHUT_RDWR) }
    func close() { Darwin.close(fd) }

    func readFrame() -> (kind: UInt8, job: UInt32, payload: Data)? {
        guard let h = recvExact(RemoteProto.headerSize) else { return nil }
        let kind = h[h.startIndex]
        let job = RemoteProto.u32(h, 1)
        let n = Int(RemoteProto.u32(h, 5))
        guard n <= RemoteProto.maxFrame else { return nil }
        if n == 0 { return (kind, job, Data()) }
        guard let p = recvExact(n) else { return nil }
        return (kind, job, p)
    }
}

// MARK: - Kết nối tới server

public final class RemoteClient {
    public let host: String
    public let port: UInt16
    public let app: String
    public let version: String
    public private(set) var welcome: [String: Any] = [:]
    /// Gọi (từ luồng đọc) khi mất kết nối mà không phải do `close()`.
    public var onDisconnect: ((String) -> Void)?

    private var sock: TCPSocket?
    private let lock = NSLock()          // sock, jobs, next, closed
    private let sendLock = NSLock()
    private var jobs: [UInt32: RemoteJobHandlers] = [:]
    private var next: UInt32 = 1
    private var closed = false
    private let pongCond = NSCondition()
    private var pongs = 0

    public init(host: String, port: UInt16 = RemoteProto.port, app: String = "TA-LiveDub", version: String = "") {
        self.host = host
        self.port = port
        self.app = app
        self.version = version
    }

    public var connected: Bool {
        lock.lock(); defer { lock.unlock() }
        return sock != nil
    }

    /// Nối và chào hỏi (chặn luồng gọi). Trả thông tin server (`welcome`).
    @discardableResult
    public func connect(timeout: Double = 4) throws -> [String: Any] {
        let s = try TCPSocket.connect(host: host, port: port, timeout: timeout)
        let hello = RemoteProto.json(["app": app, "version": version, "protocol": RemoteProto.version])
        s.setReadTimeout(max(1, timeout))
        guard s.sendAll(RemoteProto.frame(RemoteProto.hello, job: 0, payload: hello)),
              let f = s.readFrame() else {
            s.close()
            throw RemoteError("Máy \(host) không trả lời đúng")
        }
        guard f.kind == RemoteProto.welcome else {
            s.close()
            throw RemoteError("Máy \(host) không phải TA-LiveSub Server")
        }
        s.setReadTimeout(0)
        let w = RemoteProto.parse(f.payload)
        lock.lock()
        welcome = w
        sock = s
        closed = false
        lock.unlock()
        let t = Thread { [weak self] in self?.reader(s) ?? s.close() }
        t.name = "livesub.remote"
        t.qualityOfService = .userInitiated
        t.start()
        return w
    }

    /// Gửi một việc, trả mã việc. Lỗi → RemoteError.
    @discardableResult
    public func submit(_ job: [String: Any], handlers: RemoteJobHandlers) throws -> UInt32 {
        lock.lock()
        guard let s = sock else { lock.unlock(); throw RemoteError("Chưa kết nối máy ngoài") }
        let jid = next
        next &+= 1
        if next == 0 { next = 1 }
        jobs[jid] = handlers
        lock.unlock()
        if !send(s, RemoteProto.frame(RemoteProto.job, job: jid, payload: RemoteProto.json(job))) {
            lock.lock(); jobs[jid] = nil; lock.unlock()
            throw RemoteError("Mất kết nối máy ngoài")
        }
        return jid
    }

    public func cancel(_ jid: UInt32) {
        lock.lock(); let s = sock; lock.unlock()
        if let s { _ = send(s, RemoteProto.frame(RemoteProto.cancel, job: jid)) }
    }

    /// Thời gian đi-về (ms), nil nếu không trả lời.
    public func ping(timeout: Double = 2) -> Double? {
        lock.lock(); let s = sock; lock.unlock()
        guard let s else { return nil }
        pongCond.lock()
        let before = pongs
        pongCond.unlock()
        let t0 = CFAbsoluteTimeGetCurrent()
        guard send(s, RemoteProto.frame(RemoteProto.ping, job: 0)) else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        pongCond.lock()
        defer { pongCond.unlock() }
        while pongs == before {
            if !pongCond.wait(until: deadline) { return nil }
        }
        return (CFAbsoluteTimeGetCurrent() - t0) * 1000
    }

    public func close() {
        lock.lock()
        closed = true
        let s = sock
        sock = nil
        lock.unlock()
        s?.shutdown()   // luồng đọc thoát và tự đóng fd
    }

    private func send(_ s: TCPSocket, _ data: Data) -> Bool {
        sendLock.lock(); defer { sendLock.unlock() }
        return s.sendAll(data)
    }

    private func reader(_ s: TCPSocket) {
        while let f = s.readFrame() {
            if f.kind == RemoteProto.pong {
                pongCond.lock(); pongs += 1; pongCond.broadcast(); pongCond.unlock()
                continue
            }
            lock.lock()
            let h = jobs[f.job]
            if f.kind == RemoteProto.done { jobs[f.job] = nil }
            lock.unlock()
            if let h { Self.dispatch(h, f.kind, f.payload) }
        }
        s.close()
        lock.lock()
        let wasClosed = closed
        if sock === s { sock = nil }
        let pending = Array(jobs.values)
        jobs.removeAll()
        lock.unlock()
        for h in pending {
            h.error("Mất kết nối máy ngoài")
            h.done()
        }
        if !wasClosed { onDisconnect?("mất kết nối") }
    }

    private static func dispatch(_ h: RemoteJobHandlers, _ kind: UInt8, _ p: Data) {
        switch kind {
        case RemoteProto.textPartial: h.partial(String(decoding: p, as: UTF8.self))
        case RemoteProto.textFinal:
            let info = RemoteProto.parse(p)
            h.final(info["result"] as? String ?? "", info: info)
        case RemoteProto.skip: h.skip(RemoteProto.parse(p)["reason"] as? String ?? "")
        case RemoteProto.audioStart: if p.count >= 4 { h.audioStart(Int(RemoteProto.u32(p, 0))) }
        case RemoteProto.audioChunk: h.audio(p)
        case RemoteProto.audioEnd: h.audioEnd(p.isEmpty ? [:] : RemoteProto.parse(p))
        case RemoteProto.error: h.error(String(decoding: p, as: UTF8.self))
        case RemoteProto.done: h.done()
        default: break
        }
    }

    deinit { close() }
}

// MARK: - Việc gửi server, dò máy trong mạng nhà

public enum RemoteJobs {
    /// Việc "chat" (server 1.2+): BatchTranslator tự soạn lời dặn (lô câu, giới hạn số chữ cho vừa khe lồng tiếng),
    /// server chỉ chạy model dịch đang dùng và trả nguyên chữ model viết.
    public static func chat(system: String, user: String, maxTokens: Int, maxSeconds: Double) -> [String: Any] {
        ["kind": "chat", "system": system, "user": user, "max_tokens": maxTokens, "max_seconds": maxSeconds]
    }

    /// Việc "chỉ đọc". LiveDub tự lọc từ và tự co giãn tốc độ → filter null, speed 1.
    public static func speak(text: String, engine: String = "vieneu", voice: String? = nil) -> [String: Any] {
        ["kind": "speak", "text": text, "filter": NSNull(), "engine": engine,
         "voice": voice.map { $0 as Any } ?? NSNull(), "speed": 1.0]
    }
}

public enum RemoteDiscovery {
    /// Hỏi nhanh một máy có phải TA-LiveSub Server không.
    public static func probe(_ host: String, port: UInt16 = RemoteProto.port, timeout: Double = 0.6) -> [String: Any]? {
        let c = RemoteClient(host: host, port: port, app: "probe")
        defer { c.close() }
        return try? c.connect(timeout: timeout)
    }

    /// Dò TA-LiveSub Server trong mạng nhà (cùng dải /24 với máy này). Chặn vài giây: gọi từ luồng nền.
    public static func scan(port: UInt16 = RemoteProto.port) -> [(ip: String, info: [String: Any])] {
        var ips = ["127.0.0.1"]
        for own in localIPv4() {
            let prefix = own.split(separator: ".").dropLast().joined(separator: ".")
            for i in 1...254 { let ip = "\(prefix).\(i)"; if !ips.contains(ip) { ips.append(ip) } }
        }
        var found: [Int: [String: Any]] = [:]
        let lock = NSLock()
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 64
        for (i, ip) in ips.enumerated() {
            q.addOperation {
                if let w = probe(ip, port: port) { lock.lock(); found[i] = w; lock.unlock() }
            }
        }
        q.waitUntilAllOperationsAreFinished()
        return found.keys.sorted().map { (ips[$0], found[$0]!) }
    }

    /// Địa chỉ IPv4 mạng nhà của máy này (bỏ loopback, link-local).
    public static func localIPv4() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return out }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (cur.pointee.ifa_flags & UInt32(IFF_UP)) != 0,
                  (cur.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254."), !out.contains(ip) { out.append(ip) }
            }
        }
        return out
    }
}
