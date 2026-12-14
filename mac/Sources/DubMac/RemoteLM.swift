#if canImport(DubCore)
import DubCore
#endif
import Darwin
import Foundation

/// Dùng LM Studio của một máy khác trong cùng mạng làm model dịch (máy này không cần tải model).
/// Máy kia: LM Studio → Developer → Start Server + bật "Serve on Local Network" (cổng mặc định 1234).
@MainActor
final class RemoteLM: ObservableObject {
    struct Model: Identifiable, Hashable {
        let id: String
        /// nil = máy chủ không cho biết (API /v1/models chuẩn).
        let loaded: Bool?
        /// Họ model (qwen3, gemma3…) — để tự soạn khuôn hội thoại khi phải gọi /v1/completions.
        var arch: String? = nil
    }

    struct Found: Identifiable, Hashable {
        let base: String
        let models: Int
        let isThisMac: Bool
        var id: String { base }
        var host: String { URLComponents(string: base)?.host ?? base }
    }

    enum Status: Equatable {
        case idle
        case checking
        case ok(String)
        case failed(String)
    }

    @Published var status: Status = .idle
    @Published var models: [Model] = []
    @Published var scanning = false
    @Published var found: [Found] = []
    @Published var scanned = false
    @Published var testing = false
    @Published var testResult: String?

    nonisolated static let defaultPort = 1234

    // MARK: Địa chỉ

    /// "192.168.1.20" / "192.168.1.20:1234" / "http://may-kia.local:1234/v1" → "http://192.168.1.20:1234".
    nonisolated static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return nil }
        if c.port == nil { c.port = defaultPort }
        c.path = ""; c.query = nil; c.fragment = nil
        return c.string
    }

    // MARK: Kiểm tra kết nối + danh sách model

    func check(url: String, key: String) async -> Bool {
        guard let base = Self.normalize(url) else {
            status = .failed("Địa chỉ chưa đúng. Ví dụ: 192.168.1.20")
            return false
        }
        status = .checking
        do {
            let list = try await Self.fetchModels(base: base, key: key, timeout: 4)
            models = list
            if list.isEmpty {
                status = .failed("Đã thấy LM Studio nhưng máy kia chưa có model chat nào. Tải một model trong LM Studio (vd Gemma 3 4B).")
                return false
            }
            status = .ok("Đã kết nối \(URLComponents(string: base)?.host ?? base) · \(list.count) model")
            return true
        } catch {
            models = []
            status = .failed(Self.explain(error, base: base))
            return false
        }
    }

    /// Ưu tiên API riêng của LM Studio (/api/v0/models: biết model nào đang nạp, loại embedding);
    /// máy chủ khác (Ollama, llama.cpp…) thì dùng /v1/models chuẩn.
    nonisolated static func fetchModels(base: String, key: String, timeout: Double) async throws -> [Model] {
        if let data = try? await get(base + "/api/v0/models", key: key, timeout: timeout),
           let arr = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] {
            return arr.compactMap { m -> Model? in
                guard let id = m["id"] as? String, (m["type"] as? String) != "embeddings" else { return nil }
                return Model(id: id, loaded: (m["state"] as? String).map { $0 == "loaded" }, arch: m["arch"] as? String)
            }
        }
        let data = try await get(base + "/v1/models", key: key, timeout: timeout)
        guard let arr = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]] else {
            throw TranslatorError.server("Máy kia trả lời nhưng không phải LM Studio / máy chủ OpenAI-compatible")
        }
        return arr.compactMap { $0["id"] as? String }
            .filter { !$0.lowercased().contains("embed") }
            .map { Model(id: $0, loaded: nil) }
    }

    nonisolated private static func get(_ url: String, key: String, timeout: Double) async throws -> Data {
        guard let u = URL(string: url) else { throw TranslatorError.badURL }
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw TranslatorError.http(code, String(decoding: data.prefix(300), as: UTF8.self)) }
        return data
    }

    /// Phiên riêng, không cache, hỏi nhanh (dò mạng cần hết hạn sớm).
    nonisolated private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 8
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    nonisolated static func explain(_ error: Error, base: String) -> String {
        let host = URLComponents(string: base)?.host ?? base
        if case TranslatorError.http(let code, _) = error, code == 401 || code == 403 {
            return "Máy kia bật yêu cầu API token: nhập token (LM Studio → Developer → Server Settings)."
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
                return "Không kết nối được \(host). Trên máy kia: mở LM Studio → Developer → bật Start Server và \"Serve on Local Network\"; hai máy cùng một Wi-Fi."
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                return "Không tìm thấy máy \(host). Kiểm tra lại địa chỉ IP."
            case NSURLErrorNotConnectedToInternet:
                return "Máy này chưa vào mạng (Wi-Fi / LAN)."
            default: break
            }
        }
        return "Lỗi kết nối \(host): \(error.localizedDescription)"
    }

    // MARK: Dò máy trong mạng

    /// Hỏi cổng 1234 của mọi máy cùng dải mạng (/24) với máy này. Mất vài giây.
    func scan() async {
        scanning = true
        found = []
        defer { scanning = false; scanned = true }
        let mine = Self.localIPv4()
        var targets: [String] = []
        for ip in mine {
            let p = ip.split(separator: ".")
            guard p.count == 4 else { continue }
            let prefix = p[0...2].joined(separator: ".")
            for i in 1...254 { targets.append("\(prefix).\(i)") }
        }
        targets = Array(Set(targets)).sorted { Self.ipKey($0) < Self.ipKey($1) }
        var result: [Found] = []
        await withTaskGroup(of: Found?.self) { group in
            var next = 0
            func add() {
                guard next < targets.count else { return }
                let ip = targets[next]; next += 1
                group.addTask {
                    let base = "http://\(ip):\(Self.defaultPort)"
                    // Hỏi nhanh một lần; chỉ máy trả lời mới hỏi kỹ danh sách model.
                    guard (try? await Self.get(base + "/v1/models", key: "", timeout: 0.8)) != nil,
                          let list = try? await Self.fetchModels(base: base, key: "", timeout: 3) else { return nil }
                    return Found(base: base, models: list.count, isThisMac: mine.contains(ip))
                }
            }
            for _ in 0..<96 { add() }
            while let r = await group.next() {
                if let r { result.append(r) }
                add()
            }
        }
        // Máy khác lên trước, máy này để cuối.
        found = result.sorted { ($0.isThisMac ? 1 : 0, Self.ipKey($0.host)) < ($1.isThisMac ? 1 : 0, Self.ipKey($1.host)) }
    }

    nonisolated private static func ipKey(_ ip: String) -> Int {
        ip.split(separator: ".").compactMap { Int($0) }.reduce(0) { $0 * 256 + $1 }
    }

    /// Địa chỉ IPv4 mạng nội bộ của máy này (Wi-Fi, LAN), bỏ loopback.
    nonisolated static func localIPv4() -> [String] {
        var out: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }   // bỏ utun (VPN), awdl…
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if ip.hasPrefix("10.") || ip.hasPrefix("192.168.") || ip.hasPrefix("172.") { out.append(ip) }
            }
        }
        return out
    }

    // MARK: Dịch thử

    func test(url: String, model: String, key: String) async {
        testing = true
        testResult = nil
        defer { testing = false }
        let started = Date()
        do {
            let t = try await Self.makeTranslator(url: url, model: model, key: key)
            let out = try await t.complete(system: "Translate the user's English sentence into natural Vietnamese. Reply with the translation only.",
                                           user: "Welcome back to the channel, today we have something special.",
                                           maxTokens: 80, maxSeconds: 90)
            testResult = "✓ \(out.trimmingCharacters(in: .whitespacesAndNewlines))  (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)"
        } catch {
            testResult = "✗ " + (error is TranslatorError ? error.localizedDescription : Self.explain(error, base: Self.normalize(url) ?? url))
        }
    }

    // MARK: Bộ dịch

    /// Kiểm tra nhanh máy kia còn chạy, nạp sẵn model (LM Studio tự nạp khi được gọi lần đầu), rồi trả bộ dịch.
    nonisolated static func makeTranslator(url: String, model: String, key: String) async throws -> Translator {
        guard let base = normalize(url) else {
            throw TranslatorError.server("Chưa nhập địa chỉ máy chạy LM Studio (mục Dịch → Máy khác)")
        }
        guard !model.isEmpty else { throw TranslatorError.server("Chưa chọn model của máy khác") }
        let list: [Model]
        do { list = try await fetchModels(base: base, key: key, timeout: 5) }
        catch { throw TranslatorError.server(explain(error, base: base)) }
        guard list.contains(where: { $0.id == model }) || list.isEmpty else {
            throw TranslatorError.server("Máy kia không có model \"\(model)\". Chọn lại model ở mục Dịch → Máy khác.")
        }
        // Gọi một câu ngắn (cho phép lâu): model chưa nạp thì máy kia nạp xong trước khi dịch thật.
        // Bản LM Studio / model nào không nhận tham số tắt "suy nghĩ" → dùng cách gọi thường.
        var lastError: Error?
        for tuned in [true, false] {
            let t = OpenAICompatibleTranslator(baseURL: base + "/v1", apiKey: key.isEmpty ? nil : key, model: model,
                                               disableReasoning: tuned)
            do {
                _ = try await t.complete(system: "Reply with OK.", user: "OK", maxTokens: 4, maxSeconds: 120)
                debugLog("lan: sẵn sàng \(model) ở \(base)\(tuned ? "" : " (cách gọi thường)")")
                return t
            } catch TranslatorError.http(let code, let body) {
                debugLog("lan: \(model) trả HTTP \(code) \(body.prefix(200))")
                lastError = TranslatorError.http(code, body)
            } catch {
                throw TranslatorError.server(explain(error, base: base))
            }
        }
        // LM Studio có bản lỗi cả cổng chat với một số model ("Failed to resolve model metadata")
        // → gọi cổng chữ thô /v1/completions, app tự soạn khuôn hội thoại theo họ model.
        let arch = list.first(where: { $0.id == model })?.arch ?? model
        let raw = RawCompletionTranslator(baseURL: base + "/v1", apiKey: key.isEmpty ? nil : key, model: model, arch: arch)
        do {
            _ = try await raw.complete(system: "Reply with OK.", user: "OK", maxTokens: 4, maxSeconds: 120)
            debugLog("lan: sẵn sàng \(model) ở \(base) (cổng completions, khuôn \(raw.template))")
            return raw
        } catch {
            debugLog("lan: cổng completions cũng lỗi: \(error.localizedDescription)")
        }
        throw lastError ?? TranslatorError.empty
    }
}

/// Dự phòng khi cổng chat của máy chủ lỗi: gọi /v1/completions với khuôn hội thoại tự soạn.
final class RawCompletionTranslator: Translator {
    enum Template: String { case chatml, qwen3, gemma, llama3 }
    let baseURL: String
    let apiKey: String?
    let model: String
    let template: Template

    init(baseURL: String, apiKey: String?, model: String, arch: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        let a = arch.lowercased()
        if a.contains("gemma") { template = .gemma }
        else if a.contains("llama") { template = .llama3 }
        else if a.contains("qwen3") { template = .qwen3 }
        else { template = .chatml }   // Qwen 2.x và đa số model khác
    }

    func translate(_ r: TranslationRequest, onPartial: @escaping (String) -> Void) async throws -> String {
        try await run(system: PromptBuilder.system(r), user: PromptBuilder.user(r),
                      maxTokens: min(512, max(96, r.text.count * 3)), timeout: 20,
                      maxSeconds: PromptBuilder.maxSeconds, onPartial: onPartial)
    }

    func complete(system: String, user: String, maxTokens: Int, maxSeconds: Double) async throws -> String {
        try await run(system: system, user: user, maxTokens: maxTokens, timeout: 60, maxSeconds: maxSeconds) { _ in }
    }

    private func prompt(system: String, user: String) -> (String, [String]) {
        switch template {
        case .gemma:
            return ("<start_of_turn>user\n\(system)\n\n\(user)<end_of_turn>\n<start_of_turn>model\n", ["<end_of_turn>"])
        case .llama3:
            return ("<|begin_of_text|><|start_header_id|>system<|end_header_id|>\n\n\(system)<|eot_id|>"
                    + "<|start_header_id|>user<|end_header_id|>\n\n\(user)<|eot_id|><|start_header_id|>assistant<|end_header_id|>\n\n",
                    ["<|eot_id|>"])
        case .qwen3:
            // Khối <think> rỗng = tắt "suy nghĩ" (nhanh hơn nhiều cho phụ đề).
            return ("<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n",
                    ["<|im_end|>", "<|im_start|>"])
        case .chatml:
            return ("<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(user)<|im_end|>\n<|im_start|>assistant\n",
                    ["<|im_end|>", "<|im_start|>"])
        }
    }

    private func run(system: String, user: String, maxTokens: Int, timeout: Double, maxSeconds: Double,
                     onPartial: @escaping (String) -> Void) async throws -> String {
        guard let url = URL(string: baseURL + "/completions") else { throw TranslatorError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (text, stop) = prompt(system: system, user: user)
        let body: [String: Any] = [
            "model": model, "prompt": text, "stream": true, "max_tokens": maxTokens,
            "temperature": 0.3, "repeat_penalty": 1.15, "frequency_penalty": 0.3, "stop": stop,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let bytes = try await SSE.open(req)
        var acc = ""
        let started = Date()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let obj = SSE.json(line) else { continue }
            if Date().timeIntervalSince(started) > maxSeconds { break }
            if let err = obj["error"] as? [String: Any] {
                throw TranslatorError.server(err["message"] as? String ?? "\(err)")
            }
            if let piece = (obj["choices"] as? [[String: Any]])?.first?["text"] as? String, !piece.isEmpty {
                acc += piece
                let (cleaned, looping) = PromptBuilder.trimRepetition(PromptBuilder.clean(acc))
                if !cleaned.isEmpty { onPartial(cleaned) }
                if looping { acc = cleaned; break }
            }
        }
        let result = PromptBuilder.trimRepetition(PromptBuilder.clean(acc)).0
        if result.isEmpty { throw TranslatorError.empty }
        return result
    }
}
