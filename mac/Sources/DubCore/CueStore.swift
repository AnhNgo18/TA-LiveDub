import Foundation

/// Danh sách câu của một video: tìm câu theo thời gian, lưu/đọc cache bản dịch.
public final class CueStore {
    public let videoId: String
    public var title: String
    public private(set) var cues: [Cue]

    public init(videoId: String, title: String, cues: [Cue]) {
        self.videoId = videoId
        self.title = title
        self.cues = cues.sorted { $0.start < $1.start }
        for i in self.cues.indices { self.cues[i].id = i }
    }

    public var count: Int { cues.count }
    public var translatedCount: Int { cues.filter { $0.isTranslated || $0.state == .skipped }.count }
    public var premiumCount: Int { cues.filter { $0.state == .premium }.count }

    public subscript(i: Int) -> Cue {
        get { cues[i] }
        set { cues[i] = newValue }
    }

    /// Chỉ số câu đầu tiên có `end > t` (câu đang nói hoặc sắp nói tại thời điểm t).
    public func index(atOrAfter t: Double) -> Int {
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].end <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Câu đang hiện tại thời điểm t (nếu có).
    public func cue(at t: Double) -> Cue? {
        let i = index(atOrAfter: t)
        guard i < cues.count, cues[i].start <= t else { return nil }
        return cues[i]
    }

    /// Xuất phụ đề tiếng Việt (câu chưa dịch thì giữ câu gốc).
    public func exportSRT() -> String {
        var out = ""
        var n = 1
        for c in cues where c.state != .skipped {
            out += "\(n)\n\(TimeFormat.srt(c.start)) --> \(TimeFormat.srt(c.end))\n\(c.translation ?? c.source)\n\n"
            n += 1
        }
        return out
    }

    // MARK: - Cache bản dịch

    struct CacheFile: Codable {
        var videoId: String
        var model: String
        var items: [Item]
        struct Item: Codable { var start: Double; var source: String; var translation: String; var premium: Bool }
    }

    /// Tên file cache theo videoId + model.
    public static func cacheURL(dir: URL, videoId: String, model: String) -> URL {
        let safe = { (s: String) in String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }) }
        return dir.appendingPathComponent("translations/\(safe(videoId))__\(safe(model)).json")
    }

    public func saveCache(dir: URL, model: String) {
        let items = cues.compactMap { c -> CacheFile.Item? in
            guard c.isTranslated, let t = c.translation else { return nil }
            return .init(start: c.start, source: c.source, translation: t, premium: c.state == .premium)
        }
        guard !items.isEmpty else { return }
        let url = Self.cacheURL(dir: dir, videoId: videoId, model: model)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(CacheFile(videoId: videoId, model: model, items: items)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Nạp bản dịch đã lưu (khớp theo thời gian bắt đầu + câu gốc). Trả về số câu nạp được.
    @discardableResult
    public func loadCache(dir: URL, model: String) -> Int {
        let url = Self.cacheURL(dir: dir, videoId: videoId, model: model)
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data) else { return 0 }
        var map: [String: CacheFile.Item] = [:]
        for it in file.items { map[Self.key(it.start, it.source)] = it }
        var n = 0
        for i in cues.indices {
            if let it = map[Self.key(cues[i].start, cues[i].source)] {
                cues[i].translation = it.translation
                cues[i].state = it.premium ? .premium : .translated
                n += 1
            }
        }
        return n
    }

    private static func key(_ start: Double, _ source: String) -> String {
        "\(Int((start * 10).rounded()))|\(TextNormalizer.normalize(source))"
    }
}
