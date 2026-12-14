import Foundation

/// Tính tốc độ đọc từng câu cho vừa khe thời gian, và đồng hồ phát theo vị trí video.
public enum DubPlanner {
    /// Trần tốc độ khi đọc nhanh để vừa khe (×1,5 đã bắt đầu nghe sai chữ).
    /// Trần tốc độ đọc: quá ×1,3 giọng nghe vội, khó chịu.
    public static let maxSpeed: Double = 1.3

    /// speed = clamp(dàiGiọng / (end − start + 0.3), base, 1.4).
    /// `voiceSeconds` là độ dài giọng ở tốc độ ×1.
    public static func speed(voiceSeconds: Double, slot: Double, base: Double) -> Double {
        let need = voiceSeconds / max(0.3, slot + 0.3)
        return min(max(need, base), max(base, maxSpeed))
    }

    /// Thời điểm (giây video) mà giọng của câu `i` phải dừng nếu đọc chưa xong:
    /// được tràn sang khoảng lặng phía sau, tới đầu câu kế tiếp thì cắt.
    public static func hardStop(cues: [Cue], index i: Int) -> Double {
        var j = i + 1
        while j < cues.count, cues[j].state == .skipped { j += 1 }
        return j < cues.count ? cues[j].start : .infinity
    }
}

/// Đồng hồ vị trí video: nhận mốc (time, playing, rate) rồi tự cộng giữa hai lần báo.
/// Giai đoạn 1 dùng làm "video giả"; giai đoạn 2 nhận mốc từ extension.
public final class DubClock {
    public private(set) var anchorTime: Double = 0
    public private(set) var anchorHost: Double = DubClock.now()
    public private(set) var playing = false
    public private(set) var rate: Double = 1

    public init() {}

    /// Giây đồng hồ máy (cùng gốc với giờ của hệ thống âm thanh).
    public static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    public func time(at host: Double = DubClock.now()) -> Double {
        playing ? anchorTime + (host - anchorHost) * rate : anchorTime
    }

    public func set(time: Double, playing: Bool, rate: Double, host: Double = DubClock.now()) {
        anchorTime = time
        anchorHost = host
        self.playing = playing
        self.rate = rate
    }

    /// Nhận mốc từ video thật (~4 lần/giây). Lệch nhỏ do đường truyền thì bỏ qua để đồng hồ chạy mượt;
    /// đổi trạng thái phát / tốc độ, hoặc lệch quá `tolerance` (tua, video khựng) thì đặt lại.
    /// Trả về true nếu đã đặt lại.
    @discardableResult
    public func sync(time t: Double, playing p: Bool, rate r: Double, host: Double = DubClock.now(),
                     tolerance: Double = 0.08) -> Bool {
        if p != playing || abs(r - rate) > 0.001 || abs(time(at: host) - t) > tolerance {
            set(time: t, playing: p, rate: r, host: host)
            return true
        }
        return false
    }

    public func play() { set(time: time(), playing: true, rate: rate) }
    public func pause() { set(time: time(), playing: false, rate: rate) }
    public func seek(_ t: Double) { set(time: max(0, t), playing: playing, rate: rate) }
    public func setRate(_ r: Double) { set(time: time(), playing: playing, rate: r) }
}
