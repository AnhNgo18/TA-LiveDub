#if canImport(DubCore)
import DubCore
#endif
import Foundation

/// `LiveDub --remotecheck [IP]`: thử chế độ Máy ngoài không cần giao diện (dò server, dịch một lô, tạo giọng song song).
/// Không có IP thì tự dò mạng nhà.
enum RemoteCheck {
    static func run(_ args: [String]) {
        Task.detached {
            let i = args.firstIndex(of: "--remotecheck")!
            var host = args.count > i + 1 ? args[i + 1] : ""
            if host.isEmpty {
                let t0 = Date()
                let found = RemoteDiscovery.scan()
                print("dò mạng \(ms(t0)) ms: \(found.map { "\($0.ip) (\($0.info["host"] ?? "?"), server \($0.info["version"] ?? "?"))" })")
                guard let f = found.first(where: { $0.ip != "127.0.0.1" }) ?? found.first else { print("✗ không thấy server"); exit(1) }
                host = f.ip
            }
            let session = RemoteSession(app: "TA-LiveDub", version: "check")
            session.use(host)
            do { try session.connectNow(timeout: 4) } catch { print("✗ \(error.localizedDescription)"); exit(1) }
            print("đã kết nối \(session.serverHostName) · server \(session.serverVersion) · chat: \(session.supportsChat)")
            print("bộ dịch: \(session.translatorName) · model \(session.translatorInfo["model"] ?? "?") → khoá cache \(session.cacheKey)")
            for k in RemoteSynth.engines {
                let e = session.engineInfo(k)
                print("giọng \(k): có \(e["available"] ?? "?") · \(session.voices(k).count) giọng · \(e["workers"] ?? "?") luồng")
            }

            // Dịch một lô như khi lồng tiếng (BatchTranslator tự soạn lời dặn, server chạy model).
            let tr = RemoteTranslator(session: session)
            let bt = BatchTranslator(translator: tr)
            let items = ["There is a throne at the center of the world.", "On it sits a man in a metal mask.",
                         "His name is Doctor Doom.", "[Music]", "And he has a plan."].map { BatchTranslator.Item(text: $0, seconds: 2.5) }
            var ok = true
            do {
                let t0 = Date()
                let out = try await bt.translate(items, context: [])
                print("dịch lô \(items.count) câu: \(ms(t0)) ms")
                for (x, y) in zip(items, out) { print("  \(x.text) → \(y ?? "(bỏ)")") }
                ok = out.filter { $0 != nil }.count >= 4
            } catch { print("✗ dịch: \(error.localizedDescription)"); ok = false }

            // Tạo giọng: nhiều câu cùng lúc như prefetch.
            let synth = RemoteSynth(session: session)
            for engine in RemoteSynth.engines {
                synth.engine = engine
                guard synth.isAvailable else { print("giọng \(engine): máy ngoài chưa cài, bỏ qua"); continue }
                let texts = ["Có một ngai vàng ở trung tâm thế giới.", "Trên đó là một người đeo mặt nạ kim loại.",
                             "Tên hắn là Doctor Doom."]
                let t0 = Date()
                let group = DispatchGroup()
                let lock = NSLock()
                var results: [Int: (Double, Int)] = [:]
                for (k, t) in texts.enumerated() {
                    group.enter()
                    let t1 = Date()
                    synth.synthesize(t) { clip in
                        lock.lock(); results[k] = (clip?.duration ?? -1, ms(t1)); lock.unlock()
                        group.leave()
                    }
                }
                group.wait()
                print("giọng \(engine) (\(synth.voiceKey), song song \(synth.parallel)): 3 câu xong sau \(ms(t0)) ms")
                for k in 0..<texts.count {
                    let r = results[k]!
                    print("  câu \(k + 1): \(r.0 < 0 ? "✗ hỏng" : String(format: "%.2f s tiếng", r.0)) sau \(r.1) ms")
                    if r.0 < 0 { ok = false }
                }
            }

            // Huỷ giữa chừng: restart() → câu đang chờ trả nil ngay.
            synth.engine = "vieneu"
            if synth.isAvailable {
                let sem = DispatchSemaphore(value: 0)
                let t0 = Date()
                var got: VoiceClip?? = .none
                synth.synthesize("Câu này dài một chút để thử huỷ giữa chừng khi máy ngoài đang tạo giọng đọc.") { c in
                    got = .some(c); sem.signal()
                }
                Thread.sleep(forTimeInterval: 0.3)
                synth.restart()
                sem.wait()
                print("huỷ giữa chừng: trả về \(got! == nil ? "nil (đúng)" : "có tiếng") sau \(ms(t0)) ms")
            }
            session.close()
            print(ok ? "✓ xong" : "✗ có lỗi")
            exit(ok ? 0 : 1)
        }
        RunLoop.main.run()
    }

    static func ms(_ t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
}
