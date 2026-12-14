#if canImport(DubCore)
import DubCore
#endif
import Darwin
import Foundation
import Security

/// Ghi log kiểm tra khi chạy với biến môi trường LIVEDUB_DEBUG=/đường/dẫn.log
/// Không có biến này thì ghi vào cache/livedub.log (luôn bật, để tìm lỗi khi người dùng báo; quá 5 MB thì đổi sang livedub.old.log).
func debugLog(_ msg: String) {
    let line = "\(String(format: "%.3f", Date().timeIntervalSince1970)) \(msg)\n"
    DebugLog.queue.async {
        let path = DebugLog.path
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
        else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
    }
}

enum DebugLog {
    static let queue = DispatchQueue(label: "livedub.log", qos: .utility)
    static let path: String = {
        if let p = ProcessInfo.processInfo.environment["LIVEDUB_DEBUG"] { return p }
        let u = AppPaths.cache.appendingPathComponent("livedub.log")
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value, size > 5_000_000 {
            let old = AppPaths.cache.appendingPathComponent("livedub.old.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: u, to: old)
        }
        return u.path
    }()
}

/// Thư mục của app LiveDub (cache, log). Model và giọng đọc nằm ở `DataLocation`.
enum AppPaths {
    private static var fm: FileManager { .default }

    /// Thư mục project: biến LIVEDUB_HOME → thư mục chứa build/ (khi chạy từ build/TA-LiveDub.app)
    /// → ~/Desktop/CLOUDE THƯ MỤC LÀM VIỆC/LiveDub → ~/Library/Application Support/TA-LiveDub.
    static let home: URL = {
        if let env = ProcessInfo.processInfo.environment["LIVEDUB_HOME"] { return URL(fileURLWithPath: env) }
        let besideBuild = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if fm.fileExists(atPath: besideBuild.appendingPathComponent("Sources/DubCore").path) { return besideBuild }
        let desktop = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/CLOUDE THƯ MỤC LÀM VIỆC/LiveDub")
        if fm.fileExists(atPath: desktop.appendingPathComponent("Sources/DubCore").path) { return desktop }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/TA-LiveDub")
    }()

    static var cache: URL {
        let u = home.appendingPathComponent("cache")
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Dung lượng thư mục cache (byte).
    static func cacheBytes() -> Int64 {
        guard let e = fm.enumerator(at: cache, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    static func clearCache() {
        for name in ["translations"] { try? fm.removeItem(at: cache.appendingPathComponent(name)) }
    }
}

/// Nơi để model dịch, giọng đọc, Python, llama-server.
/// - `current()`: thư mục riêng của LiveDub (trình cài đặt chỉ ghi vào đây), mặc định ~/TA-LiveDub Data.
/// - `liveSub()`: thư mục dữ liệu của TA-LiveSub nếu máy đã cài: CHỈ ĐỌC, dùng lại Python / giọng / Gemma 3 4B
///   đã tải để khỏi tải lại vài GB.
enum DataLocation {
    static let key = "dataDirectory"
    private static var fm: FileManager { .default }
    static let defaultPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("TA-LiveDub Data")

    static func looksLikeData(_ u: URL) -> Bool {
        fm.fileExists(atPath: u.appendingPathComponent("tts").path)
            || fm.fileExists(atPath: u.appendingPathComponent("models").path)
            || fm.fileExists(atPath: u.appendingPathComponent("runtime").path)
    }

    private static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    /// Thư mục dữ liệu của TA-LiveSub (nếu có): cài đặt đã lưu của TA-LiveSub → bản trên Desktop → ~/TA-LiveSub Data.
    static let liveSub: URL? = {
        // LIVEDUB_NO_LIVESUB=1: giả lập máy chưa cài TA-LiveSub (chỉ dùng khi kiểm thử).
        if ProcessInfo.processInfo.environment["LIVEDUB_NO_LIVESUB"] != nil { return nil }
        var list: [URL] = []
        if let p = UserDefaults(suiteName: "local.livesub.translator")?.string(forKey: "dataDirectory") {
            list.append(URL(fileURLWithPath: p))
        }
        let home = fm.homeDirectoryForCurrentUser
        list.append(home.appendingPathComponent("Desktop/CLOUDE THƯ MỤC LÀM VIỆC/LiveSub/data"))
        list.append(home.appendingPathComponent("TA-LiveSub Data"))
        return list.first { isDir($0.path) && looksLikeData($0) }?.standardizedFileURL
    }()

    static func isLiveSub(_ u: URL) -> Bool { liveSub.map { $0.path == u.standardizedFileURL.path } ?? false }

    /// Thứ tự: biến LIVEDUB_DATA → thư mục đã chọn → ~/TA-LiveDub Data. Không bao giờ là thư mục của TA-LiveSub.
    static func current() -> URL {
        if let env = ProcessInfo.processInfo.environment["LIVEDUB_DATA"] { return URL(fileURLWithPath: env) }
        if let saved = UserDefaults.standard.string(forKey: key), isDir(saved), !isLiveSub(URL(fileURLWithPath: saved)) {
            return URL(fileURLWithPath: saved)
        }
        return defaultPath
    }

    static func set(_ u: URL) { UserDefaults.standard.set(u.path, forKey: key) }

    /// Các nơi tìm dữ liệu, ưu tiên thư mục riêng.
    static func roots() -> [URL] { [current()] + (liveSub.map { [$0] } ?? []) }

    /// Thư mục có bộ đọc giọng `kind` cài đủ (python + script); nil nếu chưa có ở đâu.
    static func voiceRoot(_ kind: NeuralBackend.Kind) -> URL? {
        let venv = kind == .piper ? "tts/venv/bin/python" : "tts/vieneu-venv/bin/python"
        let script = kind == .piper ? "tts/piper_server.py" : "tts/vieneu_server.py"
        return roots().first {
            fm.fileExists(atPath: $0.appendingPathComponent(venv).path)
                && fm.fileExists(atPath: $0.appendingPathComponent(script).path)
        }
    }

    static func freeBytes(at u: URL) -> Int64 {
        var probe = u
        while !fm.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Thư mục extension Chrome: bản trong project (máy làm app) hoặc bản chép từ app ra thư mục dữ liệu
    /// (Chrome không chọn được thư mục nằm trong gói .app).
    @MainActor static func extensionFolder() -> URL {
        if let u = cachedExtension, current().path == cachedExtensionRoot { return u }
        let u = makeExtensionFolder()
        cachedExtension = u
        cachedExtensionRoot = current().path
        return u
    }
    @MainActor private static var cachedExtension: URL?
    @MainActor private static var cachedExtensionRoot = ""

    private static func makeExtensionFolder() -> URL {
        let dev = AppPaths.home.appendingPathComponent("extension")
        if fm.fileExists(atPath: dev.appendingPathComponent("manifest.json").path) { return dev }
        let dst = current().appendingPathComponent("Extension Chrome")
        if let src = Bundle.main.url(forResource: "extension", withExtension: nil) {
            let old = try? Data(contentsOf: dst.appendingPathComponent("manifest.json"))
            let new = try? Data(contentsOf: src.appendingPathComponent("manifest.json"))
            let files = (try? fm.contentsOfDirectory(atPath: src.path)) ?? []
            let same = old != nil && old == new && files.allSatisfy {
                (try? Data(contentsOf: dst.appendingPathComponent($0))) == (try? Data(contentsOf: src.appendingPathComponent($0)))
            }
            if !same {
                try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
                for f in files {
                    try? fm.removeItem(at: dst.appendingPathComponent(f))
                    try? fm.copyItem(at: src.appendingPathComponent(f), to: dst.appendingPathComponent(f))
                }
            }
        }
        return dst
    }
}

/// API key lưu trong Keychain (service riêng "LiveDub", không đụng key của LiveSub).
enum Keychain {
    static let service = "LiveDub"

    static func set(_ value: String, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// RAM còn dùng được (trống + có thể giải phóng ngay), byte.
enum Memory {
    static func availableBytes() -> Int64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return 0 }
        let page = Int64(vm_kernel_page_size)
        return (Int64(stats.free_count) + Int64(stats.inactive_count)) * page
    }

    static var totalBytes: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }
}

extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .memory)
}
