#if canImport(DubCore)
import DubCore
#endif
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// Giọng đọc của một câu đã tổng hợp sẵn (mono, số thực −1…1).
struct VoiceClip {
    /// Định dạng chung của mọi câu, để bộ phát không phải nối lại (gây trễ) khi đổi giọng.
    static let playbackRate: Double = 48_000

    var samples: [Float]
    var sampleRate: Double
    var duration: Double { Double(samples.count) / sampleRate }

    init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    /// PCM int16 little-endian mono (giao thức máy chủ giọng đọc) → chuyển sang 48 kHz.
    init?(int16 pcm: Data, sampleRate: Double) {
        let n = pcm.count / 2
        guard n > 0 else { return nil }
        var f = [Float](repeating: 0, count: n)
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<n { f[i] = Float(Int16(littleEndian: src[i])) / 32768 }
        }
        self.init(samples: f, sampleRate: sampleRate)
        guard let r = resampled() else { return nil }
        self = r
    }

    init?(buffer: AVAudioPCMBuffer) {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate,
                                       channels: 1, interleaved: false) else { return nil }
        var f: [Float] = []
        if buffer.format.commonFormat == .pcmFormatFloat32, let ch = buffer.floatChannelData {
            f = Array(UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
        } else if buffer.format.commonFormat == .pcmFormatInt16, let ch = buffer.int16ChannelData {
            f = UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)).map { Float($0) / 32768 }
        } else {
            return nil
        }
        self.init(samples: f, sampleRate: mono.sampleRate)
    }

    /// Đổi tần số mẫu về 48 kHz.
    func resampled(to rate: Double = VoiceClip.playbackRate) -> VoiceClip? {
        if sampleRate == rate { return self }
        guard let src = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let dst = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: src, to: dst),
              let inBuf = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        inBuf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { inBuf.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let cap = AVAudioFrameCount(Double(samples.count) * rate / sampleRate) + 1024
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        let status = conv.convert(to: outBuf, error: &err) { _, st in
            if fed { st.pointee = .endOfStream; return nil }
            fed = true
            st.pointee = .haveData
            return inBuf
        }
        guard status != .error, err == nil else { return nil }
        let out = Array(UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
        return VoiceClip(samples: out, sampleRate: rate)
    }

    /// Cắt khoảng lặng ở đầu và cuối (giữ đệm 20 ms) để giọng bắt đầu đúng lúc câu bắt đầu.
    func trimmed(threshold: Float = 0.015) -> VoiceClip {
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              let last = samples.lastIndex(where: { abs($0) > threshold }) else { return self }
        let pad = Int(0.02 * sampleRate)
        let a = max(0, first - pad), b = min(samples.count, last + pad)
        var out = Array(samples[a..<b])
        // Vào/ra nhỏ dần (10 ms / 40 ms): cắt ở ngưỡng tiếng nên đầu/cuối câu có thể bắt đầu giữa sóng âm → "tách".
        let fin = min(out.count / 4, Int(0.010 * sampleRate)), fout = min(out.count / 4, Int(0.040 * sampleRate))
        for i in 0..<fin { out[i] *= Float(i) / Float(fin) }
        for i in 0..<fout { out[out.count - 1 - i] *= Float(i) / Float(fout) }
        return VoiceClip(samples: out, sampleRate: sampleRate)
    }
}

/// Nguồn giọng có thể tổng hợp trước (Piper / VieNeu / Apple).
protocol ClipSynthesizer: AnyObject {
    var voiceKey: String { get }
    func synthesize(_ text: String, completion: @escaping (VoiceClip?) -> Void)
    /// Bộ giọng bị treo: tắt tiến trình nền (câu đang làm trả về nil, câu sau tự khởi động lại).
    func restart()
}

extension ClipSynthesizer {
    func restart() {}
}

extension NeuralBackend: ClipSynthesizer {}

/// Giọng Apple (Linh) tổng hợp ra bộ nhớ thay vì đọc ngay.
final class AppleClipSynth: NSObject, ClipSynthesizer, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    var voiceIdentifier: String?
    var voiceKey: String { "apple-\(voiceIdentifier ?? "")" }
    private var queue: [(String, (VoiceClip?) -> Void)] = []
    private var busy = false
    private var parts: [VoiceClip] = []
    private var current: ((VoiceClip?) -> Void)?
    private var token = 0

    override init() {
        super.init()
        synth.delegate = self
    }

    func synthesize(_ text: String, completion: @escaping (VoiceClip?) -> Void) {
        queue.append((text, completion))
        pump()
    }

    private func pump() {
        guard !busy, !queue.isEmpty else { return }
        busy = true
        let (text, completion) = queue.removeFirst()
        parts = []
        current = completion
        token += 1
        let tk = token
        let u = AVSpeechUtterance(string: text)
        u.voice = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? Speaker.vietnameseVoices().first ?? AVSpeechSynthesisVoice(language: "vi-VN")
        synth.write(u) { [weak self] buf in
            guard let pcm = buf as? AVAudioPCMBuffer, pcm.frameLength > 0, let c = VoiceClip(buffer: pcm) else { return }
            DispatchQueue.main.async { if self?.token == tk { self?.parts.append(c) } }
        }
        // Phòng hờ: không có tín hiệu kết thúc.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.token == tk { self?.finish() }
        }
    }

    private func finish() {
        guard let completion = current else { return }
        current = nil
        token += 1
        let all = parts.flatMap(\.samples)
        let clip = parts.first.flatMap { VoiceClip(samples: all, sampleRate: $0.sampleRate).resampled()?.trimmed() }
        parts = []
        completion(all.isEmpty ? nil : clip)
        busy = false
        pump()
    }

    // Apple báo xong qua delegate; chờ thêm chút để các khối âm thanh cuối kịp về.
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let tk = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in if self?.token == tk { self?.finish() } }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        speechSynthesizer(s, didFinish: u)
    }
}

/// Bộ phát câu đã tổng hợp: AVAudioPlayerNode → TimePitch (đổi tốc độ giữ cao độ) → loa.
/// Bộ máy âm thanh chạy liên tục để câu bắt đầu ngay khi được gọi (không mất thời gian khởi động).
final class ClipPlayer {
    let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    /// Bộ giới hạn đỉnh của macOS: tăng âm (> 100%) áp dụng ngay giữa câu, giữ đỉnh dưới mức rè.
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    let format = AVAudioFormat(standardFormatWithSampleRate: VoiceClip.playbackRate, channels: 1)!
    private var generation = 0
    private var currentFinish: (() -> Void)?
    private(set) var isPlaying = false
    private var routeObserver: NSObjectProtocol?
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    /// Thời gian từ lúc ra lệnh phát tới lúc tiếng tới bộ trộn (TimePitch + khởi động player), tự đo và cập nhật.
    private(set) var startDelay: Double = 0.15
    /// Báo lúc tiếng của câu vừa phát thật sự bắt đầu (giờ máy, đã cộng độ trễ loa) — dùng để tự kiểm tra.
    var onOnset: ((Double) -> Void)?
    private let tapLock = NSLock()
    private var awaitingOnset: Double?   // giờ máy lúc ra lệnh phát

    init() {
        engine.attach(player)
        engine.attach(pitch)
        engine.attach(limiter)
        connect()
        installOnsetTap()
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in self?.outputDeviceChanged() }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.outputDeviceChanged() }
        defaultOutputListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, listener)
    }

    private func connect() {
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        applyBoost()
    }

    /// Nghe bộ trộn: khối đầu tiên có tiếng sau lệnh phát → đo độ trễ khởi động thật.
    private func installOnsetTap() {
        let mixer = engine.mainMixerNode
        mixer.removeTap(onBus: 0)
        mixer.installTap(onBus: 0, bufferSize: 256, format: mixer.outputFormat(forBus: 0)) { [weak self] buf, when in
            guard let self else { return }
            self.tapLock.lock()
            guard let cmd = self.awaitingOnset, when.isHostTimeValid, let ch = buf.floatChannelData else {
                self.tapLock.unlock(); return
            }
            let n = Int(buf.frameLength)
            var idx = -1
            for k in 0..<n where abs(ch[0][k]) > 0.02 { idx = k; break }
            let at = AVAudioTime.seconds(forHostTime: when.hostTime) + Double(max(idx, 0)) / buf.format.sampleRate
            guard idx >= 0, at >= cmd - 0.02 else { self.tapLock.unlock(); return }
            self.awaitingOnset = nil
            self.tapLock.unlock()
            let delay = at - cmd
            DispatchQueue.main.async {
                // Bỏ số đo vô lý (máy bận, đổi thiết bị…); trung bình trượt cho ổn định.
                if delay > 0, delay < 0.6 { self.startDelay = self.startDelay * 0.7 + delay * 0.3 }
                self.onOnset?(at + self.engine.outputNode.presentationLatency)
            }
        }
    }

    /// Bật bộ máy âm thanh sẵn (gọi trước khi phát câu đầu).
    func warmUp() {
        if !engine.isRunning { try? engine.start() }
    }

    /// Độ trễ từ lúc gọi phát tới lúc tiếng ra loa: khởi động (tự đo) + độ trễ thiết bị phát (loa, tai nghe Bluetooth…).
    var outputLatency: Double {
        startDelay + engine.outputNode.presentationLatency
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultOutputAddress, 0, nil, &size, &id)
        return r == noErr && id != 0 ? id : nil
    }

    /// Đổi loa ↔ tai nghe: nối lại theo thiết bị mới; câu đang đọc dở coi như xong.
    private func outputDeviceChanged() {
        debugLog("player: thiết bị phát thay đổi, nối lại")
        generation += 1
        player.stop()
        engine.stop()
        if let dev = Self.defaultOutputDevice() { try? engine.outputNode.auAudioUnit.setDeviceID(dev) }
        connect()
        try? engine.start()
        installOnsetTap()
        finishCurrent()
    }

    private func finishCurrent() {
        isPlaying = false
        let f = currentFinish
        currentFinish = nil
        f?()
    }

    /// Phát một câu. `rate` là tốc độ đọc (1 = bình thường). `completion` chạy trên main khi phát xong hoặc bị dừng.
    func play(_ clip: VoiceClip, rate: Double, volume: Float, completion: @escaping () -> Void) {
        stop()
        warmUp()
        generation += 1
        let gen = generation
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.samples.count)) else {
            completion(); return
        }
        buf.frameLength = AVAudioFrameCount(clip.samples.count)
        clip.samples.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: clip.samples.count) }
        pitch.rate = Float(rate)
        level = volume
        applyBoost()
        player.volume = min(1, volume)
        isPlaying = true
        playEndsAt = DubClock.now() + startDelay + clip.duration / rate
        currentFinish = completion
        tapLock.lock(); awaitingOnset = DubClock.now(); tapLock.unlock()
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.finishCurrent()
            }
        }
        player.play()
        // Phòng hờ hệ thống không báo phát xong.
        DispatchQueue.main.asyncAfter(deadline: .now() + clip.duration / rate + 2) { [weak self] in
            guard let self, self.generation == gen, self.isPlaying else { return }
            self.finishCurrent()
        }
    }

    /// Âm lượng đang đặt (0…2).
    private var level: Float = 1

    /// Phần trên 100%: tăng trước bộ giới hạn đỉnh. 200% ≈ +12 dB (bộ giới hạn giữ đỉnh nên nghe to hơn rõ mà không rè).
    private func applyBoost() {
        let db = level > 1 ? 2 * 20 * log10(level) : 0
        AudioUnitSetParameter(limiter.audioUnit, AudioUnitParameterID(kLimiterParam_PreGain), kAudioUnitScope_Global, 0, db, 0)
    }

    /// Đổi âm lượng (kéo thanh): áp dụng ngay, cả khi đang đọc dở câu.
    func setVolume(_ v: Float) {
        level = v
        applyBoost()
        if isPlaying, !fading { player.volume = min(1, v) }
    }

    /// Lúc (giờ máy) câu đang đọc dự kiến đọc xong.
    private(set) var playEndsAt: Double = 0
    /// Còn bao nhiêu giây (thật) nữa thì câu đang đọc xong.
    var remaining: Double { isPlaying ? max(0, playEndsAt - DubClock.now()) : 0 }
    /// Đang nhỏ dần để dừng.
    private(set) var fading = false

    /// Dừng ngay (hoặc nhỏ dần trong `fade` giây để không nghe "bụp").
    func stop(fade: Double = 0) {
        guard isPlaying else { player.stop(); return }
        if fade > 0 {
            guard !fading else { return }
            fading = true
            let gen = generation
            let start = player.volume
            // Nhiều bậc nhỏ (~6 ms/bậc) theo đường cong mềm: 6 bậc thô nghe như tiếng "rè" khi cắt.
            let steps = max(8, Int(fade / 0.006))
            for k in 1...steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + fade * Double(k) / Double(steps)) { [weak self] in
                    guard let self, self.generation == gen else { return }
                    let x = Float(steps - k) / Float(steps)
                    self.player.volume = start * x * x
                    if k == steps { self.fading = false; self.stop() }
                }
            }
            return
        }
        fading = false
        generation += 1
        player.stop()
        finishCurrent()
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let defaultOutputListener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, defaultOutputListener)
        }
    }
}
