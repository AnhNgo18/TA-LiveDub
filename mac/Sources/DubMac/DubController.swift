#if canImport(DubCore)
import DubCore
#endif
import AppKit
import Combine
import Foundation

/// Số liệu đổi liên tục (giờ phát ~10 lần/giây, RAM, số câu có giọng). Tách khỏi DubController để chỉ thanh phát
/// vẽ lại theo; nếu để chung thì cả cửa sổ (danh sách hàng trăm câu, bảng cài đặt) vẽ lại 10 lần/giây → tốn ~50% CPU.
@MainActor
final class LiveState: ObservableObject {
    @Published var now: Double = 0
    /// Câu đang ở vị trí phát (đổi khi sang câu khác, không phải mỗi lần đồng hồ nhích).
    @Published var currentIndex: Int?
    @Published var ramFree: Int64 = Memory.availableBytes()
    @Published var voicedAhead = 0
}

/// Trạng thái kết nối máy ngoài cho giao diện (tách riêng: ping đổi mỗi 3 giây, không vẽ lại cả cửa sổ).
@MainActor
final class RemoteLinkState: ObservableObject {
    @Published var state: RemoteSession.State = .off
    /// Dòng trạng thái + màu (ok / bad / warn / caption).
    @Published var text = ""
    @Published var tone = "caption"
    /// "Dịch trên máy ngoài: …" ở mục Dịch.
    @Published var translatorText = ""
    @Published var translatorWarn = false
    /// Đổi khi danh sách giọng máy ngoài đổi (để mục Giọng đọc vẽ lại).
    @Published var voiceSig = ""
    @Published var found: [(ip: String, label: String)] = []
    @Published var scanning = false
}

/// Nối mọi thứ: danh sách câu → dịch theo lô → tổng hợp giọng trước → phát theo đồng hồ.
@MainActor
final class DubController: ObservableObject {
    let live = LiveState()
    let settings = DubSettings()
    let clock = DubClock()
    let scheduler: DubScheduler
    let bridge = BridgeServer()

    /// Nguồn phụ đề đang dùng.
    enum Source { case manual, chrome }
    @Published private(set) var source: Source = .manual
    /// Video YouTube đang lồng tiếng (nil = không có / đã đóng tab).
    @Published private(set) var chromeVideoId: String?
    @Published private(set) var videoURL = ""
    /// Ngôn ngữ phụ đề của video hiện tại (YouTube báo); nil thì dùng cài đặt.
    private var videoLanguage: SourceLanguage?
    var sourceLanguage: SourceLanguage { videoLanguage ?? settings.language }

    let appleVoice = AppleClipSynth()
    /// Trình cài model & giọng đọc.
    let setup = SetupManager()
    @Published var showSetup = false
    @Published private(set) var piperVoice = NeuralBackend(kind: .piper)
    @Published private(set) var vieneuVoice = NeuralBackend(kind: .vieneu)

    // Máy ngoài (TA-LiveSub Server).
    let link = RemoteLinkState()
    let remoteSession = RemoteSession(
        app: "TA-LiveDub", version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
    private(set) lazy var remoteSynth = RemoteSynth(session: remoteSession)
    private var linkSig = ""
    /// Lượt dịch đang chạy dùng bộ dịch máy ngoài (không phải dịch tạm trên máy này).
    private var translatingRemote = false
    var remoteMode: Bool { settings.useRemote }

    // Trạng thái cho giao diện
    @Published private(set) var title = ""
    @Published private(set) var cues: [Cue] = []
    @Published private(set) var translatedCount = 0
    @Published private(set) var premiumCount = 0
    @Published private(set) var speakingIndex: Int?
    var now: Double {
        get { live.now }
        set { if live.now != newValue { live.now = newValue } }
    }
    @Published private(set) var playing = false
    @Published private(set) var rate: Double = 1
    @Published var status = "Mở YouTube trong Chrome và bấm \"Lồng tiếng video này\" trong extension, hoặc dán phụ đề SRT để thử." {
        didSet { if source == .chrome, status != oldValue { bridge.send("status", ["text": status]) } }
    }
    @Published private(set) var isTranslating = false
    @Published private(set) var lagText = ""

    private(set) var store: CueStore?
    private var clips: [Int: (key: String, clip: VoiceClip)] = [:]
    /// Câu đang chờ giọng → lúc gửi. Giọng trên máy: một câu một lúc; máy ngoài: bằng số luồng giọng của server.
    private var synthBusy: [Int: Date] = [:]
    private var synthInFlight: Int? { synthBusy.keys.min() }
    private var translateTask: Task<Void, Never>?
    private var generation = 0
    private var uiTimer: Timer?
    private var sinks: Set<AnyCancellable> = []
    private var filter: WordFilter?
    /// Lệch giờ bắt đầu đọc (giây, gồm ước lượng độ trễ loa).
    private(set) var lags: [Double] = []
    private(set) var missed = 0

    /// Tự cộng thêm vào lag mỗi câu (gọi từ tự kiểm tra để đo tiếng thật).
    var onCueStarted: ((Int, Double, Double) -> Void)?

    var duration: Double { max(cues.last?.end ?? 0, 1) }

    init() {
        scheduler = DubScheduler(clock: clock)
        scheduler.clipFor = { [weak self] i in self?.validClip(i) }
        scheduler.onSpeaking = { [weak self] i in
            self?.speakingIndex = i
            self?.speakingChanged(i)
        }
        scheduler.onWillSpeak = { [weak self] in self?.duck() }
        scheduler.onSeek = { [weak self] _ in self?.prefetch() }
        scheduler.onStarted = { [weak self] i, planned, actual in
            guard let self else { return }
            let lag = (actual - planned) / max(0.25, self.clock.rate) + self.scheduler.player.outputLatency
            self.lags.append(lag)
            self.updateLagText()
            self.onCueStarted?(i, planned, actual)
            self.prefetch()
        }
        scheduler.onMissed = { [weak self] _ in
            self?.missed += 1
            self?.updateLagText()
        }
        scheduler.pauseVideo = { [weak self] in
            guard let self else { return }
            if self.source == .chrome { self.commandVideo(play: false) }
            self.clock.pause(); self.syncClockState()
        }
        scheduler.resumeVideo = { [weak self] in
            guard let self else { return }
            if self.source == .chrome { self.commandVideo(play: true) }
            self.clock.play(); self.syncClockState()
        }
        setUpBridge()
        remoteSession.onState = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.linkStateChanged() } }
        }
        applySettings()
        settings.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] in self?.applySettings() }
            .store(in: &sinks)
        scheduler.start()
        setup.onChanged = { [weak self] in self?.setupChanged() }
        // Máy chưa có model dịch nào (lần đầu mở trên máy bạn bè) → mở trang cài đặt.
        if settings.tier == .fast && !setup.hasAnyModel { showSetup = true }
        if !LlamaServer.isInstalled(settings.localModel),
           let m = LocalModel.allCases.first(where: { LlamaServer.isInstalled($0) }) { settings.localModel = m }
        warmUpTranslator()
        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.uiTick() }
        }
    }

    // MARK: - Cài đặt

    private var lastVoiceKey = ""
    private var lastTranslateKey = ""

    func applySettings() {
        piperVoice.voice = piperVoice.voices.first { $0.id == settings.piperVoiceID } ?? piperVoice.voices.first
        vieneuVoice.voice = vieneuVoice.voices.first { $0.id == settings.vieneuVoiceID } ?? vieneuVoice.voices.first
        appleVoice.voiceIdentifier = settings.appleVoiceID.isEmpty ? nil : settings.appleVoiceID
        remoteSynth.engine = RemoteSynth.engines.contains(settings.remoteEngine) ? settings.remoteEngine : "vieneu"
        remoteSynth.wantedVoice = settings.remoteVoice
        remoteSession.use(settings.useRemote ? settings.remoteHost : nil)
        scheduler.baseSpeed = settings.speed
        scheduler.volume = Float(settings.volume)
        // Đang hạ tiếng video gốc mà người dùng kéo thanh → áp dụng ngay (trước đây chỉ áp dụng ở lần hạ tiếng sau,
        // video nói liên tục thì gần như không bao giờ → kéo thanh "không có tác dụng").
        if ducked, sentDuckVolume != settings.duckVolume {
            sentDuckVolume = settings.duckVolume
            bridge.send("duck", ["volume": settings.duckVolume])
        }
        scheduler.overflow = settings.overflow
        filter = settings.liveFilter ? WordFilter() : nil
        let vk = currentSynth.voiceKey + "|\(settings.liveFilter)"
        if vk != lastVoiceKey {
            lastVoiceKey = vk
            clips.removeAll()
            prefetch()
        }
        let tk = "\(settings.compute)|\(settings.cacheModelKey)|\(settings.language.rawValue)|\(settings.names)|\(settings.liveFilter)"
        if tk != lastTranslateKey {
            let first = lastTranslateKey.isEmpty
            lastTranslateKey = tk
            if !first {
                // Dịch bằng máy khác → tắt model trên máy này cho nhẹ RAM.
                if settings.tier == .lan || settings.useRemote { LlamaServer.shared.stop() }
                warmUpTranslator()
                if store != nil { status = "Đổi cách dịch: bấm \"Dịch lại\" để dịch lại bằng cài đặt mới." }
            }
        }
    }

    var currentSynth: ClipSynthesizer {
        if settings.useRemote {
            if settings.remoteEngine == "apple" { return appleVoice }   // giọng Apple chỉ có trên máy này
            if remoteSynth.isAvailable { return remoteSynth }
            // chưa / mất kết nối máy ngoài: tạm đọc bằng giọng trên máy này (như dưới)
        }
        switch settings.voiceEngine {
        case .piper where piperVoice.isAvailable: return piperVoice
        case .vieneu where vieneuVoice.isAvailable: return vieneuVoice
        default: return appleVoice
        }
    }

    /// Vừa cài xong một mục: nạp lại giọng, chọn model đã có nếu model đang chọn chưa cài.
    private func setupChanged() {
        reloadVoices()
        if !LlamaServer.isInstalled(settings.localModel),
           let m = LocalModel.allCases.first(where: { LlamaServer.isInstalled($0) }) {
            settings.localModel = m
        } else {
            warmUpTranslator()
        }
        if settings.voiceEngine == .apple {
            if piperVoice.isAvailable { settings.voiceEngine = .piper }
            else if vieneuVoice.isAvailable { settings.voiceEngine = .vieneu }
        }
    }

    func reloadVoices() {
        piperVoice = NeuralBackend(kind: .piper)
        vieneuVoice = NeuralBackend(kind: .vieneu)
        lastVoiceKey = ""
        applySettings()
    }

    // MARK: - Nạp phụ đề

    @discardableResult
    func load(text: String, title: String) -> Bool {
        let parsed = CaptionParser.parse(text)
        guard !parsed.isEmpty else {
            status = "Không đọc được phụ đề. Hãy dán nội dung file .srt (có dòng thời gian dạng 00:00:01,000 --> 00:00:03,000)."
            return false
        }
        if source == .chrome { leaveChrome() }
        videoLanguage = nil
        // videoId của phụ đề dán tay = mã băm nội dung (dán lại đúng file đó thì dùng lại bản dịch đã lưu).
        load(cues: parsed, videoId: "srt-" + String(format: "%08x", Self.fnv(text)), title: title)
        return true
    }

    private func load(cues parsed: [Cue], videoId id: String, title: String) {
        generation += 1
        translateTask?.cancel()
        scheduler.stopVoice()
        clips.removeAll()
        synthFailures.removeAll()
        synthBusy.removeAll()
        lags.removeAll()
        missed = 0
        lagText = ""
        unduck(after: 0)
        let s = CueStore(videoId: id, title: title, cues: parsed)
        let cached = s.loadCache(dir: AppPaths.cache, model: settings.cacheModelKey)
        // Câu chỉ có dấu câu / tiếng động ("،", ".", [Music]) → bỏ ngay, không xếp hàng chờ dịch.
        for k in 0..<s.count where s[k].state == .pending && BatchTranslator.isSoundTag(s[k].source) { s[k].state = .skipped }
        store = s
        scheduler.store = s
        self.title = title
        clock.set(time: 0, playing: false, rate: rate)
        syncClockState()
        scheduler.resync()
        publishCues()
        status = "Đã nạp \(s.count) câu" + (cached > 0 ? ", có sẵn \(cached) câu dịch trong cache." : ".")
        startTranslation()
    }

    static func fnv(_ s: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return h
    }

    func retranslate() {
        guard let store else { return }
        translateTask?.cancel()
        for i in 0..<store.count {
            store[i].translation = nil
            store[i].state = .pending
        }
        clips.removeAll()
        publishCues()
        startTranslation()
    }

    // MARK: - Dịch

    /// Mỗi lần bắt đầu dịch (nạp video, "Dịch lại", tua trong chế độ SRT) có mã riêng: lượt cũ bị huỷ, kết quả muộn bị bỏ.
    private var translateGen = 0

    func startTranslation() {
        translateTask?.cancel()
        translateGen += 1
        let gen = translateGen
        translateTask = Task { [weak self] in await self?.translateLoop(gen: gen) }
    }

    /// Số lô dịch chạy song song (llama-server có 4 khe; 2 lô cùng lúc gần gấp đôi tốc độ trên GPU Apple).
    static let translateWorkers = 2
    /// Câu đang được một luồng dịch xử lý → mã lượt dịch (lượt cũ đang thoát không xoá nhầm câu của lượt mới).
    private var inFlight: [Int: Int] = [:]

    private func translateLoop(gen: Int) async {
        guard let store else { return }
        isTranslating = true
        defer { if gen == translateGen { isTranslating = false } }
        // Mọi câu đã có trong cache → không cần bật model dịch.
        if !(0..<store.count).contains(where: { store[$0].state == .pending && !BatchTranslator.isSoundTag(store[$0].source) }) {
            for i in 0..<store.count where store[i].state == .pending { store[i].state = .skipped }
            publishCues()
            prefetch()
            status = "Đã có đủ bản dịch trong cache (\(store.translatedCount)/\(store.count) câu)."
            return
        }
        let translator: Translator
        do {
            if settings.useRemote {
                status = remoteSession.connected ? "Đang dịch trên máy ngoài…" : "Đang kết nối máy ngoài (TA-LiveSub Server)…"
            } else if settings.tier == .fast, !LlamaServer.shared.isReady(settings.localModel) {
                status = "Đang bật model dịch \(settings.localModel.title) (lần đầu mất 5–60 giây)…"
            } else if settings.tier == .lan {
                status = "Đang kết nối LM Studio ở máy khác (lần đầu máy kia nạp model mất vài chục giây)…"
            }
            translator = try await makeTranslator()
        } catch {
            status = "Không bật được bộ dịch: \(error.localizedDescription)"
            return
        }
        guard gen == translateGen, !Task.isCancelled else { return }
        let bt = BatchTranslator(translator: translator, source: sourceLanguage,
                                 names: settings.nameList, safe: settings.liveFilter)
        let started = Date()
        await withTaskGroup(of: Void.self) { group in
            for w in 0..<Self.translateWorkers {
                group.addTask { [weak self] in await self?.translateWorker(gen: gen, bt: bt, worker: w) }
            }
        }
        if gen == translateGen, !Task.isCancelled {
            status = "Đã dịch xong \(store.translatedCount)/\(store.count) câu trong \(String(format: "%.1f", Date().timeIntervalSince(started))) s."
        }
    }

    /// Video Chrome: chỉ dịch trước tối đa chừng này giây (giờ video) so với chỗ đang xem. Dịch xa hơn thì model dịch
    /// giành CPU/GPU với bộ tạo giọng (VieNeu chậm đi ~1,5 lần) → giọng không kịp, video phải dừng chờ.
    static let translateAhead: Double = 90

    enum NextBatch { case batch([Int]), wait, done }

    /// Chọn lô kế tiếp chưa ai dịch: ưu tiên từ vị trí đang xem trở đi, xong thì quay lại câu phía trước.
    private func nextBatch(_ store: CueStore) -> NextBatch {
        let open = { (k: Int) in store[k].state == .pending && self.inFlight[k] != self.translateGen }
        let t = clock.time()
        let from = store.index(atOrAfter: t)
        guard let i = (from..<store.count).first(where: open) ?? (0..<from).first(where: open) else {
            return (0..<store.count).contains { store[$0].state == .pending } ? .wait : .done
        }
        // Lồng tiếng Chrome, model chạy trên máy này: đã dịch đủ xa phía trước (hoặc chỉ còn câu phía sau chỗ đang xem)
        // → nghỉ, nhường máy cho giọng đọc và đỡ nóng máy.
        // Model ở máy khác (LM Studio qua mạng, TA-LiveSub Server) không tốn sức máy này → dịch luôn cả video.
        let far = settings.tier == .lan || translatingRemote
        if source == .chrome, !far, i < from || store[i].start > t + Self.translateAhead { return .wait }
        // Ngay trước câu này chưa có bản dịch (mới mở video / vừa tua) → lô nhỏ 4 câu để nghe được sớm.
        let fresh = i >= from && (i == from || !store[i - 1].isTranslated)
        let size = fresh ? 4 : BatchTranslator.batchSize
        var batch: [Int] = []
        var j = i
        while j < store.count, open(j), batch.count < size {
            batch.append(j)
            j += 1
        }
        return .batch(batch)
    }

    private func translateWorker(gen: Int, bt: BatchTranslator, worker: Int) async {
        let modelKey = settings.cacheModelKey
        var failures = 0
        while !Task.isCancelled, gen == translateGen, let store {
            let batch: [Int]
            switch nextBatch(store) {
            case .done: return
            case .wait:
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            case .batch(let b): batch = b
            }
            batch.forEach { inFlight[$0] = gen }
            defer { for k in batch where inFlight[k] == gen { inFlight[k] = nil } }
            let i = batch[0]
            let context = (0..<i).reversed().lazy.filter { store[$0].isTranslated }.prefix(BatchTranslator.contextSize)
                .reversed().map { (store[$0].source, store[$0].translation ?? "") }
            // Thời gian để đọc = tới đầu câu kế tiếp (được tràn sang khoảng lặng), tối đa thời lượng câu + 1,5 s.
            let items = batch.map { k -> BatchTranslator.Item in
                let next = k + 1 < store.count ? store[k + 1].start : store[k].end + 1.5
                let avail = min(max(store[k].duration, next - store[k].start), store[k].duration + 1.5)
                return BatchTranslator.Item(text: store[k].source, seconds: avail)
            }
            status = "Đang dịch câu \(i + 1)–\(batch.last! + 1) / \(store.count)…"
            do {
                let t0 = Date()
                let out = try await bt.translate(items, context: Array(context))
                guard gen == translateGen, !Task.isCancelled else { return }
                debugLog("dịch[\(worker)]: lô \(batch.count) câu (từ câu \(i)) trong \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
                for (k, idx) in batch.enumerated() {
                    if let t = out[k] {
                        store[idx].translation = t
                        store[idx].state = .translated
                    } else {
                        store[idx].translation = nil
                        store[idx].state = .skipped
                    }
                }
                failures = 0
                store.saveCache(dir: AppPaths.cache, model: modelKey)
                publishCues()
                prefetch()
            } catch {
                guard gen == translateGen, !Task.isCancelled else { return }
                failures += 1
                status = "Lỗi dịch: \(error.localizedDescription)"
                if failures >= 3 {
                    // Bỏ lô lỗi để không kẹt cả video.
                    for idx in batch { store[idx].state = .skipped }
                    publishCues()
                    failures = 0
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// Bật sẵn model dịch khi mở app (máy đủ RAM), để lúc bấm lồng tiếng không phải chờ nạp model.
    /// Bộ dịch cho lượt dịch này. Máy ngoài: nối ngay; không nối được mà máy này có model → tạm dịch trên máy này.
    private func makeTranslator() async throws -> Translator {
        translatingRemote = false
        guard settings.useRemote else { return try await settings.makeTranslator() }
        let session = remoteSession
        if !session.connected {
            do {
                try await Task.detached { try session.connectNow(timeout: 4) }.value
            } catch {
                let m = settings.localModel
                guard LlamaServer.isInstalled(m) else {
                    throw TranslatorError.server("\(error.localizedDescription). Mở TA-LiveSub Server trên máy ngoài.")
                }
                debugLog("máy ngoài: \(error.localizedDescription) → tạm dịch trên máy này")
                status = "\(error.localizedDescription) → tạm dịch trên máy này (\(m.title))."
                try await LlamaServer.shared.ensureRunning(m)
                return OpenAICompatibleTranslator(baseURL: LlamaServer.baseURL, apiKey: nil, model: "local", disableReasoning: true)
            }
        }
        guard session.supportsChat else {
            throw TranslatorError.server("TA-LiveSub Server trên máy ngoài là bản \(session.serverVersion.isEmpty ? "cũ" : session.serverVersion): "
                                         + "cài bản 1.2 trở lên để TA-LiveDub dịch được.")
        }
        translatingRemote = true
        status = "Đang dịch trên máy ngoài…"
        return RemoteTranslator(session: session)
    }

    func warmUpTranslator() {
        guard settings.tier == .fast, !settings.useRemote else { return }   // máy ngoài: server tự nạp sẵn model
        let m = settings.localModel
        guard LlamaServer.isInstalled(m), Memory.availableBytes() > m.ramBytes else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let t = try await self.settings.makeTranslator()
                // Một câu ngắn để model nạp hẳn vào GPU.
                _ = try? await t.complete(system: "Reply with OK.", user: "OK", maxTokens: 4, maxSeconds: 30)
                debugLog("llama: đã bật sẵn \(m.title)")
            } catch {
                debugLog("llama: không bật sẵn được: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Tổng hợp giọng trước

    /// Số câu kế tiếp luôn có sẵn giọng.
    static let prefetchCount = 5

    private func speechText(_ cue: Cue) -> String? {
        guard cue.isTranslated, let t = cue.translation, !t.isEmpty else { return nil }
        var s = filter?.forSpeech(t) ?? t
        // Ký hiệu đổi người nói (">>", "»") còn sót trong bản dịch / cache cũ: không đọc thành tiếng.
        s = s.replacingOccurrences(of: "[<>«»]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
    }

    private func clipKey(_ cue: Cue) -> String? {
        speechText(cue).map { "\(currentSynth.voiceKey)|\($0)" }
    }

    func validClip(_ i: Int) -> VoiceClip? {
        guard let store, i < store.count, let key = clipKey(store[i]), let c = clips[i], c.key == key else { return nil }
        return c.clip
    }

    /// Số lần tổng hợp hỏng của từng câu: hỏng 2 lần thì bỏ câu đó, không thử mãi một câu.
    private var synthFailures: [Int: Int] = [:]

    /// Câu không cần / không thể có giọng: bị bỏ, dịch ra rỗng, tổng hợp hỏng mãi, hoặc đã trôi qua mà chưa dịch
    /// (bộ dịch không quay lại câu đã qua → chờ nó là kẹt mãi: giọng dừng, video dừng chờ giọng).
    private func noVoiceNeeded(_ k: Int, _ store: CueStore, now t: Double) -> Bool {
        let cue = store[k]
        if cue.state == .skipped { return true }
        if cue.isTranslated { return speechText(cue) == nil || (synthFailures[k] ?? 0) >= 2 }
        // Chưa dịch: bộ dịch chỉ làm từ câu đang chiếu trở đi (store.index(atOrAfter: t)), câu trước đó là đã qua.
        return cue.start < t - 0.3 || cue.end <= t
    }

    func prefetch() {
        guard let store else { return }
        let synth = currentSynth
        // Giọng trên máy: một câu một lúc (như 1.4.8). Máy ngoài: bằng số luồng giọng của server (câu sau làm song song).
        let limit = (synth as? RemoteSynth)?.parallel ?? 1
        if let oldest = synthBusy.min(by: { $0.value < $1.value }) {
            // Bộ giọng không trả lời quá 60 s (treo lúc khởi động / giữa câu) → tắt nó, câu đó tính là hỏng.
            if Date().timeIntervalSince(oldest.value) > 60 {
                debugLog("voice: câu \(oldest.key) chờ giọng quá 60 s → khởi động lại bộ giọng")
                for k in synthBusy.keys { synthBusy[k] = Date() }
                synth.restart()
            }
            if synthBusy.count >= limit { return }
        }
        let t = clock.time()
        let from = scheduler.nextIndex
        // Bỏ giọng của các câu đã qua để đỡ tốn RAM.
        for k in clips.keys where k < from - 2 { clips.removeValue(forKey: k) }
        var ready = 0
        var i = from
        var looked = 0
        while i < store.count, looked < Self.prefetchCount {
            let cue = store[i]
            if noVoiceNeeded(i, store, now: t) { i += 1; continue }
            looked += 1
            guard let key = clipKey(cue), let text = speechText(cue) else { break }   // chưa dịch: chờ
            if clips[i]?.key == key { ready += 1; i += 1; continue }
            if synthBusy[i] != nil { i += 1; continue }   // đang chờ giọng câu này: xét câu sau
            synthBusy[i] = Date()
            let gen = generation
            let idx = i
            synth.synthesize(text) { [weak self] clip in
                guard let self else { return }
                guard gen == self.generation else { return }   // đã nạp phụ đề khác: synthBusy đã xoá lúc nạp
                self.synthBusy[idx] = nil
                if let clip { self.clips[idx] = (key, clip); self.synthFailures[idx] = nil }
                else {
                    self.synthFailures[idx, default: 0] += 1
                    debugLog("voice: câu \(idx) tổng hợp hỏng (lần \(self.synthFailures[idx]!))")
                }
                self.prefetch()
            }
            if synthBusy.count >= limit { break }
            i += 1
        }
        if live.voicedAhead != ready { live.voicedAhead = ready }
    }

    // MARK: - Điều khiển "video giả"

    func togglePlay() {
        if source == .chrome { commandVideo(play: !clock.playing); return }
        if clock.playing { clock.pause() } else {
            if clock.time() >= duration { clock.seek(0); scheduler.resync() }
            clock.play()
        }
        syncClockState()
    }

    func seek(_ t: Double) {
        if source == .chrome { bridge.send("seek", ["time": max(0, t)]); return }
        clock.seek(min(max(0, t), duration))
        scheduler.resync()
        syncClockState()
        prefetch()
        // Dịch ưu tiên vị trí mới.
        if isTranslating { startTranslation() }
    }

    func setRate(_ r: Double) {
        if source == .chrome { bridge.send("rate", ["rate": r]); return }
        clock.setRate(r)
        rate = r
    }

    private func syncClockState() {
        playing = clock.playing
        now = clock.time()
    }

    private func uiTick() {
        let t = clock.time()
        if source == .manual, clock.playing, t >= duration + 1 {
            clock.pause()
            clock.seek(duration)
        }
        // Extension im quá 2 giây (tab bị treo / đóng ngang) → coi như video dừng.
        if source == .chrome, clock.playing, Date().timeIntervalSince(bridge.lastStateAt ?? .distantPast) > 2 {
            clock.pause()
        }
        checkHold()
        if abs(t - now) > 0.04 { now = t }
        if playing != clock.playing { playing = clock.playing }
        if Int(Date().timeIntervalSince1970 * 10) % 20 == 0 { live.ramFree = Memory.availableBytes() }
        let cur = store?.cue(at: t)?.id
        if live.currentIndex != cur { live.currentIndex = cur }
        prefetch()
    }

    // MARK: - Khác

    /// Bấm vào câu: đọc thử ngay (dừng video giả).
    func preview(_ i: Int) {
        guard let store, i < store.count else { return }
        if source == .chrome {
            // Tua video tới ngay trước câu đó rồi phát: giọng tự đọc đúng lúc.
            bridge.send("seek", ["time": max(0, store[i].start - 0.5)])
            commandVideo(play: true)
            return
        }
        if clock.playing { clock.pause(); syncClockState() }
        clock.seek(store[i].start)
        scheduler.resync()
        syncClockState()
        let cue = store[i]
        guard let text = speechText(cue) else { status = "Câu này chưa dịch xong."; return }
        let play = { [weak self] (clip: VoiceClip) in
            guard let self else { return }
            self.speakingIndex = i
            self.scheduler.player.play(clip, rate: self.settings.speed, volume: Float(self.settings.volume)) {
                if self.speakingIndex == i { self.speakingIndex = nil }
            }
        }
        if let c = validClip(i) { play(c); return }
        currentSynth.synthesize(text) { clip in if let clip { play(clip) } }
    }

    func exportSRT() {
        guard let store else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (title.isEmpty ? "phu-de" : title) + ".vi.srt"
        panel.allowedContentTypes = [.init(filenameExtension: "srt")!]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.exportSRT().write(to: url, atomically: true, encoding: .utf8)
            status = "Đã lưu phụ đề tiếng Việt: \(url.lastPathComponent)"
        } catch {
            status = "Không lưu được: \(error.localizedDescription)"
        }
    }

    func displayText(_ cue: Cue) -> String? {
        guard let t = cue.translation else { return nil }
        return filter?.mask(t) ?? t
    }

    private func publishCues() {
        guard let store else { cues = []; return }
        cues = store.cues
        translatedCount = store.translatedCount
        premiumCount = store.premiumCount
    }

    private func updateLagText() {
        guard !lags.isEmpty || missed > 0 else { lagText = ""; return }
        let abs = lags.map { Swift.abs($0) }
        let mean = abs.isEmpty ? 0 : abs.reduce(0, +) / Double(abs.count)
        lagText = String(format: "Lệch giờ đọc: TB %.0f ms · tối đa %.0f ms · %d câu", mean * 1000, (abs.max() ?? 0) * 1000, lags.count)
            + (missed > 0 ? " · bỏ \(missed) câu" : "")
    }

    func shutdown() {
        translateTask?.cancel()
        unduck(after: 0)
        LlamaServer.shared.stop()
        remoteSynth.restart()
        remoteSession.close()
    }

    // MARK: - Máy ngoài (TA-LiveSub Server)

    /// Gọi trên main mỗi khi kết nối đổi trạng thái / có thông tin server mới (≈ 3 giây một lần khi đang kết nối).
    private func linkStateChanged() {
        let session = remoteSession
        if link.state != session.state { link.state = session.state }
        if session.connected, !session.welcome.isEmpty, settings.remoteCacheKey != session.cacheKey {
            settings.remoteCacheKey = session.cacheKey   // nhớ model server dùng → lần sau mở app khoá cache đúng ngay
        }
        let sig = session.signature
        if sig != linkSig, settings.useRemote {
            linkSig = sig
            applySettings()   // giọng / bộ dịch máy ngoài vừa có hoặc vừa mất → chọn lại, làm lại giọng
        }
        paintLink()
    }

    /// Cập nhật chữ trạng thái máy ngoài cho giao diện.
    func paintLink() {
        let session = remoteSession, s = settings
        let t = session.translatorInfo
        let name = t["name"] as? String ?? "?", state = t["state"] as? String ?? ""
        var text: String, tone: String
        if s.remoteHost.isEmpty {
            (text, tone) = ("Nhập IP máy chạy TA-LiveSub Server, hoặc bấm Tìm máy.", "caption")
        } else if session.connected {
            let ping = session.pingMs.map { $0 >= 1 ? String(format: " · phản hồi %.0f ms", $0) : " · phản hồi <1 ms" } ?? ""
            let voices = RemoteSynth.engines.map { k -> String in
                let e = session.engineInfo(k)
                return "\(e["name"] as? String ?? k) \((e["available"] as? Bool ?? false) ? "✓" : "✗ chưa cài")"
            }.joined(separator: ", ")
            let hostName = session.serverHostName.isEmpty ? s.remoteHost : session.serverHostName
            text = "● Đã kết nối \(hostName) (\(s.remoteHost))\(ping)\nDịch: \(name)\(state.isEmpty ? "" : " · " + state)\nGiọng: \(voices)"
            tone = "ok"
            if !session.supportsChat {
                text += "\n⚠ Server bản \(session.serverVersion.isEmpty ? "cũ" : session.serverVersion): cài TA-LiveSub Server 1.2 trở lên trên máy đó để TA-LiveDub dịch được."
                tone = "warn"
            }
        } else if !session.lastError.isEmpty {
            (text, tone) = ("● \(session.lastError). Đang thử nối lại…", "bad")
        } else {
            (text, tone) = ("Đang kết nối \(s.remoteHost)…", "caption")
        }
        if link.text != text { link.text = text }
        if link.tone != tone { link.tone = tone }
        let trans: String, warn: Bool
        if session.connected {
            warn = !(t["installed"] as? Bool ?? true) || state.hasPrefix("Lỗi") || !session.supportsChat
            trans = "Dịch trên máy ngoài: \(name)" + (state.isEmpty ? "" : " · \(state)")
                + (warn ? "" : "\nĐổi bộ dịch trong cửa sổ TA-LiveSub Server trên máy đó.")
        } else {
            (trans, warn) = ("Dịch trên máy ngoài (chưa kết nối).", true)
        }
        if link.translatorText != trans { link.translatorText = trans }
        if link.translatorWarn != warn { link.translatorWarn = warn }
        let vsig = "\(session.connected)|\(RemoteSynth.engines.map { "\($0):\(session.voices($0).map(\.id))" })"
        if link.voiceSig != vsig { link.voiceSig = vsig }
    }

    /// Nút "Tìm máy": dò TA-LiveSub Server trong mạng nhà; chưa có địa chỉ (hoặc địa chỉ cũ không thấy) thì tự chọn.
    func scanRemote() {
        guard !link.scanning else { return }
        link.scanning = true
        if !remoteSession.connected { link.text = "Đang dò máy chạy TA-LiveSub Server trong mạng nhà (vài giây)…"; link.tone = "caption" }
        Task.detached {
            let found = RemoteDiscovery.scan()
            await MainActor.run {
                self.link.scanning = false
                self.link.found = found.map { f in
                    let name = f.ip == "127.0.0.1" ? "Máy này" : (f.info["host"] as? String ?? f.ip)
                    return (f.ip, "\(name) (\(f.ip)) · server \(f.info["version"] as? String ?? "?")")
                }
                if !found.isEmpty, !found.contains(where: { $0.ip == self.settings.remoteHost }) {
                    self.settings.remoteHost = (found.first { $0.ip != "127.0.0.1" } ?? found[0]).ip   // ưu tiên máy khác
                }
                if found.isEmpty, !self.remoteSession.connected {
                    self.link.text = "Không thấy máy nào chạy TA-LiveSub Server. Kiểm tra máy đó đã mở server và cùng mạng nhà, hoặc gõ thẳng IP máy đó vào ô Địa chỉ."
                    self.link.tone = "bad"
                } else {
                    self.paintLink()
                }
            }
        }
    }

    // MARK: - Nguồn Chrome (extension)

    private func setUpBridge() {
        bridge.onVideo = { [weak self] v in self?.handleVideo(v) }
        bridge.onState = { [weak self] st in self?.handleState(st) }
        bridge.onGone = { [weak self] id in self?.handleGone(id) }
        bridge.onSettings = { [weak self] j in
            if let v = j["duckVolume"] as? Double { self?.settings.duckVolume = min(max(v, 0), 1) }
        }
        bridge.helloInfo = { [weak self] in
            guard let self else { return [:] }
            return ["version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
                    "duckVolume": self.settings.duckVolume,
                    "videoId": self.chromeVideoId ?? "", "title": self.title,
                    "translated": self.translatedCount, "total": self.cues.count, "status": self.status,
                    "progress": self.progressInfo()]
        }
        bridge.debugInfo = { [weak self] in
            guard let self else { return [:] }
            return ["lags": self.lags, "missed": self.missed, "speaking": self.speakingIndex ?? -1,
                    "now": self.clock.time(), "playing": self.clock.playing, "rate": self.clock.rate,
                    "translated": self.translatedCount, "total": self.cues.count, "videoId": self.chromeVideoId ?? "",
                    "ducked": self.ducked, "duckCount": self.duckCount,
                    "nextIndex": self.scheduler.nextIndex, "synthInFlight": self.synthInFlight ?? -1,
                    "clips": self.clips.keys.sorted(), "status": self.status,
                    "near": (self.store.map { s in (max(0, s.index(atOrAfter: self.clock.time()) - 5)..<min(s.count, s.index(atOrAfter: self.clock.time()) + 10)).map { k in
                        ["i": k, "start": s[k].start, "state": "\(s[k].state)", "text": s[k].translation ?? ""] as [String: Any] } } ?? []),
                    "cues": self.cues.prefix(400).map { ["start": $0.start, "end": $0.end, "source": $0.source,
                                                         "translation": $0.translation ?? ""] }]
        }
        bridge.start()
        // Tiến trình cho extension (thanh tiến trình trên trình phát YouTube): gửi khi đổi, tối đa 2 lần/giây.
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendProgress() }
        }
    }

    private var progressTimer: Timer?
    private var lastProgress = ""

    /// phase: idle (chưa lồng tiếng) · model (đang bật / kết nối model dịch) · translate (đang dịch)
    ///        · voice (video tạm dừng chờ giọng) · ready (đang lồng tiếng bình thường).
    private func progressInfo() -> [String: Any] {
        guard source == .chrome, let vid = chromeVideoId else { return ["phase": "idle"] }
        var info: [String: Any] = ["videoId": vid, "translated": translatedCount, "total": cues.count,
                                   "voiced": live.voicedAhead, "status": status,
                                   "hold": holdPausedAt != nil]   // true: video phải đứng chờ giọng, chưa cho phát
        if modelLoading {
            info["phase"] = "model"
        } else if holdPausedAt != nil {
            let a = voicedAhead(from: clock.time(), upTo: holdNeed)
            info["phase"] = "voice"; info["voiceReady"] = a.ready; info["voiceNeed"] = max(a.total, 1)
        } else if isTranslating {
            info["phase"] = "translate"
        } else {
            info["phase"] = "ready"
        }
        return info
    }

    private func sendProgress() {
        let info = progressInfo()
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: .sortedKeys),
              let key = String(data: data, encoding: .utf8), key != lastProgress else { return }
        lastProgress = key
        bridge.send("progress", info)
    }

    private func handleVideo(_ v: BridgeServer.VideoPayload) {
        source = .chrome
        videoURL = v.url
        guard !v.cues.isEmpty else {
            leaveChrome()
            source = .chrome
            title = v.title
            status = "Video này không có phụ đề. Nghe âm thanh máy (nguồn B) sẽ có ở giai đoạn 4."
            return
        }
        let lang = SourceLanguage.from(code: v.lang) ?? .other
        let cjk = lang.isCJK
        let cues = v.kind == "asr"
            ? (SentenceMerger.isLineLevel(v.cues, cjk: cjk)
                // Phụ đề tự sinh theo dòng (không có mốc từng từ): ghép lại câu bị YouTube cắt ngang khi xuống dòng.
                ? SentenceMerger.merge(SentenceMerger.splitLines(v.cues, cjk: cjk), cjk: cjk, maxSeconds: 14, maxWords: 32)
                : SentenceMerger.merge(v.cues, cjk: cjk))
            : SentenceMerger.mergeManual(v.cues.enumerated().map { Cue(id: $0.offset, start: $0.element.start,
                                                                       end: $0.element.end, source: $0.element.text) }, cjk: cjk)
        // Cùng video, cùng phụ đề (extension gửi lại khi nối lại): giữ nguyên, không dịch lại.
        if v.videoId == chromeVideoId, let store, store.count == cues.count, videoLanguage == lang { return }
        videoLanguage = lang
        chromeVideoId = v.videoId
        debugLog("bridge: video \(v.videoId) \(v.kind) \(v.lang): \(v.cues.count) mẩu → \(cues.count) câu")
        load(cues: cues, videoId: "yt-\(v.videoId)-\(v.lang)-\(v.kind)", title: v.title)
        startHold = true
        holdPausedAt = nil
        // Vị trí video tới trước khi nạp xong (tab nền chỉ báo ~1 lần/phút) → dùng luôn để dịch đúng chỗ đang xem.
        if let st = bridge.lastState, st.videoId == v.videoId { handleState(st) }
        status = "\(v.kind == "asr" ? "Phụ đề tự sinh" : "Phụ đề"), \(lang.displayName): \(cues.count) câu. " + status
    }

    // Chờ giọng: mới bấm lồng tiếng thì tạm dừng video tới khi vài câu đầu đã dịch + có giọng;
    // đang xem mà câu sắp tới chưa có giọng (vừa tua tới chỗ chưa dịch) thì cũng tạm dừng chờ, không bỏ câu.
    private var startHold = false
    private var holdPausedAt: Date?
    private var holdNeed = 1
    private var holdMark = -1
    private var holdMoved = Date()
    private var lastRepause = Date.distantPast
    private var modelLoading: Bool {
        status.hasPrefix("Đang bật model") || status.hasPrefix("Đang kết nối LM Studio") || status.hasPrefix("Đang kết nối máy ngoài")
    }
    /// Số câu đầu cần sẵn giọng trước khi phát.
    static let startBuffer = 4

    /// Số câu liên tiếp (bỏ qua câu không phải lời thoại) từ vị trí `t` đã có giọng; `total` = số câu còn lại.
    private func voicedAhead(from t: Double, upTo n: Int) -> (ready: Int, total: Int, next: Int?) {
        guard let store else { return (0, 0, nil) }
        var k = store.index(atOrAfter: t)
        // Câu đang chạy dở (đã bắt đầu trước t) thì bộ phát bỏ qua, không đọc → tính từ câu sau.
        while k < store.count, store[k].start < t - 0.3 { k += 1 }
        // Câu bộ phát đã đọc (hoặc đang đọc) thì không cần giọng nữa. Bộ phát vào câu sớm hơn giờ đặt vài trăm ms
        // (bù độ trễ loa), giọng câu đó còn bị xoá khỏi bộ nhớ → không bỏ qua thì chờ mãi một giọng không bao giờ làm lại.
        k = max(k, scheduler.nextIndex)
        var ready = 0, total = 0
        var next: Int?
        while k < store.count, total < n {
            if !noVoiceNeeded(k, store, now: t) {
                if next == nil { next = k }
                total += 1
                if validClip(k) != nil, ready == total - 1 { ready += 1 }
            }
            k += 1
        }
        return (ready, total, next)
    }

    private func checkHold() {
        guard source == .chrome, let store else { return }
        let t = clock.time()
        if let since = holdPausedAt {
            let a = voicedAhead(from: t, upTo: holdNeed)
            // Còn nhích (nạp model, dịch thêm, có thêm giọng) thì cứ chờ. Chỉ khi đứng yên hẳn 2 phút
            // (bộ dịch / giọng đọc hỏng) mới cho phát tiếp, để video không bị treo mãi.
            // Bộ dịch làm câu ở xa (dịch hết video) không tính là "nhích": chỉ tính khi câu đang chờ còn chưa dịch.
            let waitingTranslation = a.next.map { !store[$0].isTranslated } ?? false
            let mark = a.ready * 1_000_000 + (waitingTranslation ? translatedCount : 0)
            if mark != holdMark || modelLoading { holdMark = mark; holdMoved = Date() }
            let stuck = Date().timeIntervalSince(holdMoved) > 120
            if a.ready >= a.total || stuck {
                debugLog("chờ giọng: phát tiếp sau \(Int(Date().timeIntervalSince(since) * 1000)) ms (\(a.ready)/\(a.total) câu\(stuck ? ", đứng yên quá lâu" : ""))")
                holdPausedAt = nil
                startHold = false
                status = stuck ? "Giọng đọc không tiến triển, cho video phát tiếp." : "Bắt đầu lồng tiếng."
                sendProgress()   // báo extension hết chờ trước khi ra lệnh phát
                commandVideo(play: true)
                return
            }
            // Chưa đủ giọng mà người dùng bấm phát → dừng lại, chưa cho phát.
            if clock.playing, Date().timeIntervalSince(since) > 1.5, Date().timeIntervalSince(lastRepause) > 1.0 {
                debugLog("chờ giọng: người dùng bấm phát khi chưa đủ giọng (\(a.ready)/\(a.total)) → dừng lại")
                lastRepause = Date()
                commandVideo(play: false)
            }
            let s = "Đang chuẩn bị giọng đọc \(a.ready)/\(a.total) câu… (video tạm dừng, sẽ tự phát tiếp)"
            if status != s, !modelLoading { status = s }
            return
        }
        guard clock.playing else { return }
        if startHold {
            holdNeed = Self.startBuffer
            let a = voicedAhead(from: t, upTo: holdNeed)
            if a.ready >= a.total { startHold = false; return }
            pauseForVoice()
            return
        }
        // Câu sắp tới (trong 0,8 s) chưa có giọng → chờ câu đó và câu kế.
        let a = voicedAhead(from: t, upTo: 1)
        if let n = a.next, a.ready == 0, store[n].start - t < 0.8 * clock.rate, store[n].start - t > -0.3 {
            holdNeed = 3
            pauseForVoice()
        }
    }

    private func pauseForVoice() {
        debugLog("chờ giọng: tạm dừng video tại \(String(format: "%.1f", clock.time()))")
        commandVideo(play: false)
        holdPausedAt = Date()
        holdMark = -1
        holdMoved = Date()
        status = "Đang chuẩn bị giọng đọc… (video tạm dừng, sẽ tự phát tiếp)"
    }

    /// App vừa ra lệnh phát/dừng video: trong ~1 s, các trạng thái extension gửi trước khi nhận lệnh (còn trên đường truyền)
    /// nói ngược lại → bỏ qua. Không thì đồng hồ bật/tắt liên tục, giọng vừa đọc bị dừng rồi đọc lại ("khậc khậc").
    private var expectPlaying: Bool?
    private var expectUntil = Date.distantPast

    private func commandVideo(play: Bool) {
        bridge.send(play ? "play" : "pause")
        expectPlaying = play
        expectUntil = Date().addingTimeInterval(1.0)
    }

    private func handleState(_ st: BridgeServer.StatePayload) {
        guard source == .chrome, st.videoId == chromeVideoId else { return }
        if let e = expectPlaying {
            if st.playing == e || Date() > expectUntil { expectPlaying = nil } else { return }
        }
        if clock.sync(time: st.time, playing: st.playing, rate: st.rate) {
            playing = clock.playing
            rate = clock.rate
        }
    }

    private func handleGone(_ id: String) {
        guard source == .chrome, id.isEmpty || id == chromeVideoId else { return }
        leaveChrome()
        status = "Đã dừng lồng tiếng (đóng tab hoặc chuyển video)."
    }

    /// Thôi lồng tiếng video Chrome hiện tại (giữ danh sách câu để xem lại).
    private func leaveChrome() {
        generation += 1
        translateGen += 1
        translateTask?.cancel()
        synthBusy.removeAll()
        isTranslating = false
        scheduler.stopVoice()
        scheduler.store = nil
        clock.set(time: clock.time(), playing: false, rate: clock.rate)
        playing = false
        chromeVideoId = nil
        startHold = false
        holdPausedAt = nil
        unduck(after: 0)
        source = .manual
    }

    // MARK: - Hạ tiếng video gốc

    private(set) var ducked = false
    private(set) var duckCount = 0
    private var unduckWork: DispatchWorkItem?

    private func duck() {
        unduckWork?.cancel()
        unduckWork = nil
        guard source == .chrome, !ducked else { return }
        ducked = true
        duckCount += 1
        sentDuckVolume = settings.duckVolume
        bridge.send("duck", ["volume": settings.duckVolume])
    }

    private var sentDuckVolume: Double = -1

    private func unduck(after delay: Double) {
        unduckWork?.cancel()
        guard ducked else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.ducked, self.speakingIndex == nil else { return }
            self.ducked = false
            self.bridge.send("unduck")
        }
        unduckWork = w
        if delay <= 0 { w.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w) }
    }

    private func speakingChanged(_ i: Int?) {
        if i != nil { duck() } else { unduck(after: 0.3) }
    }
}
