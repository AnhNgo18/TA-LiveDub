#if canImport(DubCore)
import DubCore
#endif
import Foundation

/// Tự kiểm tra giai đoạn 1 (không giao diện): nạp SRT → dịch hết → phát theo đồng hồ giả,
/// đo lúc tiếng thật sự ra (nghe trộm bộ trộn âm thanh) so với giờ bắt đầu câu.
///
///   LiveDub --selftest file.srt [--engine piper|vieneu|apple] [--tier fast|premium]
///           [--rate 1.5] [--seek 40:80] [--pause 30:3] [--until 60]
///           [--remote IP [--remote-engine piper|vieneu|apple]] [--silent]
/// --remote: dịch và đọc trên máy ngoài (TA-LiveSub Server). --silent: tắt tiếng ra loa (vẫn đo được lúc tiếng ra).
/// Cài đặt bị đổi trong lúc thử (giọng, mức dịch, tốc độ, máy ngoài) được trả lại như cũ khi xong.
@MainActor
enum SelfTest {
    static var controller: DubController!
    static var pending: (index: Int, planned: Double, host: Double)?
    static var measured: [(Int, Double)] = []
    static let lock = NSLock()

    static func arg(_ args: [String], _ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func say(_ s: String) {
        print(s)
        fflush(stdout)
    }

    /// Cài đặt trước khi thử, trả lại lúc xong (để lần thử không đổi cài đặt của người dùng).
    static var restore: [() -> Void] = []

    static func run(_ args: [String]) {
        guard let path = arg(args, "--selftest"), let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            say("Thiếu file SRT"); exit(2)
        }
        let c = DubController()
        controller = c
        let st = c.settings
        let old = (st.voiceEngine, st.tier, st.speed, st.compute, st.remoteHost, st.remoteEngine)
        restore.append { st.voiceEngine = old.0; st.tier = old.1; st.speed = old.2
                         st.compute = old.3; st.remoteHost = old.4; st.remoteEngine = old.5 }
        if let e = arg(args, "--engine").flatMap(SpeechEngineKind.init(rawValue:)) { c.settings.voiceEngine = e }
        if let t = arg(args, "--tier").flatMap(TranslateTier.init(rawValue:)) { c.settings.tier = t }
        c.settings.speed = 1
        if let host = arg(args, "--remote") {
            c.settings.compute = "remote"
            c.settings.remoteHost = host
            if let e = arg(args, "--remote-engine") { c.settings.remoteEngine = e }
        } else {
            c.settings.compute = "local"
        }
        if args.contains("--silent") { c.scheduler.player.engine.mainMixerNode.outputVolume = 0 }
        c.applySettings()
        if c.settings.useRemote {
            // Chờ kết nối + nhận danh sách giọng máy ngoài (tối đa 5 s) để giọng đúng ngay từ đầu.
            let t0 = Date()
            while !c.remoteSession.connected, Date().timeIntervalSince(t0) < 5 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            say("Máy ngoài: \(c.remoteSession.connected ? "đã kết nối \(c.remoteSession.serverHostName)" : "chưa kết nối") · khoá cache \(c.settings.cacheModelKey)")
        }
        say("Giọng: \(c.currentSynth.voiceKey) · dịch: \(c.settings.useRemote ? "máy ngoài" : c.settings.tier.title) · dữ liệu: \(DataLocation.current().path)")
        guard c.load(text: text, title: URL(fileURLWithPath: path).lastPathComponent) else { say(c.status); exit(2) }
        say("Nạp \(c.cues.count) câu, dài \(TimeFormat.short(c.duration))")
        let t0 = Date()

        // Chờ dịch xong.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            MainActor.assumeIsolated {
                if c.isTranslating || c.translatedCount < c.cues.count && !c.status.hasPrefix("Không") {
                    if c.status.hasPrefix("Lỗi") || c.status.hasPrefix("Không") { say(c.status) }
                    return
                }
                timer.invalidate()
                say("Dịch: \(c.translatedCount)/\(c.cues.count) câu trong \(String(format: "%.1f", Date().timeIntervalSince(t0))) s — \(c.status)")
                for cue in c.cues.prefix(6) { say("  \(TimeFormat.short(cue.start))  \(cue.source)\n          → \(cue.translation ?? "(bỏ)")") }
                startPlayback(args)
            }
        }
    }

    static func startPlayback(_ args: [String]) {
        let c = controller!
        installTap()
        c.onCueStarted = { i, planned, _ in
            lock.lock(); pending = (i, planned, DubClock.now()); lock.unlock()
        }
        if let r = arg(args, "--rate").flatMap(Double.init) { c.setRate(r) }
        let until = arg(args, "--until").flatMap(Double.init) ?? c.duration + 1.5
        // Chờ giọng 3 câu đầu sẵn sàng rồi mới chạy.
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard c.live.voicedAhead >= min(3, c.cues.count) else { return }
                timer.invalidate()
                say("Bắt đầu phát (tốc độ video ×\(c.rate))…")
                c.togglePlay()
                scheduleEvents(args)
                Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
                    MainActor.assumeIsolated {
                        if c.now >= until || (!c.playing && c.now >= c.duration) {
                            t.invalidate()
                            finish()
                        }
                    }
                }
            }
        }
    }

    /// --seek A:B (tới giây A thì tua tới B), --pause A:S (tới giây A dừng S giây).
    static func scheduleEvents(_ args: [String]) {
        let c = controller!
        var seek = arg(args, "--seek")?.split(separator: ":").compactMap { Double($0) }
        var pause = arg(args, "--pause")?.split(separator: ":").compactMap { Double($0) }
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
            MainActor.assumeIsolated {
                if let s = seek, s.count == 2, c.now >= s[0] {
                    say("→ Tua từ \(TimeFormat.short(c.now)) tới \(TimeFormat.short(s[1]))")
                    seek = nil
                    c.clock.seek(s[1])   // tua kiểu "video thật": bộ lịch phải tự phát hiện
                }
                if let p = pause, p.count == 2, c.now >= p[0] {
                    pause = nil
                    say("→ Dừng video \(p[1]) s tại \(TimeFormat.short(c.now))")
                    c.togglePlay()
                    DispatchQueue.main.asyncAfter(deadline: .now() + p[1]) {
                        say("→ Chạy tiếp")
                        c.togglePlay()
                    }
                }
                if seek == nil && pause == nil { t.invalidate() }
            }
        }
    }

    /// Lúc tiếng thật sự ra loa (ClipPlayer tự nghe bộ trộn) so với giờ bắt đầu câu.
    static func installTap() {
        let player = controller.scheduler.player
        let clock = controller.clock
        say(String(format: "Độ trễ loa: %.0f ms · khởi động (tự đo): %.0f ms",
                   player.engine.outputNode.presentationLatency * 1000, player.startDelay * 1000))
        player.onOnset = { host in
            lock.lock(); let p = pending; pending = nil; lock.unlock()
            guard let p else { return }
            let lag = (clock.time(at: host) - p.planned) / max(0.25, clock.rate)
            measured.append((p.index, lag))
            say(String(format: "  câu %2d  đặt %@  lệch %+4.0f ms  (khởi động %.0f ms)", p.index, TimeFormat.short(p.planned),
                       lag * 1000, player.startDelay * 1000))
        }
    }

    static func finish() {
        let c = controller!
        let lags = measured.map { abs($0.1) }
        say("——— KẾT QUẢ ———")
        say("Câu đã đọc (đo được tiếng): \(lags.count) · bỏ vì chưa có giọng: \(c.missed)")
        if !c.lags.isEmpty {   // theo lịch phát (đo được cả khi --silent): lúc bắt đầu đọc so với giờ đặt
            let l = c.lags.map { abs($0) }
            say(String(format: "Theo lịch: %d câu bắt đầu đọc · lệch TB %.0f ms · lớn nhất %.0f ms",
                       l.count, l.reduce(0, +) / Double(l.count) * 1000, (l.max() ?? 0) * 1000))
        }
        if !lags.isEmpty {
            let mean = lags.reduce(0, +) / Double(lags.count)
            let over = lags.filter { $0 > 0.3 }.count
            say(String(format: "Lệch trung bình %.0f ms · lớn nhất %.0f ms · số câu lệch > 300 ms: %d", mean * 1000, (lags.max() ?? 0) * 1000, over))
            say(over == 0 && c.missed == 0 ? "ĐẠT (≤ 0,3 s)" : "CHƯA ĐẠT")
        }
        c.shutdown()
        restore.forEach { $0() }
        exit(0)
    }
}
