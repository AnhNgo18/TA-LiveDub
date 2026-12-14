#if canImport(DubCore)
import DubCore
#endif
import Foundation

/// Chế độ "Máy ngoài" (bản 3.0, port từ `talivedub/remote_dub.py` của bản Windows 3.0):
/// dịch và tạo giọng trên TA-LiveSub Server (bản 1.2 trở lên) ở máy khác trong mạng nhà. Không cần server riêng.
/// - `RemoteSession`: một kết nối luôn mở; mất kết nối thì tự nối lại mỗi 3 giây; đo phản hồi; hỏi lại thông tin
///   server mỗi 10 giây. Chép nguyên từ TA-LiveSub Mac (Sources/LiveSubCore/RemoteSession.swift).
/// - `RemoteTranslator`: thay bộ dịch. BatchTranslator vẫn tự soạn lời dặn (lô câu, giới hạn số chữ cho vừa khe,
///   promptVersion giữ nguyên) → gửi nguyên văn cho server chạy model dịch của nó (việc "chat").
/// - `RemoteSynth`: thay bộ giọng. Server tạo giọng Piper / VieNeu, gửi PCM về; app ghép thành VoiceClip rồi tự co
///   giãn, hạ tiếng video và phát đúng lúc như giọng trên máy. Làm nhiều câu cùng lúc bằng số luồng giọng server có.
public final class RemoteSession {
    public enum State: Equatable { case off, connecting, connected, disconnected }

    public static let reconnectSeconds: Double = 3
    public static let infoEverySeconds: Double = 10

    public let app: String
    public let version: String
    /// Gọi từ luồng nền mỗi khi trạng thái / thông tin server đổi.
    public var onState: ((State) -> Void)?

    private let lock = NSLock()
    private let connecting = NSLock()   // luồng tự nối lại và nút Bắt đầu không mở hai kết nối cùng lúc
    private var _host = ""
    private var want = false
    private var client: RemoteClient?
    private var _welcome: [String: Any] = [:]
    private var _pingMs: Double?
    private var _lastError = ""
    private var _state: State = .off
    private let wake = NSCondition()
    private var woken = false

    public init(app: String, version: String) {
        self.app = app
        self.version = version
        let t = Thread { [weak self] in self?.loop() }
        t.name = "livedub.remote.session"
        t.start()
    }

    public var host: String { lock.lock(); defer { lock.unlock() }; return _host }
    public var welcome: [String: Any] { lock.lock(); defer { lock.unlock() }; return _welcome }
    public var pingMs: Double? { lock.lock(); defer { lock.unlock() }; return _pingMs }
    public var lastError: String { lock.lock(); defer { lock.unlock() }; return _lastError }
    public var state: State { lock.lock(); defer { lock.unlock() }; return _state }
    public var connected: Bool { lock.lock(); defer { lock.unlock() }; return client?.connected ?? false }

    // Thông tin server (từ welcome)
    public var serverVersion: String { welcome["version"] as? String ?? "" }
    public var serverHostName: String { welcome["host"] as? String ?? "" }
    public var features: [String] { welcome["features"] as? [String] ?? [] }
    public var translatorName: String { (welcome["translator"] as? [String: Any])?["name"] as? String ?? "" }
    public var translatorInfo: [String: Any] { welcome["translator"] as? [String: Any] ?? [:] }
    public var ocrInfo: [String: Any] { welcome["ocr"] as? [String: Any] ?? [:] }
    public func engineInfo(_ kind: String) -> [String: Any] {
        (welcome["engines"] as? [String: Any])?[kind] as? [String: Any] ?? [:]
    }
    /// Giọng server có cho loại giọng này: (id, tên, mô tả, nam?).
    public func voices(_ kind: String) -> [(id: String, name: String, detail: String, male: Bool)] {
        let e = engineInfo(kind)
        guard e["available"] as? Bool ?? true else { return [] }
        return (e["voices"] as? [[String: Any]] ?? []).compactMap { v in
            guard let id = v["id"] as? String else { return nil }
            return (id, v["name"] as? String ?? id, v["detail"] as? String ?? "", v["male"] as? Bool ?? false)
        }
    }

    /// Bật chế độ máy ngoài với địa chỉ `host` (nil / "" = tắt, ngắt kết nối).
    public func use(_ host: String?) {
        let h = (host ?? "").trimmingCharacters(in: .whitespaces)
        lock.lock()
        let changed = h != _host
        _host = h
        want = !h.isEmpty
        var dropped: RemoteClient?
        if changed || h.isEmpty { dropped = client; client = nil }
        if h.isEmpty { _state = .off }
        lock.unlock()
        dropped?.close()
        if h.isEmpty { onState?(.off) }
        poke()
    }

    /// Nối ngay (chặn luồng gọi). Lỗi → RemoteError có lời giải thích.
    @discardableResult
    public func connectNow(timeout: Double = 4) throws -> [String: Any] {
        connecting.lock(); defer { connecting.unlock() }
        lock.lock()
        if let c = client, c.connected { let w = _welcome; lock.unlock(); return w }
        let host = _host
        lock.unlock()
        guard !host.isEmpty else { throw RemoteError("Chưa nhập địa chỉ máy ngoài") }
        setState(.connecting)
        let c = RemoteClient(host: host, app: app, version: version)
        let w: [String: Any]
        do {
            w = try c.connect(timeout: timeout)
        } catch {
            lock.lock(); _lastError = error.localizedDescription; lock.unlock()
            setState(.disconnected)
            throw error
        }
        c.onDisconnect = { [weak self, weak c] _ in if let c { self?.lost(c) } }
        lock.lock()
        guard _host == host else {   // người dùng vừa đổi địa chỉ trong lúc đang nối
            lock.unlock()
            c.close()
            throw RemoteError("Đã đổi địa chỉ máy ngoài")
        }
        let old = client
        client = c
        _welcome = w
        _lastError = ""
        lock.unlock()
        old?.close()
        let ms = c.ping()
        lock.lock(); _pingMs = ms; lock.unlock()
        setState(.connected)
        return w
    }

    /// Chờ tới khi có kết nối (tối đa `timeout` giây). Trả true nếu đã kết nối.
    public func waitConnected(_ timeout: Double) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if connected { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return connected
    }

    @discardableResult
    public func submit(_ job: [String: Any], handlers: RemoteJobHandlers) throws -> UInt32 {
        lock.lock(); let c = client; lock.unlock()
        guard let c else { throw RemoteError("Chưa kết nối máy ngoài") }
        return try c.submit(job, handlers: handlers)
    }

    public func cancel(_ jid: UInt32) {
        lock.lock(); let c = client; lock.unlock()
        c?.cancel(jid)
    }

    public func close() { use(nil) }

    private func setState(_ s: State) {
        lock.lock(); _state = s; lock.unlock()
        onState?(s)
    }

    private func lost(_ c: RemoteClient) {
        lock.lock()
        guard client === c else { lock.unlock(); return }
        client = nil
        _lastError = "Mất kết nối máy ngoài"
        lock.unlock()
        setState(.disconnected)
        poke()
    }

    private func poke() {
        wake.lock(); woken = true; wake.signal(); wake.unlock()
    }

    private func loop() {
        var lastInfo = CFAbsoluteTimeGetCurrent()
        while true {
            wake.lock()
            if !woken { _ = wake.wait(until: Date().addingTimeInterval(Self.reconnectSeconds)) }
            woken = false
            wake.unlock()
            lock.lock()
            let wanted = want, c = client, host = _host
            lock.unlock()
            guard wanted else { continue }
            guard let c, c.connected else {
                if (try? connectNow(timeout: 3)) != nil { lastInfo = CFAbsoluteTimeGetCurrent() }
                continue
            }
            guard let ms = c.ping(timeout: 3) else {
                c.close()   // không trả lời ping → coi như mất, vòng sau nối lại
                lost(c)
                continue
            }
            lock.lock(); _pingMs = ms; lock.unlock()
            if CFAbsoluteTimeGetCurrent() - lastInfo >= Self.infoEverySeconds {
                lastInfo = CFAbsoluteTimeGetCurrent()
                // Thông tin mới nhất (bộ dịch vừa đổi, giọng vừa cài…)
                if let info = RemoteDiscovery.probe(host, timeout: 2) {
                    lock.lock(); _welcome = info; lock.unlock()
                }
            }
            setState(.connected)
        }
    }
}

extension RemoteSession {
    /// Server có việc "chat" (bản 1.2 trở lên) thì mới dịch được cho LiveDub.
    var supportsChat: Bool { features.contains("chat") }

    /// Khoá cache bản dịch theo model server đang dùng. Server dùng đúng file Gemma 3 4B như app → dùng chung cache
    /// với chế độ Máy này (cùng model, cùng lời dặn → cùng bản dịch).
    var cacheKey: String {
        let t = translatorInfo
        let model = (t["model"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if !model.isEmpty, let m = LocalModel.allCases.first(where: {
            ($0.file as NSString).deletingPathExtension.lowercased() == model.lowercased() }) {
            return m.cacheKey
        }
        let raw = (model.isEmpty ? (t["kind"] as? String ?? "server") : model).lowercased()
        let slug = raw.replacingOccurrences(of: "[^a-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "srv-" + (slug.isEmpty ? "server" : slug)
    }

    /// Đổi khi những thứ ảnh hưởng tới dịch / giọng đổi (để controller chỉ áp dụng lại lúc cần).
    var signature: String {
        let engines = ["piper", "vieneu"].map { k -> String in
            let e = engineInfo(k)
            return "\(k):\(e["available"] as? Bool ?? false):\(e["workers"] as? Int ?? 0):\(voices(k).map(\.id))"
        }
        return "\(connected)|\(connected ? cacheKey : "")|\(supportsChat)|\(engines)"
    }
}

// MARK: - Dịch

/// Bộ dịch chạy trên máy ngoài. `complete` gửi nguyên lời dặn (việc "chat"); `translate` (một câu) dựng lời dặn như
/// các bộ dịch khác rồi đi qua `complete`.
final class RemoteTranslator: Translator {
    static let waitLinkSeconds: Double = 15    // đang dịch mà mất kết nối: chờ nối lại chừng này rồi mới báo lỗi lô
    static let chatExtraSeconds: Double = 45   // chờ thêm ngoài maxSeconds: hàng đợi server, lần đầu server nạp model

    let session: RemoteSession
    init(session: RemoteSession) { self.session = session }

    private final class Reply: RemoteJobHandlers {
        let finished = DispatchSemaphore(value: 0)
        var text = ""
        var failure = ""
        override func final(_ text: String, info: [String: Any]) { self.text = text }
        override func error(_ message: String) { failure = message }
        override func done() { finished.signal() }
    }

    func translate(_ r: TranslationRequest, onPartial: @escaping (String) -> Void) async throws -> String {
        let out = try await complete(system: PromptBuilder.system(r), user: PromptBuilder.user(r),
                                     maxTokens: min(512, max(96, r.text.count * 3)), maxSeconds: PromptBuilder.maxSeconds)
        onPartial(out)
        return out
    }

    func complete(system: String, user: String, maxTokens: Int, maxSeconds: Double) async throws -> String {
        let session = self.session
        let raw: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { cont.resume(returning: try Self.run(session, system, user, maxTokens, maxSeconds)) }
                    catch { cont.resume(throwing: error) }
                }
            }
        } onCancel: {}
        try Task.checkCancellation()
        let result = PromptBuilder.trimRepetition(PromptBuilder.clean(raw)).0
        guard !result.isEmpty else { throw TranslatorError.server("Model trên máy ngoài không trả về nội dung") }
        return result
    }

    /// Chặn luồng gọi tới khi server trả lời.
    private static func run(_ session: RemoteSession, _ system: String, _ user: String,
                            _ maxTokens: Int, _ maxSeconds: Double) throws -> String {
        if !session.connected && !session.waitConnected(waitLinkSeconds) {
            throw TranslatorError.server("Mất kết nối máy ngoài (TA-LiveSub Server)")
        }
        guard session.supportsChat else {
            throw TranslatorError.server("TA-LiveSub Server trên máy ngoài là bản \(session.serverVersion.isEmpty ? "cũ" : session.serverVersion): "
                                         + "cần bản 1.2 trở lên để TA-LiveDub dịch được")
        }
        let box = Reply()
        let jid: UInt32
        do {
            jid = try session.submit(RemoteJobs.chat(system: system, user: user, maxTokens: maxTokens, maxSeconds: maxSeconds),
                                     handlers: box)
        } catch {
            throw TranslatorError.server(error.localizedDescription)
        }
        if box.finished.wait(timeout: .now() + maxSeconds + chatExtraSeconds) == .timedOut {
            session.cancel(jid)
            throw TranslatorError.server("Máy ngoài trả lời chậm quá")
        }
        if !box.failure.isEmpty { throw TranslatorError.server("Máy ngoài: \(box.failure)") }
        return box.text
    }
}

// MARK: - Giọng đọc

/// Giọng do máy ngoài tạo. Cùng giao diện với giọng trên máy (`ClipSynthesizer`): `completion` chạy trên main.
final class RemoteSynth: ClipSynthesizer {
    static let engines = ["piper", "vieneu"]
    static let stallSeconds: Double = 45   // server im lặng quá chừng này giữa một câu → bỏ câu đó (controller tự làm lại)
    static let maxParallel = 4

    let session: RemoteSession
    /// "piper" | "vieneu" (server tạo giọng).
    var engine = "vieneu"
    /// Giọng muốn dùng; không có trên server thì lấy giọng đầu của server.
    var wantedVoice = ""

    private let lock = NSLock()
    private var active: [UInt32: Reply] = [:]

    init(session: RemoteSession) { self.session = session }

    struct Voice: Identifiable, Hashable {
        let id: String, name: String, detail: String, isMale: Bool
    }

    var voices: [Voice] {
        session.voices(engine).map { Voice(id: $0.id, name: $0.name, detail: $0.detail, isMale: $0.male) }
    }

    var voiceID: String {
        let ids = voices.map(\.id)
        return ids.contains(wantedVoice) ? wantedVoice : (ids.first ?? "")
    }

    var isAvailable: Bool {
        session.connected && (session.engineInfo(engine)["available"] as? Bool ?? false) && !voices.isEmpty
    }

    /// Số câu nên tạo cùng lúc = số luồng giọng của server (VieNeu 2 luồng → câu sau làm song song).
    var parallel: Int {
        max(1, min(Self.maxParallel, session.engineInfo(engine)["workers"] as? Int ?? 1))
    }

    var voiceKey: String { "srv-\(engine)-\(voiceID)" }

    private final class Reply: RemoteJobHandlers {
        let lock = NSLock()
        var sampleRate = 0
        var pcm = Data()
        var failure = ""
        var cancelled = false
        var lastIO = CFAbsoluteTimeGetCurrent()
        let finished = DispatchSemaphore(value: 0)
        override func audioStart(_ sampleRate: Int) {
            lock.lock(); self.sampleRate = sampleRate; lastIO = CFAbsoluteTimeGetCurrent(); lock.unlock()
        }
        override func audio(_ pcm: Data) {
            lock.lock(); self.pcm.append(pcm); lastIO = CFAbsoluteTimeGetCurrent(); lock.unlock()
        }
        override func error(_ message: String) { lock.lock(); failure = message; lock.unlock() }
        override func done() { finished.signal() }
    }

    func synthesize(_ text: String, completion: @escaping (VoiceClip?) -> Void) {
        let engine = self.engine, voice = voiceID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let clip = self?.make(text, engine: engine, voice: voice)
            DispatchQueue.main.async { completion(clip) }
        }
    }

    private func make(_ text: String, engine: String, voice: String) -> VoiceClip? {
        guard !text.isEmpty, session.connected else { return nil }
        let box = Reply()
        guard let jid = try? session.submit(RemoteJobs.speak(text: text, engine: engine, voice: voice.isEmpty ? nil : voice),
                                            handlers: box) else { return nil }
        lock.lock(); active[jid] = box; lock.unlock()
        defer { lock.lock(); active[jid] = nil; lock.unlock() }
        while box.finished.wait(timeout: .now() + 0.25) == .timedOut {
            box.lock.lock()
            let stop = box.cancelled || CFAbsoluteTimeGetCurrent() - box.lastIO > Self.stallSeconds
            box.lock.unlock()
            if stop { session.cancel(jid); return nil }
        }
        box.lock.lock(); defer { box.lock.unlock() }
        guard !box.cancelled, box.failure.isEmpty, box.sampleRate > 0, !box.pcm.isEmpty else { return nil }
        return VoiceClip(int16: box.pcm, sampleRate: Double(box.sampleRate))
    }

    /// Bỏ các câu đang chờ server (controller tự gửi lại).
    func restart() {
        lock.lock(); let boxes = Array(active.values); lock.unlock()
        for b in boxes { b.lock.lock(); b.cancelled = true; b.lock.unlock() }
    }
}
