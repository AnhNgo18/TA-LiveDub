#if canImport(DubCore)
import DubCore
#endif
import AppKit
import SwiftUI

/// Điểm vào: chạy giao diện, hoặc chế độ tự kiểm tra không giao diện (`LiveDub --selftest file.srt`).
@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--setupcheck") {
            // In trạng thái trình cài đặt rồi thoát (không bật cầu nối hay model).
            MainActor.assumeIsolated {
                let m = SetupManager()
                print("data: \(m.root.path)")
                print("liveSub: \(DataLocation.liveSub?.path ?? "-")")
                for item in SetupItem.all { print("\(item.id): \(m.states[item].map { "\($0)" } ?? "?")") }
                print("đề xuất: \(m.selected.map(\.id).sorted()) · cần \(formatBytes(m.neededBytes))")
                print("extension: \(DataLocation.extensionFolder().path)")
            }
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--lantest") {
            // Thử dịch bằng LM Studio máy khác: --lantest [địa chỉ] [model]. Không có địa chỉ → tự dò mạng.
            let a = CommandLine.arguments
            let url = a.count > i + 1 ? a[i + 1] : nil
            let model = a.count > i + 2 ? a[i + 2] : nil
            Task { @MainActor in
                let lm = RemoteLM()
                print("IP máy này: \(RemoteLM.localIPv4())")
                var target = url
                if target == nil {
                    let t0 = Date()
                    await lm.scan()
                    print("dò mạng \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(lm.found.map { "\($0.host) (\($0.models) model\($0.isThisMac ? ", máy này" : ""))" })")
                    exit(0)   // chỉ dò, không tự gửi yêu cầu dịch sang máy khác
                }
                guard let target, await lm.check(url: target, key: "") else { print("✗ \(lm.status)"); exit(1) }
                print("\(lm.status) · \(lm.models.map { "\($0.id)\($0.loaded == true ? " [nạp]" : "")" })")
                let m = model ?? (lm.models.first { $0.loaded == true } ?? lm.models[0]).id
                do {
                    let t0 = Date()
                    let tr = try await RemoteLM.makeTranslator(url: target, model: m, key: "")
                    print("bộ dịch sẵn sàng (\(m)) sau \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
                    let bt = BatchTranslator(translator: tr)
                    let items = ["There is a throne at the center of the world.", "On it sits a man in a metal mask.",
                                 "His name is Doctor Doom."].map { BatchTranslator.Item(text: $0, seconds: 2.5) }
                    let t1 = Date()
                    let out = try await bt.translate(items, context: [])
                    print("dịch 3 câu \(String(format: "%.1f", Date().timeIntervalSince(t1))) s:")
                    for (x, y) in zip(items, out) { print("  \(x.text) → \(y ?? "nil")") }
                    exit(out.allSatisfy { $0 != nil } ? 0 : 1)
                } catch { print("✗ \(error.localizedDescription)"); exit(1) }
            }
            RunLoop.main.run()
        }
        if CommandLine.arguments.contains("--remotecheck") { RemoteCheck.run(CommandLine.arguments) }
        if CommandLine.arguments.contains("--selftest") {
            MainActor.assumeIsolated { SelfTest.run(CommandLine.arguments) }
            RunLoop.main.run()
        } else {
            LiveDubApp.main()
        }
    }
}

struct LiveDubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var controller = DubController()

    var body: some Scene {
        WindowGroup("TA-LiveDub – Lồng tiếng Việt") {
            ContentView()
                .environmentObject(controller)
                .environmentObject(controller.settings)
                .environmentObject(controller.bridge)
                .environmentObject(controller.live)
                .environmentObject(controller.link)
                .onAppear { AppDelegate.controller = controller }
        }
        .defaultSize(width: 1220, height: 800)
        .windowStyle(.hiddenTitleBar)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var controller: DubController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        LlamaServer.shared.stop()
    }
}
