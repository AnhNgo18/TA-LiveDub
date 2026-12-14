import Foundation

/// Dịch theo lô có ngữ cảnh: mỗi lô 8–12 câu, đánh số "N| …" để model trả đúng từng dòng.
/// Trả thiếu/thừa dòng thì chia đôi lô và dịch lại; còn một câu thì dịch lẻ như LiveSub.
public final class BatchTranslator {
    public struct Item {
        public var text: String
        /// Thời lượng câu (giây): dặn model câu tiếng Việt nói vừa trong khoảng này.
        public var seconds: Double
        public init(text: String, seconds: Double) { self.text = text; self.seconds = seconds }
    }

    let translator: Translator
    public var source: SourceLanguage
    public var names: [String]
    public var safe: Bool
    /// Số câu mỗi lô.
    public static let batchSize = 10
    /// Số câu trước gửi kèm làm ngữ cảnh.
    public static let contextSize = 3

    public init(translator: Translator, source: SourceLanguage = .english, names: [String] = [], safe: Bool = false) {
        self.translator = translator
        self.source = source
        self.names = names
        self.safe = safe
    }

    /// Kết quả mỗi câu: bản dịch, hoặc nil nếu không phải lời thoại (<skip>, [Music]…).
    public func translate(_ items: [Item], context: [(String, String)]) async throws -> [String?] {
        guard !items.isEmpty else { return [] }
        // Câu chỉ là tiếng động ([Music], ♪♪, (laughs)) → bỏ, không gửi model.
        var result = [String?](repeating: nil, count: items.count)
        var todo: [Int] = []
        for (i, it) in items.enumerated() where !Self.isSoundTag(it.text) { todo.append(i) }
        if todo.isEmpty { return result }
        let sub = todo.map { items[$0] }
        let out = try await run(sub, context: context)
        for (k, i) in todo.enumerated() { result[i] = out[k] }
        return result
    }

    private func run(_ items: [Item], context: [(String, String)]) async throws -> [String?] {
        if items.count == 1 { return [try await single(items[0], context: context)] }
        let raw = try await translator.complete(system: system(), user: user(items, context: context),
                                                maxTokens: maxTokens(items), maxSeconds: 90)
        if let lines = Self.parseNumbered(raw, count: items.count),
           !Self.looksShifted(lines, items: items, context: context) {
            var out: [String?] = []
            for (it, line) in zip(items, lines) {
                out.append(try await accept(line, for: it, context: context))
            }
            return out
        }
        // Lệch số dòng → chia đôi.
        let mid = items.count / 2
        let a = try await run(Array(items[..<mid]), context: context)
        var ctx2 = context
        for (it, t) in zip(items[..<mid], a) { if let t { ctx2.append((it.text, t)) } }
        let b = try await run(Array(items[mid...]), context: Array(ctx2.suffix(Self.contextSize)))
        return a + b
    }

    /// Kiểm tra một dòng dịch; dòng đáng ngờ thì dịch lẻ lại một lần.
    private func accept(_ line: String, for item: Item, context: [(String, String)]) async throws -> String? {
        let t = PromptBuilder.clean(line)
        if SubtitleQuality.isSkip(t) { return nil }
        if t.isEmpty || SubtitleQuality.looksHallucinated(source: item.text, result: t) {
            return try await single(item, context: context)
        }
        return t
    }

    private func single(_ item: Item, context: [(String, String)]) async throws -> String? {
        let req = TranslationRequest(text: item.text, source: source, context: context, names: names, safe: safe)
        let t = PromptBuilder.clean(try await translator.translate(req) { _ in })
        if t.isEmpty || SubtitleQuality.isSkip(t) || SubtitleQuality.looksHallucinated(source: item.text, result: t) { return nil }
        return t
    }

    // MARK: - Prompt

    func system() -> String {
        """
        You are translating video subtitles into Vietnamese for a voice-over (dubbing). \
        The user sends numbered \(source.promptName) subtitle lines like `1| [2.5s, max 9 words] text`: the seconds are how long \
        the narrator has to say the line, and "max N words" is the longest Vietnamese translation (counted in Vietnamese words, \
        i.e. syllables) that fits in that time. Translate each line into natural, conversational spoken Vietnamese within that \
        word limit: keep it concise, drop filler words and polite particles (ạ, nhé, đấy, rồi đấy), never add content. \
        Each line may be only part of a sentence: translate it so the lines read smoothly in order. \
        Keep character names and proper nouns exactly as written. Use consistent pronouns across lines. \
        Reply with exactly one line per input line, using the same numbers in the same order: the number, a `|`, \
        then only the Vietnamese translation of THAT line. Example reply for 2 input lines:
        1| Xin chào các bạn.
        2| Hôm nay chúng ta nói về vũ trụ.
        Never merge, split or skip numbers. Never repeat the context lines. \
        If a line is not speech (music, sound effects, noise tags), write its number then `| \(SubtitleQuality.skipToken)`. \
        Output ONLY the numbered lines: no notes, no original text, no seconds.
        """ + (safe ? PromptBuilder.safeRules : "")
    }

    func user(_ items: [Item], context: [(String, String)]) -> String {
        var s = ""
        if !context.isEmpty {
            s += "Previous lines (context only, do not translate again):\n"
            for (o, t) in context.suffix(Self.contextSize) { s += "- \(o) => \(t)\n" }
            s += "\n"
        }
        if !names.isEmpty {
            s += "Names to keep exactly as written: \(names.joined(separator: ", "))\n\n"
        }
        s += "Translate these \(items.count) lines:\n"
        for (i, it) in items.enumerated() {
            s += "\(i + 1)| [\(String(format: "%.1f", max(0.5, it.seconds)))s, max \(Self.wordBudget(it.seconds)) words] \(it.text.replacingOccurrences(of: "\n", with: " "))\n"
        }
        return s
    }

    /// Giọng tiếng Việt đọc ~3,6 từ (âm tiết)/giây ở tốc độ thường (đo với VieNeu); giọng được nhanh lên tới ×1,3
    /// nên lấy ~3,8 từ/giây làm trần cho câu dịch.
    public static func wordBudget(_ seconds: Double) -> Int {
        max(2, Int((max(0.5, seconds) * 3.8).rounded()))
    }

    func maxTokens(_ items: [Item]) -> Int {
        min(3072, items.reduce(64) { $0 + $1.text.count * 3 + 24 })
    }

    // MARK: - Đọc kết quả

    /// "1| …\n2| …" → đúng `count` dòng theo thứ tự, hoặc nil nếu thiếu/thừa/sai số.
    public static func parseNumbered(_ raw: String, count: Int) -> [String]? {
        var map: [Int: String] = [:]
        let regex = try! NSRegularExpression(pattern: #"^\s*(?:-\s*)?(\d{1,3})\s*[|｜:.)\]]\s?(.*)$"#)
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  let n = Int(ns.substring(with: m.range(at: 1))) else { continue }
            var text = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            // Model nhỏ đôi khi chép lại "[2.5s]", "N|" hoặc lặp số ("1| 1| …").
            for _ in 0..<3 {
                text = text.replacingOccurrences(of: #"^\[\d+(\.\d+)?s[^\]]*\]\s*"#, with: "", options: .regularExpression)
                text = text.replacingOccurrences(of: #"^(?:N|\d{1,3})\s*[|｜]\s*"#, with: "", options: .regularExpression)
            }
            if map[n] != nil { return nil }   // trùng số → không tin được
            map[n] = text
        }
        guard map.count == count, (1...count).allSatisfy({ map[$0] != nil }) else { return nil }
        return (1...count).map { map[$0]! }
    }

    /// Model chép lại câu ngữ cảnh hoặc hai dòng trùng nhau → các dòng đã bị xô lệch, không tin được.
    static func looksShifted(_ lines: [String], items: [Item], context: [(String, String)]) -> Bool {
        func norm(_ s: String) -> String {
            s.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let ctx = Set(context.map { norm($0.1) }.filter { $0.count >= 8 })
        var seen: [String: String] = [:]
        for (line, it) in zip(lines, items) {
            let n = norm(line)
            guard n.count >= 8 else { continue }
            if ctx.contains(n) { return true }
            if let src = seen[n], norm(src) != norm(it.text) { return true }
            seen[n] = it.text
        }
        return false
    }

    /// "[Music]", "♪♪", "(laughs)", "[Applause]" → không phải lời thoại.
    public static func isSoundTag(_ text: String) -> Bool {
        var t = text.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "♪", with: "").replacingOccurrences(of: "♫", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
    }
}
