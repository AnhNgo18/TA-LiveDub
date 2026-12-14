import Foundation

/// Đọc phụ đề SRT / WebVTT / YouTube json3 → danh sách câu.
public enum CaptionParser {
    public enum Format { case srt, vtt, json3 }

    /// Tự nhận dạng định dạng theo nội dung.
    public static func parse(_ text: String) -> [Cue] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("{") { return parseJSON3(t) }
        if t.hasPrefix("WEBVTT") { return parseTimedBlocks(t) }
        return parseTimedBlocks(t)
    }

    // MARK: SRT + WebVTT (cùng dạng khối: dòng thời gian "a --> b", rồi các dòng chữ)

    static func parseTimedBlocks(_ text: String) -> [Cue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [Cue] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            guard line.contains("-->"), let (s, e) = parseRange(line) else { i += 1; continue }
            i += 1
            var body: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty, !lines[i].contains("-->") {
                body.append(lines[i])
                i += 1
            }
            // Dòng cuối trong khối có thể là số thứ tự của khối sau (khi thiếu dòng trống): bỏ nếu chỉ là số.
            if let last = body.last, i < lines.count, lines[i].contains("-->"), Int(last.trimmingCharacters(in: .whitespaces)) != nil {
                body.removeLast()
            }
            let txt = clean(body.joined(separator: " "))
            if !txt.isEmpty, e > s {
                cues.append(Cue(id: cues.count, start: s, end: e, source: txt))
            }
        }
        return cues
    }

    static func parseRange(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        // WebVTT có thể kèm thông số sau mốc thời gian ("00:01.000 --> 00:02.000 align:start").
        let a = parts[0].trimmingCharacters(in: .whitespaces)
        let b = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard let s = parseTime(a), let e = parseTime(b) else { return nil }
        return (s, e)
    }

    /// "01:02:03,456" | "02:03.456" | "1:02:03.4" → giây.
    public static func parseTime(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".")
        let comps = t.split(separator: ":").map(String.init)
        guard (2...3).contains(comps.count) else { return nil }
        var total = 0.0
        for c in comps {
            guard let v = Double(c) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// Bỏ thẻ <i>, <c>, {\an8}, mốc thời gian trong VTT, khoảng trắng thừa, HTML entity.
    public static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        // ">>" / "»" YouTube dùng để đánh dấu đổi người nói: không phải lời thoại, bỏ đi (không thì giọng đọc đọc thành "lớn hơn lớn hơn").
        t = t.replacingOccurrences(of: ">{2,}|»", with: " ", options: .regularExpression)
        return t.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: YouTube json3

    /// Một mẩu chữ có mốc thời gian riêng (phụ đề tự sinh có từng mẩu 1–3 từ).
    public struct Fragment: Equatable {
        public var start: Double
        public var end: Double
        public var text: String
        public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }
    }

    /// json3 → mỗi sự kiện một câu (phụ đề tay). Phụ đề tự sinh nên dùng `json3Fragments` + `SentenceMerger`.
    static func parseJSON3(_ text: String) -> [Cue] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = obj["events"] as? [[String: Any]] else { return [] }
        var cues: [Cue] = []
        for ev in events {
            guard let segs = ev["segs"] as? [[String: Any]], let t0 = num(ev["tStartMs"]) else { continue }
            let dur = num(ev["dDurationMs"]) ?? 2000
            let txt = clean(segs.compactMap { $0["utf8"] as? String }.joined())
            if txt.isEmpty { continue }
            cues.append(Cue(id: cues.count, start: t0 / 1000, end: (t0 + dur) / 1000, source: txt))
        }
        // Phụ đề tay của YouTube đôi khi chồng thời gian: cắt câu trước tại đầu câu sau.
        for i in cues.indices.dropLast() where cues[i].end > cues[i + 1].start {
            cues[i].end = max(cues[i].start + 0.2, cues[i + 1].start)
        }
        return cues
    }

    /// json3 → từng mẩu chữ với mốc thời gian (dùng `tOffsetMs` của từng mẩu).
    public static func json3Fragments(_ text: String) -> [Fragment] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = obj["events"] as? [[String: Any]] else { return [] }
        var out: [Fragment] = []
        for ev in events {
            guard let segs = ev["segs"] as? [[String: Any]], let t0 = num(ev["tStartMs"]) else { continue }
            let dur = num(ev["dDurationMs"]) ?? 2000
            var pieces: [(Double, String)] = []
            for s in segs {
                guard let u = s["utf8"] as? String else { continue }
                let w = clean(u)
                if w.isEmpty { continue }
                pieces.append(((t0 + (num(s["tOffsetMs"]) ?? 0)) / 1000, w))
            }
            for (k, p) in pieces.enumerated() {
                let end = k + 1 < pieces.count ? pieces[k + 1].0 : (t0 + dur) / 1000
                out.append(Fragment(start: p.0, end: max(end, p.0 + 0.05), text: p.1))
            }
        }
        out.sort { $0.start < $1.start }
        // Mẩu cuối của sự kiện này kéo dài chồng sang sự kiện sau → cắt lại.
        for i in out.indices.dropLast() where out[i].end > out[i + 1].start {
            out[i].end = max(out[i].start + 0.05, out[i + 1].start)
        }
        return out
    }

    static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        return nil
    }
}
