import Foundation

// Các kiểu dùng chung (một phần chép từ LiveSub: Models.swift, OCR.swift → TextNormalizer).

public enum SourceLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case japanese = "ja"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case korean = "ko"
    /// Ngôn ngữ khác (YouTube báo mã ngôn ngữ app chưa có trong danh sách): để model tự nhận.
    case other = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .english: return "Tiếng Anh"
        case .japanese: return "Tiếng Nhật"
        case .chineseSimplified: return "Tiếng Trung (giản thể)"
        case .chineseTraditional: return "Tiếng Trung (phồn thể)"
        case .korean: return "Tiếng Hàn"
        case .other: return "Ngôn ngữ khác (tự nhận)"
        }
    }

    /// Tên tiếng Anh, dùng trong prompt gửi cho model.
    public var promptName: String {
        switch self {
        case .english: return "English"
        case .japanese: return "Japanese"
        case .chineseSimplified: return "Simplified Chinese"
        case .chineseTraditional: return "Traditional Chinese"
        case .korean: return "Korean"
        case .other: return "foreign-language"
        }
    }

    /// Locale cho Apple Speech (giai đoạn 4).
    public var speechLocale: String {
        switch self {
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .chineseSimplified: return "zh-CN"
        case .chineseTraditional: return "zh-TW"
        case .korean: return "ko-KR"
        case .other: return "en-US"
        }
    }

    public var isCJK: Bool { self != .english && self != .other }

    /// Đoán từ mã ngôn ngữ của YouTube ("en", "en-US", "ja"…).
    public static func from(code: String) -> SourceLanguage? {
        let c = code.lowercased()
        if c.hasPrefix("en") { return .english }
        if c.hasPrefix("ja") { return .japanese }
        if c.hasPrefix("ko") { return .korean }
        if c == "zh-tw" || c == "zh-hk" || c.hasPrefix("zh-hant") { return .chineseTraditional }
        if c.hasPrefix("zh") { return .chineseSimplified }
        return nil
    }
}

public enum TextNormalizer {
    public static func normalize(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Mức dịch.
public enum TranslateTier: String, CaseIterable, Identifiable {
    /// Model chạy trên máy (chọn 1 trong 3 model nhỏ). rawValue "fast" giữ như cũ.
    case fast
    /// LM Studio chạy ở máy khác trong cùng mạng (máy này không cần tải model).
    case lan
    /// Gọi API (Claude, OpenAI…).
    case api
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .fast: return "Trên máy"
        case .lan: return "Máy khác"
        case .api: return "API"
        }
    }
}

public enum APIProvider: String, CaseIterable, Identifiable {
    case anthropic, openai, gemini, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .anthropic: return "Anthropic (Claude)"
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .custom: return "Tuỳ chỉnh (OpenAI-compatible)"
        }
    }
    public var defaultBaseURL: String {
        switch self {
        case .anthropic: return "https://api.anthropic.com"
        case .openai: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .custom: return ""
        }
    }
    public var defaultModel: String {
        switch self {
        case .anthropic: return "claude-haiku-5-5"
        case .openai: return "gpt-5-mini"
        case .gemini: return "gemini-2.5-flash"
        case .custom: return ""
        }
    }
}

/// Khi giọng đọc dài hơn khe thời gian của câu.
public enum OverflowPolicy: String, CaseIterable, Identifiable {
    /// Đọc tràn sang khoảng lặng sau; tới câu kế thì cắt câu đang đọc.
    case trim
    /// Tạm dừng video chờ đọc xong.
    case pauseVideo
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .trim: return "Cắt bớt khi chồng câu sau"
        case .pauseVideo: return "Tạm dừng video chờ đọc xong"
        }
    }
}
