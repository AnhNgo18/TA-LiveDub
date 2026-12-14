import Foundation

/// Ghép phụ đề tự sinh của YouTube (từng mẩu 1–3 từ, không dấu câu) thành câu trọn vẹn để dịch và đọc.
/// Ngắt câu khi: khoảng lặng ≥ 0,6 s; mẩu trước kết thúc bằng dấu câu; câu dài ≥ 12 s hoặc ≥ 25 từ.
/// Thời gian câu = đầu mẩu đầu → cuối mẩu cuối.
public enum SentenceMerger {
    public static let gap: Double = 0.6
    public static let maxSeconds: Double = 12
    public static let maxWords = 25
    static let enders: Set<Character> = [".", "?", "!", "。", "？", "！", "…"]

    /// Phụ đề tay: mỗi dòng thường là nửa câu. Ghép nhẹ hơn (khoảng lặng < 0,25 s, câu ≤ 8 s) để giọng đọc liền mạch.
    public static func mergeManual(_ cues: [Cue], cjk: Bool = false) -> [Cue] {
        merge(cues.map { CaptionParser.Fragment(start: $0.start, end: $0.end, text: $0.source) },
              cjk: cjk, gap: 0.25, maxSeconds: 8, maxWords: 22)
    }

    public static func merge(_ fragments: [CaptionParser.Fragment], cjk: Bool = false,
                             gap: Double = SentenceMerger.gap, maxSeconds: Double = SentenceMerger.maxSeconds,
                             maxWords: Int = SentenceMerger.maxWords) -> [Cue] {
        var cues: [Cue] = []
        var cur: [CaptionParser.Fragment] = []

        func flush() {
            guard let first = cur.first, let last = cur.last else { return }
            let text = join(cur.map(\.text), cjk: cjk)
            if !text.isEmpty {
                cues.append(Cue(id: cues.count, start: first.start, end: last.end, source: text))
            }
            cur.removeAll()
        }

        for f in fragments {
            let t = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { continue }
            // Tiếng động ([Music], [Applause], ♪) đứng riêng thành một câu.
            if BatchTranslator.isSoundTag(t) {
                flush()
                cur = [CaptionParser.Fragment(start: f.start, end: f.end, text: t)]
                flush()
                continue
            }
            if let last = cur.last, let first = cur.first {
                let silence = f.start - last.end
                let words = wordCount(cur.map(\.text), cjk: cjk)
                let ended = last.text.trimmingCharacters(in: .whitespaces).last.map { enders.contains($0) } ?? false
                if silence >= gap || ended || f.end - first.start > maxSeconds || words >= maxWords {
                    flush()
                }
            }
            cur.append(CaptionParser.Fragment(start: f.start, end: f.end, text: t))
        }
        flush()
        return cues
    }

    /// Phụ đề tự sinh mà mỗi mẩu là cả một dòng (không có mốc từng từ), thay vì 1–3 từ một mẩu.
    public static func isLineLevel(_ fragments: [CaptionParser.Fragment], cjk: Bool = false) -> Bool {
        guard fragments.count >= 3 else { return false }
        let sizes = fragments.map { f -> Int in
            let t = f.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return cjk ? t.count / 2 : t.split(whereSeparator: \.isWhitespace).count
        }.sorted()
        return sizes[sizes.count / 2] >= 5
    }

    /// Phụ đề tự sinh theo dòng: dòng YouTube thường cắt ngang câu ("anh đã ăn cơm chưa cơm hôm nay" | "rất là ngon").
    /// - Extension chỉ cho mỗi dòng dài ~1 s (vì tưởng là mẩu cuối của dòng) → nối đuôi dòng tới lúc dòng sau hiện,
    ///   để không bị tưởng là khoảng lặng.
    /// - Dòng chứa cuối câu này và đầu câu sau → tách ở dấu câu, chia thời gian theo số chữ.
    /// Sau đó `merge` ghép lại thành câu trọn vẹn. (Giống `split_lines` của bản Windows.)
    public static func splitLines(_ fragments: [CaptionParser.Fragment], cjk: Bool = false) -> [CaptionParser.Fragment] {
        let frags = fragments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        var out: [CaptionParser.Fragment] = []
        for (i, f) in frags.enumerated() {
            let text = f.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let n = cjk ? max(1, text.count / 2) : text.split(separator: " ").count
            let guess = f.start + max(1.0, Double(n) * 0.45)   // ~2,2 từ/giây
            var end = max(f.end, guess)
            if i + 1 < frags.count {
                let next = frags[i + 1].start
                // Dòng sau hiện ngay sau (nói liền) → dòng này kéo tới đó; cách xa (lặng thật) → giữ ước lượng.
                end = next <= guess + 1.5 ? next : min(end, next)
            }
            end = max(end, f.start + 0.05)
            let parts = splitAtEnders(text, cjk: cjk)
            if parts.count <= 1 || BatchTranslator.isSoundTag(text) {
                out.append(CaptionParser.Fragment(start: f.start, end: end, text: text))
                continue
            }
            let total = Double(text.count)
            var pos = 0
            for (k, p) in parts.enumerated() {
                let a = f.start + (end - f.start) * Double(pos) / total
                pos += p.count + (cjk ? 0 : 1)
                let b = k == parts.count - 1 ? end : f.start + (end - f.start) * min(Double(pos), total) / total
                out.append(CaptionParser.Fragment(start: a, end: max(b, a + 0.05),
                                                  text: p.trimmingCharacters(in: .whitespaces)))
            }
        }
        return out
    }

    /// Tách sau dấu kết câu: thường thì cần khoảng trắng phía sau ("ngon đấy. Hôm nay"), CJK thì không cần.
    static func splitAtEnders(_ text: String, cjk: Bool) -> [String] {
        var parts: [String] = []
        var cur = ""
        let chars = Array(text)
        let cjkEnders: Set<Character> = ["。", "？", "！"]
        for (i, c) in chars.enumerated() {
            if !cjk, c == " ", let prev = chars[..<i].last, enders.contains(prev) {
                parts.append(cur); cur = ""; continue
            }
            cur.append(c)
            if cjk, cjkEnders.contains(c) { parts.append(cur); cur = "" }
        }
        parts.append(cur)
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func join(_ parts: [String], cjk: Bool) -> String {
        let s = parts.joined(separator: cjk ? "" : " ")
        return s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func wordCount(_ parts: [String], cjk: Bool) -> Int {
        if cjk { return parts.joined().count / 2 }   // ~2 ký tự CJK cho một "từ"
        return parts.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count }
    }
}
