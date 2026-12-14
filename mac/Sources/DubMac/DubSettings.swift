#if canImport(DubCore)
import DubCore
#endif
import Combine
import Foundation

/// Cài đặt của LiveDub (UserDefaults của bundle `local.livedub.translator`, tách khỏi LiveSub).
final class DubSettings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var tier: TranslateTier { didSet { d.set(tier.rawValue, forKey: "tier") } }
    /// Model dịch trên máy.
    @Published var localModel: LocalModel { didSet { d.set(localModel.rawValue, forKey: "localModel") } }
    @Published var language: SourceLanguage { didSet { d.set(language.rawValue, forKey: "language") } }
    @Published var names: String { didSet { d.set(names, forKey: "names") } }
    @Published var liveFilter: Bool { didSet { d.set(liveFilter, forKey: "liveFilter") } }

    @Published var apiProvider: APIProvider { didSet { d.set(apiProvider.rawValue, forKey: "apiProvider") } }
    @Published var apiBaseURL: String { didSet { d.set(apiBaseURL, forKey: "apiBaseURL") } }
    @Published var apiModel: String { didSet { d.set(apiModel, forKey: "apiModel") } }
    @Published var apiKey: String { didSet { Keychain.set(apiKey, account: apiProvider.rawValue) } }

    /// LM Studio ở máy khác: địa chỉ (vd "192.168.1.20" hoặc "http://192.168.1.20:1234"), model, token (nếu bật bảo mật).
    @Published var lanURL: String { didSet { d.set(lanURL, forKey: "lanURL") } }
    @Published var lanModel: String { didSet { d.set(lanModel, forKey: "lanModel") } }
    @Published var lanKey: String { didSet { Keychain.set(lanKey, account: "lan-lmstudio") } }

    @Published var voiceEngine: SpeechEngineKind { didSet { d.set(voiceEngine.rawValue, forKey: "voiceEngine") } }
    @Published var piperVoiceID: String { didSet { d.set(piperVoiceID, forKey: "piperVoiceID") } }
    @Published var vieneuVoiceID: String { didSet { d.set(vieneuVoiceID, forKey: "vieneuVoiceID") } }
    @Published var appleVoiceID: String { didSet { d.set(appleVoiceID, forKey: "appleVoiceID") } }
    @Published var speed: Double { didSet { d.set(speed, forKey: "speed") } }
    @Published var volume: Double { didSet { d.set(volume, forKey: "volume") } }
    /// Âm lượng video gốc khi đang đọc (giai đoạn 2).
    @Published var duckVolume: Double { didSet { d.set(duckVolume, forKey: "duckVolume") } }
    @Published var overflow: OverflowPolicy { didSet { d.set(overflow.rawValue, forKey: "overflow") } }

    // Bản 3.0: dịch và đọc trên "local" (máy này, như 1.4.8) | "remote" (máy ngoài chạy TA-LiveSub Server 1.2+).
    @Published var compute: String { didSet { d.set(compute, forKey: "compute") } }
    /// IP máy chạy TA-LiveSub Server.
    @Published var remoteHost: String { didSet { d.set(remoteHost, forKey: "remoteHost") } }
    /// piper | vieneu (server tạo giọng) | apple (giọng Apple của máy này).
    @Published var remoteEngine: String { didSet { d.set(remoteEngine, forKey: "remoteEngine") } }
    @Published var remoteVoice: String { didSet { d.set(remoteVoice, forKey: "remoteVoice") } }
    /// Model dịch server đang dùng (khoá cache bản dịch), nhớ từ lần kết nối trước.
    @Published var remoteCacheKey: String { didSet { d.set(remoteCacheKey, forKey: "remoteCacheKey") } }
    var useRemote: Bool { compute == "remote" }

    init() {
        tier = TranslateTier(rawValue: d.string(forKey: "tier") ?? "") ?? .fast   // "premium" cũ (12B đã xoá) → trên máy
        localModel = LocalModel(rawValue: d.string(forKey: "localModel") ?? "") ?? .gemma3_4B
        language = SourceLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .english
        names = d.string(forKey: "names") ?? ""
        liveFilter = d.object(forKey: "liveFilter") as? Bool ?? false
        let provider = APIProvider(rawValue: d.string(forKey: "apiProvider") ?? "") ?? .anthropic
        apiProvider = provider
        apiBaseURL = d.string(forKey: "apiBaseURL") ?? provider.defaultBaseURL
        apiModel = d.string(forKey: "apiModel") ?? provider.defaultModel
        apiKey = Keychain.get(account: provider.rawValue)
        lanURL = d.string(forKey: "lanURL") ?? ""
        lanModel = d.string(forKey: "lanModel") ?? ""
        lanKey = Keychain.get(account: "lan-lmstudio")
        voiceEngine = SpeechEngineKind(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .piper
        // 3.0 bỏ 3 giọng Piper giấy phép không rõ (Trầm Vang, Điềm Đạm, Alto Trầm) → chuyển sang Quang Huy như bản Windows.
        let piper = d.string(forKey: "piperVoiceID") ?? "csa2"
        piperVoiceID = ["tramvang", "diemdam", "altotram"].contains(piper) ? "csa2" : piper
        vieneuVoiceID = d.string(forKey: "vieneuVoiceID") ?? "Thiện Minh"
        appleVoiceID = d.string(forKey: "appleVoiceID") ?? ""
        speed = d.object(forKey: "speed") as? Double ?? 1.0
        volume = d.object(forKey: "volume") as? Double ?? 1.0
        duckVolume = d.object(forKey: "duckVolume") as? Double ?? 0.15
        overflow = OverflowPolicy(rawValue: d.string(forKey: "overflow") ?? "") ?? .trim
        compute = d.string(forKey: "compute") == "remote" ? "remote" : "local"
        remoteHost = d.string(forKey: "remoteHost") ?? ""
        remoteEngine = ["piper", "vieneu", "apple"].contains(d.string(forKey: "remoteEngine") ?? "")
            ? d.string(forKey: "remoteEngine")! : "vieneu"
        remoteVoice = d.string(forKey: "remoteVoice") ?? ""
        remoteCacheKey = d.string(forKey: "remoteCacheKey") ?? ""
    }

    var nameList: [String] {
        names.components(separatedBy: CharacterSet(charactersIn: ",;\n")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func switchProvider(_ p: APIProvider) {
        apiProvider = p
        apiBaseURL = p.defaultBaseURL
        apiModel = p.defaultModel
        apiKey = Keychain.get(account: p.rawValue)
    }

    /// Khoá cache bản dịch theo mức dịch / model.
    /// Đổi khi sửa cách dịch (prompt) để bỏ qua bản dịch cũ trong cache. p2: sửa lỗi "N|" đầu câu; p3: giới hạn số từ theo thời gian.
    static let promptVersion = "p3"

    var cacheModelKey: String {
        let m: String
        // Máy ngoài: Gemma 3 4B trên server → "gemma3-4b", dùng chung cache với Máy này.
        if useRemote { return (remoteCacheKey.isEmpty ? "srv" : remoteCacheKey) + "-" + Self.promptVersion }
        switch tier {
        case .fast: m = localModel.cacheKey
        case .lan: m = "lan-\(lanModel)"
        case .api: m = "api-\(apiModel)"
        }
        return m + "-" + Self.promptVersion
    }

    /// Tạo bộ dịch; model local thì bật llama-server trước.
    func makeTranslator() async throws -> Translator {
        switch tier {
        case .fast:
            try await LlamaServer.shared.ensureRunning(localModel)
            return OpenAICompatibleTranslator(baseURL: LlamaServer.baseURL, apiKey: nil, model: "local", disableReasoning: true)
        case .lan:
            return try await RemoteLM.makeTranslator(url: lanURL, model: lanModel, key: lanKey)
        case .api:
            guard !apiKey.isEmpty else { throw TranslatorError.missingKey }
            guard !apiModel.isEmpty else { throw TranslatorError.server("Chưa nhập tên model") }
            if apiProvider == .anthropic {
                return AnthropicTranslator(apiKey: apiKey, model: apiModel, baseURL: apiBaseURL)
            }
            return OpenAICompatibleTranslator(baseURL: apiBaseURL, apiKey: apiKey, model: apiModel)
        }
    }
}
