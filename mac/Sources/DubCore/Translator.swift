// Chép từ LiveSub (Sources/LiveSubCore/Translator.swift), thêm `complete()` cho dịch theo lô.
import Foundation

public struct TranslationRequest {
    public var text: String
    public var source: SourceLanguage
    public var targetName: String
    /// Các cặp (gốc, đã dịch) trước đó, giúp lời thoại liền mạch.
    public var context: [(String, String)]
    /// Tên nhân vật cần giữ nguyên (tự nhận từ phụ đề "Tên: …" + danh sách người dùng nhập).
    public var names: [String]
    /// Livestream an toàn: dặn model thay từ vi phạm bằng từ nhẹ hơn (`PromptBuilder.safeRules`).
    public var safe: Bool

    public init(text: String, source: SourceLanguage, targetName: String = "Vietnamese",
                context: [(String, String)] = [], names: [String] = [], safe: Bool = false) {
        self.text = text
        self.source = source
        self.targetName = targetName
        self.context = context
        self.names = names
        self.safe = safe
    }
}

public enum TranslatorError: LocalizedError {
    case badURL
    case missingKey
    case http(Int, String)
    case refusal
    case server(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .badURL: return "Base URL không hợp lệ"
        case .missingKey: return "Chưa nhập API key"
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(300))"
        case .refusal: return "Model từ chối dịch đoạn này"
        case .server(let msg): return "Lỗi server: \(msg)"
        case .empty: return "Model không trả về nội dung"
        }
    }
}

public protocol Translator: AnyObject {
    /// `onPartial` được gọi liên tục với bản dịch tích luỹ (streaming).
    func translate(_ request: TranslationRequest, onPartial: @escaping (String) -> Void) async throws -> String
    /// (LiveDub) Gọi model với prompt tự soạn, dùng cho dịch theo lô. Trả về toàn bộ câu trả lời đã `clean`.
    func complete(system: String, user: String, maxTokens: Int, maxSeconds: Double) async throws -> String
}

public enum PromptBuilder {
    static func system(_ r: TranslationRequest) -> String {
        """
        You are a real-time subtitle translator for video games and videos. \
        Translate the \(r.source.promptName) text the user gives you into natural, conversational \(r.targetName). \
        The text comes from OCR or speech recognition and may contain small recognition errors; silently fix obvious ones. \
        Never translate character names or proper nouns: keep them exactly as written (Price stays Price, Soap stays Soap). \
        If the text has several lines, translate each line on its own line, keeping the same number of lines. \
        Codes like N1, N2 stand for character names: copy them unchanged. \
        If the text is not real dialogue or narration (random characters, HUD numbers, menu labels, garbled OCR), \
        output exactly \(SubtitleQuality.skipToken) and nothing else. Never invent lines and never continue the previous lines. \
        Output ONLY the translation: no quotes, no notes, no explanations, no original text.
        """ + (r.safe ? safeRules : "")
    }

    /// Livestream (TikTok): chỉ thay đúng phần vi phạm. Bản Windows cũ dặn "lịch sự" làm model chêm "ạ, nhé, nào"
    /// vào mọi câu và làm mềm cả câu ra lệnh → bản này giữ nguyên giọng điệu nhân vật. (Chép nguyên văn từ bản Windows.)
    static let safeRules =
        " Content rule (public TikTok livestream): only replace words that break platform rules — swear words, "
        + "slurs, sexual words, and insults about a person's looks, intelligence, race, religion, gender, sexuality "
        + "or disability — with a neutral or mild word (\"khỉ thật\", \"chết tiệt\", \"tên kia\"). "
        + "Everything else must sound exactly as it would without this rule: keep each character's tone, attitude "
        + "and emotion — angry lines stay angry, orders stay short and blunt, casual talk stays casual. "
        + "Do not make the speech more polite: never add ạ, dạ, vâng, thưa, nhé, nha, nào or other softeners "
        + "that the original line does not have. Game violence in the story is fine."

    static func user(_ r: TranslationRequest) -> String {
        var s = ""
        if !r.context.isEmpty {
            s += "Previous lines (context only, do not translate again):\n"
            for (o, t) in r.context { s += "- \(o) => \(t)\n" }
            s += "\n"
        }
        if !r.names.isEmpty {
            s += "Character names (keep exactly as written, never translate): \(r.names.joined(separator: ", "))\n\n"
        }
        s += "Translate this:\n\(r.text)"
        return s
    }

    /// Bỏ phần <think>...</think> nếu model local có chế độ suy nghĩ.
    public static func clean(_ raw: String) -> String {
        var s = raw
        if let open = s.range(of: "<think>") {
            if let close = s.range(of: "</think>", range: open.upperBound..<s.endIndex) {
                s.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                return ""
            }
        }
        // Model nhỏ thỉnh thoảng chèn chữ Thái/Ả Rập/Hindi… vào giữa câu tiếng Việt ("đâuวะ") → xoá.
        s = s.replacingOccurrences(of: strayScripts, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Hebrew…Ả Rập, Ấn Độ…Sinhala, Thái/Lào, Tây Tạng/Myanmar, Khmer.
    static let strayScripts = "[\\u0590-\\u08FF\\u0900-\\u0DFF\\u0E00-\\u0EFF\\u0F00-\\u109F\\u1780-\\u17FF]+"

    /// Model nhỏ đôi khi lặp một từ/cụm từ vô tận ("tên tên tên…").
    /// Nếu cuối chuỗi có cụm 1–4 từ lặp liền nhau từ 5 lần trở lên: cắt bỏ phần lặp, trả về (đã cắt, true).
    static func trimRepetition(_ text: String) -> (String, Bool) {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard words.count >= 10 else { return (text, false) }
        for n in 1...4 {
            let unit = Array(words.suffix(n))
            var repeats = 1
            var start = words.count - n
            while start - n >= 0, Array(words[(start - n)..<start]) == unit {
                repeats += 1
                start -= n
            }
            if repeats >= 5 {
                let kept = words[0..<(start + n)].joined(separator: " ")
                return (kept.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "…", true)
            }
        }
        return (text, false)
    }

    /// Thời gian tối đa cho một câu: quá thì dừng, để không kẹt cả hàng đợi phụ đề.
    static let maxSeconds: Double = 25
}

enum SSE {
    static func open(_ request: URLRequest) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw TranslatorError.server("Không có phản hồi HTTP") }
        if http.statusCode != 200 {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 1500 { break }
            }
            throw TranslatorError.http(http.statusCode, body)
        }
        return bytes
    }

    static func json(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let data = payload.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// Dùng cho Ollama, LM Studio, OpenAI, Gemini, DeepSeek, Groq... (chuẩn /chat/completions).
public final class OpenAICompatibleTranslator: Translator {
    let baseURL: String
    let apiKey: String?
    let model: String
    /// Model local có chế độ "suy nghĩ" (Gemma 4, Qwen 3…) chậm hơn hàng chục lần; tắt đi cho phụ đề.
    let disableReasoning: Bool

    public init(baseURL: String, apiKey: String?, model: String, disableReasoning: Bool = false) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespaces)
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespaces)
        self.disableReasoning = disableReasoning
    }

    public func translate(_ r: TranslationRequest, onPartial: @escaping (String) -> Void) async throws -> String {
        try await run(system: PromptBuilder.system(r), user: PromptBuilder.user(r),
                      maxTokens: min(512, max(96, r.text.count * 3)), timeout: 20,
                      maxSeconds: PromptBuilder.maxSeconds, onPartial: onPartial)
    }

    public func complete(system: String, user: String, maxTokens: Int, maxSeconds: Double) async throws -> String {
        try await run(system: system, user: user, maxTokens: maxTokens, timeout: 60, maxSeconds: maxSeconds) { _ in }
    }

    private func run(system: String, user: String, maxTokens: Int, timeout: Double, maxSeconds: Double,
                     onPartial: @escaping (String) -> Void) async throws -> String {
        var base = baseURL
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions") else { throw TranslatorError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout   // máy chủ im quá lâu → lỗi, không kẹt hàng đợi dịch
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if disableReasoning {
            // Model local: tắt "suy nghĩ", phạt lặp từ và giới hạn độ dài để không bị lặp vô tận.
            body["reasoning_effort"] = "none"
            body["max_tokens"] = maxTokens
            body["temperature"] = 0.3
            body["repeat_penalty"] = 1.15
            body["frequency_penalty"] = 0.3
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await SSE.open(req)
        var acc = ""
        let started = Date()
        for try await line in bytes.lines {
            // Lượt dịch bị huỷ (bấm "Dịch lại", đổi video) → thoát ngay, đóng kết nối để llama-server thôi tạo chữ.
            try Task.checkCancellation()
            guard let obj = SSE.json(line) else { continue }
            if Date().timeIntervalSince(started) > maxSeconds { break }
            if let err = obj["error"] as? [String: Any] {
                throw TranslatorError.server(err["message"] as? String ?? "\(err)")
            }
            if let choices = obj["choices"] as? [[String: Any]],
               let delta = choices.first?["delta"] as? [String: Any],
               let piece = delta["content"] as? String, !piece.isEmpty {
                acc += piece
                let (cleaned, looping) = PromptBuilder.trimRepetition(PromptBuilder.clean(acc))
                if !cleaned.isEmpty { onPartial(cleaned) }
                if looping { acc = cleaned; break }   // model bắt đầu lặp: dừng ngay
            }
        }
        let result = PromptBuilder.trimRepetition(PromptBuilder.clean(acc)).0
        if result.isEmpty { throw TranslatorError.empty }
        return result
    }
}

/// Gọi Claude qua Messages API (HTTP thuần, streaming SSE).
public final class AnthropicTranslator: Translator {
    let apiKey: String
    let model: String
    let baseURL: String

    public init(apiKey: String, model: String, baseURL: String = "https://api.anthropic.com") {
        self.apiKey = apiKey
        self.model = model.trimmingCharacters(in: .whitespaces)
        self.baseURL = baseURL.isEmpty ? "https://api.anthropic.com" : baseURL
    }

    /// Model Opus/Sonnet 5.x/Fable có thể từ chối do bộ lọc an toàn; bật fallback phía server.
    var usesServerFallback: Bool {
        model.hasPrefix("claude-opus-5") || model.hasPrefix("claude-sonnet-5-5") || model.hasPrefix("claude-fable-5")
    }

    public func translate(_ r: TranslationRequest, onPartial: @escaping (String) -> Void) async throws -> String {
        try await run(system: PromptBuilder.system(r), user: PromptBuilder.user(r), maxTokens: 1024, timeout: 20,
                      maxSeconds: PromptBuilder.maxSeconds, onPartial: onPartial)
    }

    public func complete(system: String, user: String, maxTokens: Int, maxSeconds: Double) async throws -> String {
        PromptBuilder.clean(try await run(system: system, user: user, maxTokens: max(1024, maxTokens), timeout: 60,
                                          maxSeconds: maxSeconds) { _ in })
    }

    private func run(system: String, user: String, maxTokens: Int, timeout: Double, maxSeconds: Double,
                     onPartial: @escaping (String) -> Void) async throws -> String {
        guard !apiKey.isEmpty else { throw TranslatorError.missingKey }
        var base = baseURL
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/v1/messages") else { throw TranslatorError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout   // máy chủ im quá lâu → lỗi, không kẹt hàng đợi dịch
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")

        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "system": system,
            "messages": [["role": "user", "content": user]],
            // Dịch phụ đề là việc đơn giản: effort thấp để nhanh và rẻ.
            "output_config": ["effort": "low"],
        ]
        if usesServerFallback {
            req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes = try await SSE.open(req)
        var acc = ""
        var refused = false
        let started = Date()
        for try await line in bytes.lines {
            guard let obj = SSE.json(line), let type = obj["type"] as? String else { continue }
            if Date().timeIntervalSince(started) > maxSeconds { break }
            switch type {
            case "content_block_delta":
                if let delta = obj["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    acc += text
                    onPartial(acc.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            case "message_delta":
                if let delta = obj["delta"] as? [String: Any], delta["stop_reason"] as? String == "refusal" {
                    refused = true
                }
            case "error":
                let err = obj["error"] as? [String: Any]
                throw TranslatorError.server(err?["message"] as? String ?? "unknown")
            default:
                break
            }
        }
        let result = acc.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty { throw refused ? TranslatorError.refusal : TranslatorError.empty }
        return result
    }
}

/// Cache nhỏ: câu đã dịch thì trả lại ngay, không gọi model.
public final class TranslationCache {
    private var store: [String: String] = [:]
    private var order: [String] = []
    private let capacity: Int
    private let lock = NSLock()

    public init(capacity: Int = 500) { self.capacity = capacity }

    public func get(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return store[TextNormalizer.normalize(key)]
    }

    public func set(_ key: String, _ value: String) {
        lock.lock(); defer { lock.unlock() }
        let k = TextNormalizer.normalize(key)
        if store[k] == nil {
            order.append(k)
            if order.count > capacity { store.removeValue(forKey: order.removeFirst()) }
        }
        store[k] = value
    }
}
