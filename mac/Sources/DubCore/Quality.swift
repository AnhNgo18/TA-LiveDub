import Foundation

/// Chống "đọc sảng": lọc rác OCR trước khi dịch/đọc, nhận biết khi model từ chối (`<skip>`) hoặc tự bịa câu.
/// (Port từ bản Windows 2.0: textutil.is_meaningful, translator.is_skip / looks_hallucinated.)
public enum SubtitleQuality {
    /// Chuỗi model trả về khi chữ quét được không phải lời thoại.
    public static let skipToken = "<skip>"

    private static let junkOnly = Set("Il1|i!.,:;-_=+*/\\'\"`~^()[]{}<>")

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
        }
    }

    /// Có giống câu chữ thật không ("x3", "100/100", "Il1", "@@", "| |" là rác OCR khi không có phụ đề).
    /// Rác lọt qua model dịch sẽ bị "bịa" thành câu thoại rồi đọc to lên.
    public static func isMeaningful(_ text: String) -> Bool {
        let s = text.filter { !$0.isWhitespace }
        guard !s.isEmpty else { return false }
        if s.filter(isCJK).count >= 2 { return true }
        let letters = s.filter(\.isLetter)
        if letters.count < 2 || Double(letters.count) < 0.5 * Double(s.count) { return false }
        if s.allSatisfy({ junkOnly.contains($0) }) { return false }
        if Set(letters.lowercased()).count == 1 && letters.count <= 4 { return false }   // "ooo", "II", "WW"
        return true
    }

    /// Model báo đây không phải phụ đề.
    public static func isSkip(_ result: String) -> Bool {
        let r = result.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return r.contains(skipToken) || ["skip", "<skip", "skip>"].contains(r)
    }

    /// Bản dịch dài bất thường so với câu gốc (model tự bịa thêm) hoặc lẫn nhiều chữ Nhật/Trung/Hàn khi dịch sang tiếng Việt.
    public static func looksHallucinated(source: String, result: String) -> Bool {
        let src = source.filter { !$0.isWhitespace }
        let out = result.filter { !$0.isWhitespace }
        if out.count > 4 * src.count + 40 { return true }
        let cjk = out.filter(isCJK).count
        return cjk > 0 && Double(cjk) >= Double(out.count) * 0.3
    }
}
