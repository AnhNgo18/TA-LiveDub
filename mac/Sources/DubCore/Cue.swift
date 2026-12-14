import Foundation

/// Một câu phụ đề cần lồng tiếng.
public struct Cue: Identifiable, Codable, Equatable {
    public enum State: String, Codable {
        case pending      // chưa dịch
        case translated   // đã dịch (bản nhanh)
        case premium      // đã có bản dịch cao cấp
        case skipped      // không phải lời thoại (<skip>) hoặc lỗi → không đọc
    }

    public var id: Int
    /// Giây tính từ đầu video.
    public var start: Double
    public var end: Double
    public var source: String
    public var translation: String?
    public var speaker: String?
    public var state: State

    public init(id: Int, start: Double, end: Double, source: String,
                translation: String? = nil, speaker: String? = nil, state: State = .pending) {
        self.id = id
        self.start = start
        self.end = end
        self.source = source
        self.translation = translation
        self.speaker = speaker
        self.state = state
    }

    public var duration: Double { max(0, end - start) }
    public var isTranslated: Bool { state == .translated || state == .premium }
}

public enum TimeFormat {
    /// 75.5 → "01:15.5"; có giờ thì "1:02:03".
    public static func short(_ t: Double) -> String {
        let s = max(0, t)
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        let sec = s - Double(h * 3600 + m * 60)
        return h > 0 ? String(format: "%d:%02d:%04.1f", h, m, sec) : String(format: "%02d:%04.1f", m, sec)
    }

    /// Định dạng SRT: 00:01:15,500
    public static func srt(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }
}
