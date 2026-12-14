#if canImport(DubCore)
import DubCore
#endif
import Darwin
import Foundation

// Chép từ LiveSub (DataSetup.swift → LlamaServer), đổi:
// - port riêng 8090 để không đụng LiveSub (8089);
// - chọn được 1 trong 3 model nhỏ (Gemma 3 4B, Gemma 4 E4B, Qwen3.5 4B), chỉ một model chạy tại một thời điểm;
// - log ghi vào LiveDub/cache (không ghi vào thư mục dữ liệu dùng chung).

/// Model dịch chạy trên máy. Tìm trong thư mục dữ liệu của LiveDub (models/llm), rồi của TA-LiveSub (chỉ đọc),
/// rồi LiveDub/models (máy làm app).
enum LocalModel: String, CaseIterable, Identifiable {
    // rawValue "gemma4B" giữ như cũ để cài đặt đã lưu vẫn đọc được.
    case gemma3_4B = "gemma4B"
    case gemma4E4B
    case qwen35_4B

    var id: String { rawValue }

    var file: String {
        switch self {
        case .gemma3_4B: return "gemma-3-4B-it-QAT-Q4_0.gguf"
        case .gemma4E4B: return "gemma-4-E4B_q4_0-it.gguf"
        case .qwen35_4B: return "Qwen_Qwen3.5-4B-Q4_K_M.gguf"
        }
    }

    var title: String {
        switch self {
        case .gemma3_4B: return "Gemma 3 4B"
        case .gemma4E4B: return "Gemma 4 E4B"
        case .qwen35_4B: return "Qwen3.5 4B"
        }
    }

    /// Mô tả ngắn (đo trên MacBook Air M1 16 GB, 30 câu Kurzgesagt = 116 s lời thoại).
    var note: String {
        switch self {
        case .gemma3_4B: return "2,4 GB. Nhanh nhất (30 câu trong 50 s). Hay chêm \"đấy\", đôi chỗ hiểu sai từ mới (AI Slop, Generative AI)."
        case .gemma4E4B: return "5,2 GB. Dịch đúng nghĩa và tự nhiên nhất (30 câu trong 54 s). Cần nhiều RAM hơn."
        case .qwen35_4B: return "3,0 GB. Tốc độ như Gemma 3 4B (30 câu trong 51 s), vài chỗ sai nghĩa."
        }
    }

    /// Khoá cache bản dịch.
    var cacheKey: String {
        switch self {
        case .gemma3_4B: return "gemma3-4b"
        case .gemma4E4B: return "gemma4-e4b"
        case .qwen35_4B: return "qwen35-4b"
        }
    }

    /// RAM cần (ước lượng) để nạp model.
    var ramBytes: Int64 {
        switch self {
        case .gemma3_4B: return 3_200_000_000
        case .gemma4E4B: return 6_000_000_000
        case .qwen35_4B: return 3_800_000_000
        }
    }

    /// Nơi tải về: Hugging Face (cố định file để lần nào cài cũng giống nhau).
    var downloadURL: String {
        switch self {
        case .gemma3_4B: return "https://huggingface.co/lmstudio-community/gemma-3-4B-it-qat-GGUF/resolve/main/\(file)"
        case .gemma4E4B: return "https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf/resolve/main/\(file)"
        case .qwen35_4B: return "https://huggingface.co/bartowski/Qwen_Qwen3.5-4B-GGUF/resolve/main/\(file)"
        }
    }

    /// Dung lượng file (byte).
    var fileBytes: Int64 {
        switch self {
        case .gemma3_4B: return 2_363_511_904
        case .gemma4E4B: return 5_154_941_280
        case .qwen35_4B: return 3_013_027_808
        }
    }

    func url() -> URL? {
        var candidates: [URL] = []
        for data in DataLocation.roots() {
            candidates.append(data.appendingPathComponent("models/llm/\(file)"))
            if self == .gemma3_4B {
                candidates.append(data.appendingPathComponent("models/lmstudio/lmstudio-community/gemma-3-4B-it-qat-GGUF/\(file)"))
            }
        }
        candidates.append(AppPaths.home.appendingPathComponent("models/\(file)"))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Chạy llama-server ở nền; tắt khi thoát app hoặc khi đổi model.
final class LlamaServer {
    static let shared = LlamaServer()
    static let port = 8090
    static var baseURL: String { "http://127.0.0.1:\(port)/v1" }

    private var process: Process?
    /// Máy chủ do lần chạy trước của LiveDub bật (app bị tắt ngang) mà lần này dùng lại.
    private var adoptedPid: pid_t?
    private(set) var running: LocalModel?
    private static var pidFile: URL { AppPaths.cache.appendingPathComponent("llama-server.pid") }

    static func binary(in data: URL) -> URL { data.appendingPathComponent("runtime/llama/llama-server") }

    /// llama-server đã cài (thư mục riêng trước, rồi của TA-LiveSub).
    static func binary() -> URL? {
        DataLocation.roots().map { binary(in: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func isInstalled(_ m: LocalModel) -> Bool { binary() != nil && m.url() != nil }

    private func healthy() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.port)/health")!)
        req.timeoutInterval = 2
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// Bật máy chủ với model `m` (tắt model khác nếu đang chạy) và chờ nạp xong.
    /// Đang bật (lần bật sẵn khi mở app và lần dịch đầu có thể gọi cùng lúc → chỉ bật một máy chủ).
    private var starting: (model: LocalModel, task: Task<Void, Error>)?

    /// Model `m` đã chạy xong, dùng được ngay.
    func isReady(_ m: LocalModel) -> Bool { running == m && isAlive && starting == nil }

    @MainActor
    func ensureRunning(_ m: LocalModel) async throws {
        while let s = starting {
            if s.model == m { try await s.task.value; return }
            _ = try? await s.task.value
        }
        let t = Task { @MainActor in try await self.start(m) }
        starting = (m, t)
        defer { starting = nil }
        try await t.value
    }

    @MainActor
    private func start(_ m: LocalModel) async throws {
        if running == m, isAlive, await healthy() { return }
        if running != m || !isAlive { stop() }
        guard let bin = Self.binary(), let model = m.url() else {
            throw TranslatorError.server("Chưa cài \(m.title). Bấm \"Cài đặt model & giọng…\" ở cột bên trái.")
        }
        if await healthy() {
            // Cổng 8090 đang có máy chủ: thường là llama-server của lần chạy trước (app bị tắt ngang).
            let old = Self.leftoverPid()
            if await Self.loadedModelPath() == model.path {
                adoptedPid = old
                running = m
                debugLog("llama: dùng lại máy chủ đang chạy (\(m.title), pid \(old.map(String.init) ?? "?"))")
                return
            }
            guard let old else {
                throw TranslatorError.server("Cổng \(Self.port) đang bị chương trình khác chiếm. Thoát chương trình đó rồi thử lại.")
            }
            debugLog("llama: tắt máy chủ cũ pid \(old) (khác model)")
            kill(old, SIGTERM)
            for _ in 0..<40 where await healthy() { try await Task.sleep(nanoseconds: 250_000_000) }
            if await healthy() { throw TranslatorError.server("Cổng \(Self.port) vẫn bị chiếm.") }
        }
        let p = Process()
        p.executableURL = bin
        p.currentDirectoryURL = bin.deletingLastPathComponent()
        p.arguments = ["-m", model.path, "--host", "127.0.0.1", "--port", "\(Self.port)",
                       "-ngl", "99", "-c", "8192", "--alias", "local"]
        let log = AppPaths.cache.appendingPathComponent("llama-server.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let h = try? FileHandle(forWritingTo: log)
        p.standardOutput = h ?? FileHandle.nullDevice
        p.standardError = h ?? FileHandle.nullDevice
        try p.run()
        try? String(p.processIdentifier).write(to: Self.pidFile, atomically: true, encoding: .utf8)
        process = p
        running = m
        debugLog("llama: bật \(m.title)")
        for _ in 0..<360 {
            if await healthy() { return }
            if process?.isRunning != true { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        stop()
        throw TranslatorError.server("Không bật được \(m.title) (xem cache/llama-server.log).")
    }

    func stop() {
        if process != nil { debugLog("llama: tắt \(running?.title ?? "")") }
        process?.terminate()
        process?.waitUntilExit()
        if let pid = adoptedPid {
            debugLog("llama: tắt máy chủ dùng lại pid \(pid)")
            kill(pid, SIGTERM)
        }
        if process != nil || adoptedPid != nil { try? FileManager.default.removeItem(at: Self.pidFile) }
        process = nil
        adoptedPid = nil
        running = nil
    }

    private var isAlive: Bool {
        if let process { return process.isRunning }
        if let adoptedPid { return kill(adoptedPid, 0) == 0 }
        return false
    }

    /// pid ghi lại lúc bật, nếu tiến trình đó vẫn còn và đúng là llama-server.
    private static func leftoverPid() -> pid_t? {
        guard let s = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else { return nil }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0,
              String(cString: buf).hasSuffix("/llama-server") else { return nil }
        return pid
    }

    /// Đường dẫn model máy chủ trên cổng 8090 đang nạp (GET /props).
    private static func loadedModelPath() async -> String? {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/props")!)
        req.timeoutInterval = 2
        guard let (d, _) = try? await URLSession.shared.data(for: req),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return j["model_path"] as? String
    }
}
