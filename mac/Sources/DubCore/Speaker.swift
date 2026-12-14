import AVFoundation
import Foundation

/// Một "bộ máy" đọc: Apple (Linh) hoặc neural offline (Piper).
public protocol SpeechBackend: AnyObject {
    /// Đọc một câu. `speed` = 1 là tốc độ thường, 1.3 = nhanh hơn 30%.
    /// Gọi `completion` khi đọc xong hoặc bị dừng.
    func speak(_ text: String, speed: Float, volume: Float, completion: @escaping () -> Void)
    func stop()
}

public enum SpeechEngineKind: String, CaseIterable, Identifiable {
    case apple, piper, vieneu
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .apple: return "Apple"
        case .piper: return "Neural nhanh"
        case .vieneu: return "Neural cao cấp"
        }
    }
}

/// Xử lý khi thoại đến dồn dập hơn tốc độ đọc.
public enum BacklogPolicy: String, CaseIterable, Identifiable {
    case speedUp, queue, interrupt
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .speedUp: return "Đọc hết câu, tự nhanh dần để theo kịp"
        case .queue: return "Đọc hết câu, giữ tốc độ (có thể trễ)"
        case .interrupt: return "Ngắt câu cũ, đọc câu mới ngay"
        }
    }
}

/// Hàng đợi đọc: không cắt ngang câu đang đọc, câu dồn lại thì đọc nhanh dần.
public final class Speaker {
    public var backend: SpeechBackend
    public var policy: BacklogPolicy = .speedUp
    /// Tốc độ cơ bản do người dùng chọn (0.8...1.5).
    public var baseSpeed: Float = 1
    public var volume: Float = 1
    /// Tối đa số câu chờ; quá thì bỏ câu cũ nhất (chỉ ở chế độ nhanh dần).
    public var maxBacklog = 3
    /// Trần tốc độ khi "tự nhanh dần để theo kịp".
    public static let maxCatchUpSpeed: Float = 1.4

    private var queue: [String] = []
    private var busy = false
    private var generation = 0
    private let lock = NSLock()
    private var speakingFlag = false

    public init(backend: SpeechBackend) { self.backend = backend }

    /// Đang phát tiếng (dùng để tạm bỏ qua âm thanh vào, tránh tự nghe lại giọng đọc).
    public var isSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return speakingFlag
    }

    /// Gọi trên main thread.
    public func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        switch policy {
        case .interrupt:
            queue.removeAll()
            queue.append(t)
            if busy { generation += 1; busy = false; backend.stop() }
        case .queue:
            queue.append(t)
        case .speedUp:
            queue.append(t)
            if queue.count > maxBacklog { queue.removeFirst(queue.count - maxBacklog) }
        }
        pump()
    }

    public func stop() {
        queue.removeAll()
        generation += 1
        busy = false
        setFlag(false)
        backend.stop()
    }

    private func pump() {
        guard !busy, !queue.isEmpty else {
            if !busy { setFlag(false) }
            return
        }
        let text = queue.removeFirst()
        busy = true
        setFlag(true)
        generation += 1
        let gen = generation
        // Còn câu đang chờ thì đọc nhanh hơn: mỗi câu chờ +20%, tối đa x1.6.
        let backlog = Float(queue.count)
        let catchUp: Float = policy == .speedUp ? min(1 + 0.2 * backlog, 1.6) : 1
        // Tự nhanh dần không vượt ×1,4 (×1,5 đã bắt đầu nghe sai chữ); người dùng tự đặt cao hơn thì giữ mức của họ.
        let speed = max(baseSpeed, min(baseSpeed * catchUp, Self.maxCatchUpSpeed))
        backend.speak(text, speed: speed, volume: volume) { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.busy = false
                self.pump()
            }
        }
    }

    private func setFlag(_ v: Bool) {
        lock.lock(); speakingFlag = v; lock.unlock()
    }

    public static func vietnameseVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("vi") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }
}

/// Giọng Apple có sẵn (Linh). Chạy được cả macOS và iOS.
public final class AppleSpeechBackend: NSObject, SpeechBackend, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var completions: [ObjectIdentifier: () -> Void] = [:]
    public var voiceIdentifier: String?

    public override init() {
        super.init()
        synth.delegate = self
    }

    public func speak(_ text: String, speed: Float, volume: Float, completion: @escaping () -> Void) {
        let u = AVSpeechUtterance(string: text)
        u.voice = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? Speaker.vietnameseVoices().first
            ?? AVSpeechSynthesisVoice(language: "vi-VN")
        // Tốc độ mặc định của Apple là 0.5; nhân theo hệ số nhưng giữ trong khoảng nghe rõ.
        u.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * speed, 0.3), 0.75)
        u.volume = volume
        completions[ObjectIdentifier(u)] = completion
        synth.speak(u)
    }

    public func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    private func finish(_ u: AVSpeechUtterance) {
        completions.removeValue(forKey: ObjectIdentifier(u))?()
    }

    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finish(u) }
    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { finish(u) }
}
