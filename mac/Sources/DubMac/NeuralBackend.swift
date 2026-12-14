// Chép từ LiveSub (Sources/LiveSubMac/NeuralBackend.swift). Giữ nguyên giao thức stdin/stdout.
// Đổi: thêm `synthesize()` (tổng hợp trước, chưa phát) cho lồng tiếng theo lịch;
// không chép đè script vào thư mục dữ liệu của TA-LiveSub (chỉ đọc).
#if canImport(DubCore)
import DubCore
#endif
import AVFoundation
import CoreAudio
import Foundation

/// Một giọng neural có thể chọn trong app.
struct NeuralVoice: Identifiable, Hashable {
    let id: String          // khoá lưu trong cài đặt
    let name: String
    let detail: String      // giới tính · vùng · phong cách
    let isMale: Bool
    /// Tham số gửi cho máy chủ giọng đọc (đường dẫn model, speaker id, tên giọng…).
    let request: [String: AnyHashable]
}

enum VoiceCatalog {
    static func piper(data: URL) -> [NeuralVoice] {
        func m(_ f: String) -> String { data.appendingPathComponent("models/piper/\(f)").path }
        return [
            NeuralVoice(id: "csa2", name: "Quang Huy", detail: "Nam · Bắc · nhẹ nhàng", isMale: true,
                        request: ["model": m("vi_VN-csa-v3-medium.onnx"), "speaker_id": 2]),
            NeuralVoice(id: "vais1000", name: "Mai", detail: "Nữ · Bắc · rõ ràng", isMale: false,
                        request: ["model": m("vi_VN-vais1000-medium.onnx")]),
            NeuralVoice(id: "csa0", name: "Ngọc Lan", detail: "Nữ · Bắc · tự nhiên", isMale: false,
                        request: ["model": m("vi_VN-csa-v3-medium.onnx"), "speaker_id": 0]),
            NeuralVoice(id: "csa1", name: "Minh Anh", detail: "Nữ · Bắc · trang trọng", isMale: false,
                        request: ["model": m("vi_VN-csa-v3-medium.onnx"), "speaker_id": 1]),
            NeuralVoice(id: "csa3", name: "Thu Hà", detail: "Nữ · Bắc · thân thiện", isMale: false,
                        request: ["model": m("vi_VN-csa-v3-medium.onnx"), "speaker_id": 3]),
            NeuralVoice(id: "csa4", name: "Yến Nhi", detail: "Nữ · Nam · tươi vui", isMale: false,
                        request: ["model": m("vi_VN-csa-v3-medium.onnx"), "speaker_id": 4]),
        ].filter { FileManager.default.fileExists(atPath: $0.request["model"] as? String ?? "") }
    }

    /// 25 giọng có sẵn của VieNeu-TTS v3 Turbo.
    static let vieneu: [NeuralVoice] = {
        let list: [(String, Bool, String)] = [
            ("Adam bựa", true, "Bắc · tự nhiên"), ("Thiện Minh", true, "Bắc · kể chuyện"),
            ("Hải Đăng", true, "Bắc · tự nhiên"), ("Thiền Tâm Đức", true, "Bắc · kể chuyện"),
            ("Quang Sơn", true, "Trung · tự nhiên"), ("Minh Đức", true, "Bắc · tin tức"),
            ("Phạm Tuyên", true, "Bắc · tự nhiên"), ("Thái Sơn", true, "Nam · kể chuyện"),
            ("Xuân Vĩnh", true, "Bắc · tự nhiên"), ("Thanh Bình", true, "Bắc · kể chuyện"),
            ("Minh Triết", true, "Nam · tin tức"), ("Đức Trí", true, "Nam · đọc truyện"),
            ("Adam", true, "Nam · tự nhiên"), ("Quốc Tuấn", true, "Bắc · tự nhiên"),
            ("Trúc Ly", false, "Bắc · tự nhiên"), ("Mai Anh", false, "Bắc · tin tức"),
            ("Thùy Dung", false, "Nam · tin tức"), ("Ngọc Huyền", false, "Bắc · tự nhiên"),
            ("Ngọc Trân", false, "Trung · tự nhiên"), ("Ngọc Linh", false, "Bắc · kể chuyện"),
            ("Đoan Trang", false, "Bắc · tự nhiên"), ("Thục Đoan", false, "Nam · kể chuyện"),
            ("Mỹ Duyên", false, "Nam · đọc truyện"), ("Quỳnh Anh", false, "Bắc · đọc truyện"),
            ("Kim Thanh", false, "Nam · đọc truyện"),
        ]
        return list.map { name, male, d in
            NeuralVoice(id: name, name: name, detail: "\(male ? "Nam" : "Nữ") · \(d)", isMale: male, request: ["voice": name])
        }
    }()
}

/// Chạy một script Python giọng đọc ở nền (model nạp một lần), gửi từng câu,
/// nhận âm thanh theo từng khối và phát ngay khi khối đầu tiên tới.
final class NeuralBackend: SpeechBackend {
    enum Kind { case piper, vieneu }

    let kind: Kind
    let data: URL
    let voices: [NeuralVoice]
    /// Giọng đang chọn (đặt từ cài đặt).
    var voice: NeuralVoice?

    private let python: URL
    private let script: URL
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private let io: DispatchQueue
    /// Lần cuối nhận được byte từ máy chủ giọng đọc (đọc/ghi có khoá: hàng đợi io ghi, bộ canh đọc).
    private let ioLock = NSLock()
    private var lastIO = CFAbsoluteTimeGetCurrent()
    /// Máy chủ im lặng quá chừng này giây giữa một câu → coi như treo, tắt đi (câu sau tự khởi động lại).
    static let serverTimeout: Double = 30

    private let audio = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()   // đổi tốc độ mà không đổi cao độ (dùng cho VieNeu)
    private var format: AVAudioFormat?
    private var generation = 0   // chỉ dùng trên main thread
    /// Báo "đọc xong" cho câu đang phát (để hàng đợi không bị kẹt khi thiết bị phát thay đổi).
    private var currentFinish: (() -> Void)?
    private var routeObserver: NSObjectProtocol?
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    init(kind: Kind, data given: URL? = nil) {
        // Thư mục có bộ đọc này (riêng của LiveDub, hoặc của TA-LiveSub nếu máy đã cài).
        let data = given ?? DataLocation.voiceRoot(kind) ?? DataLocation.current()
        self.kind = kind
        self.data = data
        switch kind {
        case .piper:
            python = data.appendingPathComponent("tts/venv/bin/python")
            script = data.appendingPathComponent("tts/piper_server.py")
            voices = VoiceCatalog.piper(data: data)
        case .vieneu:
            python = data.appendingPathComponent("tts/vieneu-venv/bin/python")
            script = data.appendingPathComponent("tts/vieneu_server.py")
            voices = VoiceCatalog.vieneu
        }
        io = DispatchQueue(label: "livedub.voice.\(kind)", qos: .userInitiated)
        voice = voices.first
        audio.attach(player)
        audio.attach(pitch)
        // Đổi loa ↔ tai nghe: macOS dừng bộ phát → nối lại theo thiết bị mới, câu sau phát bình thường.
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main
        ) { [weak self] _ in self?.outputDeviceChanged() }
        // AVAudioEngine trên Mac không tự đi theo khi đổi thiết bị phát mặc định → tự theo dõi.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.outputDeviceChanged() }
        defaultOutputListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, listener)
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultOutputAddress, 0, nil, &size, &id)
        return r == noErr && id != 0 ? id : nil
    }

    private func outputDeviceChanged() {
        debugLog("voice: thiết bị phát thay đổi, nối lại (đang đọc dở: \(currentFinish != nil))")
        generation += 1          // bỏ phần còn lại của câu đang đọc dở
        player.stop()
        audio.stop()
        format = nil             // lần phát tới sẽ nối lại theo định dạng thiết bị mới
        if let dev = Self.defaultOutputDevice() {
            do { try audio.outputNode.auAudioUnit.setDeviceID(dev) } catch {
                debugLog("voice: không chuyển được thiết bị phát: \(error)")
            }
        }
        debugLog("voice: giờ phát ra thiết bị \(audio.outputNode.auAudioUnit.deviceID)")
        let finish = currentFinish
        currentFinish = nil
        finish?()
    }

    func restart() {
        debugLog("voice: tắt máy chủ giọng đọc bị treo")
        process?.terminate()
    }

    /// Đã cài đủ (kiểm tra một lần lúc tạo; cài thêm thì app tạo lại bộ giọng). Gọi rất thường xuyên nên không đọc ổ đĩa mỗi lần.
    private(set) lazy var isAvailable: Bool = checkAvailable()

    private func checkAvailable() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: python.path), fm.fileExists(atPath: script.path), !voices.isEmpty else { return false }
        if kind == .vieneu {
            return fm.fileExists(atPath: data.appendingPathComponent("models/hf/hub").path)
        }
        return true
    }

    // MARK: - Tiến trình nền (chạy trên hàng đợi io)

    private func ensureStarted() throws {
        if let process, process.isRunning { return }
        let p = Process()
        p.executableURL = python
        p.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["HF_HOME"] = data.appendingPathComponent("models/hf").path   // model VieNeu nằm trong data
        env["HF_HUB_OFFLINE"] = "1"                                       // không kết nối mạng khi đọc
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"                              // không ghi __pycache__ vào dữ liệu dùng chung
        p.environment = env
        p.currentDirectoryURL = data
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        input = inPipe.fileHandleForWriting
        output = outPipe.fileHandleForReading
        guard readU32() == 1 else {
            process = nil
            throw NSError(domain: "Voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "Không khởi động được giọng đọc"])
        }
    }

    private func touchIO() {
        ioLock.lock(); lastIO = CFAbsoluteTimeGetCurrent(); ioLock.unlock()
    }

    private func readExactly(_ n: Int) -> Data {
        guard let output else { return Data() }
        var data = Data()
        while data.count < n {
            let chunk = output.readData(ofLength: n - data.count)
            if chunk.isEmpty { break }
            touchIO()
            data.append(chunk)
        }
        return data
    }

    /// Máy chủ gửi sai giao thức hoặc đã chết: tắt hẳn, câu sau tự khởi động lại sạch sẽ.
    private func resetServer(_ why: String) {
        debugLog("voice: \(why) → khởi động lại máy chủ giọng đọc")
        process?.terminate()
        process = nil
        input = nil
        output = nil
    }

    private func readU32() -> UInt32? {
        let d = readExactly(4)
        guard d.count == 4 else { return nil }
        return d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
    }

    /// Nạp sẵn model để câu đầu tiên không bị chậm.
    func warmUp() { io.async { try? self.ensureStarted() } }

    // MARK: - Phát âm thanh (main thread)

    private func prepare(sampleRate: Double) -> AVAudioFormat? {
        if format?.sampleRate != sampleRate {
            player.stop()
            audio.stop()
            format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
            guard let f = format else { return nil }
            audio.disconnectNodeOutput(player)
            audio.disconnectNodeOutput(pitch)
            audio.connect(player, to: pitch, format: f)
            audio.connect(pitch, to: audio.mainMixerNode, format: f)
        }
        if !audio.isRunning { try? audio.start() }
        return format
    }

    private func buffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        let dst = buf.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<frames { dst[i] = Float(Int16(littleEndian: src[i])) / 32768 }
        }
        return buf
    }

    func speak(_ text: String, speed: Float, volume: Float, completion: @escaping () -> Void) {
        generation += 1
        let gen = generation
        var req: [String: Any] = ["text": text]
        for (k, v) in voice?.request ?? [:] { req[k] = v }
        // Piper + VieNeu: đọc nhịp tự nhiên, TimePitch đổi tốc độ mà giữ cao độ.
        // (Bản 0.1.0 dùng length_scale cho Piper: ép âm ngắn tới gần mất → nuốt chữ, mà cũng không nhanh lên thật.)
        let playRate: Float = speed
        var finished = false
        let finishOnce = { [weak self] in
            if !finished {
                finished = true
                debugLog("voice: đọc xong \"\(text.prefix(30))\"")
                self?.currentFinish = nil
                completion()
            }
        }
        currentFinish = finishOnce

        io.async {
            guard (try? self.ensureStarted()) != nil,
                  let line = try? JSONSerialization.data(withJSONObject: req) else {
                DispatchQueue.main.async { finishOnce() }
                return
            }
            // Bộ canh chống treo: máy chủ im lặng quá serverTimeout giây giữa câu → tắt nó,
            // readData trả về rỗng, câu này kết thúc và câu sau khởi động lại máy chủ.
            self.touchIO()
            let proc = self.process
            let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            watchdog.schedule(deadline: .now() + 2, repeating: 2)
            watchdog.setEventHandler { [weak self] in
                guard let self else { return }
                self.ioLock.lock()
                let idle = CFAbsoluteTimeGetCurrent() - self.lastIO
                self.ioLock.unlock()
                if idle > Self.serverTimeout, let proc, proc.isRunning {
                    debugLog("voice: máy chủ im lặng \(Int(idle)) s → tắt")
                    proc.terminate()
                }
            }
            watchdog.resume()
            defer { watchdog.cancel() }

            self.input?.write(line + Data("\n".utf8))
            guard let sr = self.readU32(), (4000...192_000).contains(sr) else {
                self.resetServer("sample rate không hợp lệ")
                DispatchQueue.main.async { finishOnce() }
                return
            }
            var scheduled = 0
            var frames = 0
            var broken = false
            // Đọc từng khối âm thanh và phát ngay.
            while true {
                guard let n = self.readU32() else { broken = true; break }
                if n == 0 { break }
                guard n <= 64_000_000 else { broken = true; break }
                let pcm = self.readExactly(Int(n))
                guard pcm.count == Int(n) else { broken = true; break }
                DispatchQueue.main.async {
                    guard gen == self.generation, let f = self.prepare(sampleRate: Double(sr)),
                          let buf = self.buffer(pcm, format: f) else { return }
                    self.pitch.rate = playRate
                    self.player.volume = volume
                    self.player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack, completionHandler: nil)
                    scheduled += 1
                    frames += Int(buf.frameLength)
                    if scheduled == 1 { debugLog("voice: bắt đầu phát ra thiết bị \(self.audio.outputNode.auAudioUnit.deviceID)") }
                    if !self.player.isPlaying { self.player.play() }
                }
            }
            if broken { self.resetServer("lệch giao thức hoặc máy chủ đã dừng") }
            // Hết câu: chờ phát xong khối cuối rồi báo hoàn tất.
            DispatchQueue.main.async {
                guard gen == self.generation, scheduled > 0, let f = self.format,
                      let tail = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1) else { finishOnce(); return }
                tail.frameLength = 1
                self.player.scheduleBuffer(tail, completionCallbackType: .dataPlayedBack) { _ in
                    DispatchQueue.main.async { finishOnce() }
                }
                if !self.player.isPlaying { self.player.play() }
                // Phòng hờ: nếu hệ thống âm thanh không báo phát xong thì vẫn chuyển sang câu sau.
                let seconds = Double(frames) / Double(sr) / Double(max(playRate, 0.5))
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 3) { finishOnce() }
            }
        }
    }

    /// Mã nhận diện giọng (để cache giọng đã tổng hợp theo giọng).
    var voiceKey: String { "\(kind)-\(voice?.id ?? "")" }

    /// Tổng hợp cả câu thành âm thanh mà chưa phát (để làm trước vài câu). `completion` chạy trên main.
    func synthesize(_ text: String, completion: @escaping (VoiceClip?) -> Void) {
        var req: [String: Any] = ["text": text]
        for (k, v) in voice?.request ?? [:] { req[k] = v }
        io.async {
            let started = CFAbsoluteTimeGetCurrent()
            guard (try? self.ensureStarted()) != nil,
                  let line = try? JSONSerialization.data(withJSONObject: req) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.touchIO()
            let proc = self.process
            let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            watchdog.schedule(deadline: .now() + 2, repeating: 2)
            watchdog.setEventHandler { [weak self] in
                guard let self else { return }
                self.ioLock.lock()
                let idle = CFAbsoluteTimeGetCurrent() - self.lastIO
                self.ioLock.unlock()
                if idle > Self.serverTimeout, let proc, proc.isRunning { proc.terminate() }
            }
            watchdog.resume()
            defer { watchdog.cancel() }

            self.input?.write(line + Data("\n".utf8))
            guard let sr = self.readU32(), (4000...192_000).contains(sr) else {
                self.resetServer("sample rate không hợp lệ")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            var pcm = Data()
            var broken = false
            while true {
                guard let n = self.readU32() else { broken = true; break }
                if n == 0 { break }
                guard n <= 64_000_000 else { broken = true; break }
                let chunk = self.readExactly(Int(n))
                guard chunk.count == Int(n) else { broken = true; break }
                pcm.append(chunk)
            }
            if broken { self.resetServer("lệch giao thức hoặc máy chủ đã dừng") }
            let clip = broken || pcm.isEmpty ? nil : VoiceClip(int16: pcm, sampleRate: Double(sr))?.trimmed()
            debugLog("voice: tổng hợp \(String(format: "%.2f", clip?.duration ?? 0)) s giọng trong \(Int((CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")
            DispatchQueue.main.async { completion(clip) }
        }
    }

    func stop() {
        generation += 1
        player.stop()
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let defaultOutputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, defaultOutputListener)
        }
        process?.terminate()
    }
}
