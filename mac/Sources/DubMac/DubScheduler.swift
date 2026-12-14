#if canImport(DubCore)
import DubCore
#endif
import Foundation

/// Đồng hồ phát lồng tiếng theo vị trí video: tới `start` của câu thì phát giọng đã tổng hợp sẵn,
/// co giãn tốc độ cho vừa khe, cắt khi chồng câu sau, xử lý tua / dừng / đổi tốc độ.
final class DubScheduler {
    let clock: DubClock
    let player = ClipPlayer()
    var store: CueStore?

    /// Lấy giọng đã tổng hợp của câu (nil nếu chưa có).
    var clipFor: (Int) -> VoiceClip? = { _ in nil }
    /// Báo đang đọc câu nào (nil = không đọc) — để giao diện tô sáng và (giai đoạn 2) hạ tiếng video gốc.
    var onSpeaking: (Int?) -> Void = { _ in }
    /// Sắp đọc (khoảng 150 ms trước câu kế tiếp đã có giọng) — để hạ tiếng video gốc trước.
    var onWillSpeak: () -> Void = {}
    /// Báo khi tua (để bên dịch/tổng hợp ưu tiên vị trí mới).
    var onSeek: (Double) -> Void = { _ in }
    /// Ghi nhận lệch giờ: (câu, giờ phải đọc, giờ thực sự ra lệnh phát) — giây video.
    var onStarted: (Int, Double, Double) -> Void = { _, _, _ in }
    /// Câu bị bỏ vì tới lúc đọc mà giọng chưa sẵn sàng.
    var onMissed: (Int) -> Void = { _ in }

    var baseSpeed: Double = 1
    /// Âm lượng giọng (0…2; > 1 là khuếch đại). Đổi giữa câu thì áp dụng ngay cho câu đang đọc.
    var volume: Float = 1 { didSet { if volume != oldValue { player.setVolume(volume) } } }
    var overflow: OverflowPolicy = .trim
    /// Tạm dừng / chạy tiếp video (giai đoạn 2 gửi lệnh qua extension; giai đoạn 1 điều khiển đồng hồ giả).
    var pauseVideo: () -> Void = {}
    var resumeVideo: () -> Void = {}

    private(set) var nextIndex = 0
    private(set) var speaking: Int?
    private var pausedForVoice = false
    private var lastT: Double = 0
    private var lastHost: Double = DubClock.now()
    private var timer: DispatchSourceTimer?
    /// Tới lúc đọc mà giọng chưa có: chờ tối đa chừng này giây (tính theo video) rồi bỏ câu.
    static let maxWait: Double = 1.0
    /// Nhảy giờ quá chừng này giây so với dự kiến → coi là tua.
    static let seekThreshold: Double = 1.5
    /// Hạ tiếng video gốc trước khi đọc chừng này giây.
    static let duckLead: Double = 0.15
    /// Câu trước còn ≤ chừng này giây (thật) là xong → cho đọc nốt, câu sau vào trễ một chút (đọc nhanh hơn để bù)
    /// thay vì cắt ngang giữa chữ.
    static let finishGrace: Double = 0.6
    /// Cắt câu đang đọc thì nhỏ dần trong chừng này giây.
    static let cutFade: Double = 0.15
    /// Đang cho câu trước đọc nốt: câu sau chờ, không bị bỏ vì "trễ".
    private var lettingFinish = false

    init(clock: DubClock) {
        self.clock = clock
    }

    func start() {
        player.warmUp()
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        resync()
    }

    func stopTimer() {
        timer?.cancel()
        timer = nil
        stopVoice()
    }

    /// Tìm lại câu kế tiếp theo vị trí hiện tại (sau khi tua hoặc nạp danh sách mới).
    func resync() {
        let t = clock.time()
        stopVoice()
        nextIndex = store?.index(atOrAfter: t) ?? 0
        // Đang ở giữa câu (đã qua đầu câu quá maxWait) thì bỏ câu đó, đọc từ câu sau.
        if let s = store, nextIndex < s.count, s[nextIndex].start < t - Self.maxWait { nextIndex += 1 }
        lastT = t
        lastHost = DubClock.now()
    }

    func stopVoice() {
        if pausedForVoice { pausedForVoice = false }
        if player.isPlaying { player.stop() }
        setSpeaking(nil)
    }

    private func setSpeaking(_ i: Int?) {
        guard speaking != i else { return }
        speaking = i
        onSpeaking(i)
    }

    private func tick() {
        guard let store else { return }
        let host = DubClock.now()
        let t = clock.time(at: host)
        // Phát hiện tua: giờ nhảy khác hẳn so với dự kiến.
        let expected = lastT + (clock.playing ? (host - lastHost) * clock.rate : 0)
        let jumped = abs(t - expected) > Self.seekThreshold
        lastT = t
        lastHost = host
        if jumped {
            debugLog("scheduler: tua \(TimeFormat.short(expected)) → \(TimeFormat.short(t))")
            resync()
            onSeek(t)
            return
        }
        if !clock.playing {
            // Video dừng thì dừng đọc (trừ khi chính app dừng video để chờ đọc xong).
            if !pausedForVoice, speaking != nil { stopVoice() }
            return
        }

        // Câu đang đọc chồng sang câu sau → đọc nốt nếu sắp xong, không thì nhỏ dần rồi cắt (hoặc dừng video chờ).
        if !player.isPlaying { lettingFinish = false }
        if let i = speaking, player.isPlaying, !lettingFinish, !player.fading {
            let stopAt = DubPlanner.hardStop(cues: store.cues, index: i)
            // Bắt đầu nhỏ dần sớm hơn một chút để tắt hẳn đúng lúc câu sau vào.
            if t >= stopAt - (player.outputLatency + Self.cutFade) * clock.rate {
                switch overflow {
                case .trim:
                    if player.remaining <= Self.finishGrace + Self.cutFade {
                        lettingFinish = true
                        debugLog(String(format: "scheduler: cho câu %d đọc nốt (còn %.2f s)", i, player.remaining))
                        break
                    }
                    debugLog("scheduler: cắt câu \(i) (chồng câu sau)")
                    player.stop(fade: Self.cutFade)
                case .pauseVideo:
                    if !pausedForVoice {
                        pausedForVoice = true
                        pauseVideo()
                        return
                    }
                }
            }
        }

        let lead = player.outputLatency * clock.rate
        // Hạ tiếng video gốc trước khi đọc ~150 ms.
        if !player.isPlaying, let j = (nextIndex..<min(nextIndex + 3, store.count)).first(where: { store[$0].state != .skipped }),
           store[j].start - Self.duckLead * clock.rate <= t, store[j].start + Self.maxWait > t, clipFor(j) != nil {
            onWillSpeak()
        }
        while nextIndex < store.count {
            let cue = store[nextIndex]
            if cue.state == .skipped || (cue.isTranslated && (cue.translation ?? "").isEmpty) { nextIndex += 1; continue }
            if cue.start - lead > t { break }
            // Câu trước đang đọc nốt / đang nhỏ dần: chờ nó xong (không bỏ câu này vì trễ).
            if player.isPlaying, lettingFinish || player.fading { break }
            if let clip = clipFor(nextIndex) {
                play(index: nextIndex, cue: cue, clip: clip, now: t)
                nextIndex += 1
                break
            }
            // Giọng chưa sẵn sàng: chờ một chút, quá thì bỏ câu.
            if t > cue.start + min(Self.maxWait, cue.duration * 0.5) {
                debugLog("scheduler: bỏ câu \(nextIndex) (chưa có giọng)")
                onMissed(nextIndex)
                nextIndex += 1
                continue
            }
            break
        }
    }

    private func play(index i: Int, cue: Cue, clip: VoiceClip, now t: Double) {
        // Khe thời gian tính theo giây thật (video tua nhanh 1,5× thì khe ngắn lại).
        let rate = max(0.25, clock.rate)
        // Khe = tới đầu câu kế tiếp (được đọc tràn sang khoảng lặng sau câu), không chỉ thời lượng câu.
        let stopAt = DubPlanner.hardStop(cues: store?.cues ?? [], index: i)
        let slot = (stopAt.isFinite ? max(cue.duration, stopAt - cue.start) : cue.duration + 1.5) / rate
        // Bắt đầu trễ (câu trước đọc nốt) thì đọc nhanh hơn một chút cho kịp (vẫn trong trần).
        let late = max(0, t - cue.start) / rate
        let speed = DubPlanner.speed(voiceSeconds: clip.duration, slot: max(0.3, slot - late), base: baseSpeed)
        lettingFinish = false
        if player.isPlaying { player.stop() }
        pausedForVoice = false
        onStarted(i, cue.start, t)
        setSpeaking(i)
        player.play(clip, rate: speed, volume: volume) { [weak self] in
            guard let self else { return }
            if self.speaking == i { self.setSpeaking(nil) }
            if self.pausedForVoice {
                self.pausedForVoice = false
                self.resumeVideo()
            }
        }
        debugLog("scheduler: đọc câu \(i) lúc \(String(format: "%.3f", t)) (đặt \(String(format: "%.3f", cue.start))), giọng \(String(format: "%.2f", clip.duration)) s, tốc độ ×\(String(format: "%.2f", speed))")
    }
}
