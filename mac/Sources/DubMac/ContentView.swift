#if canImport(DubCore)
import DubCore
#endif
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Bố cục một trang: cột trái là mọi cài đặt (cuộn xuống để chỉnh), cột phải là video đang lồng tiếng.
struct ContentView: View {
    @EnvironmentObject var c: DubController
    @State private var showIntro = !CommandLine.arguments.contains("--no-intro")

    var body: some View {
        ZStack {
            AppBackground()
            HStack(alignment: .top, spacing: 16) {
                SettingsColumn()
                    .frame(width: 390)
                MainPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 16).padding(.bottom, 16).padding(.top, 34)
            if showIntro {
                IntroView { showIntro = false }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.cyan)
        .frame(minWidth: 1020, minHeight: 640)
        .sheet(isPresented: $c.showSetup) {
            SetupView(setup: c.setup)
                .onAppear { c.setup.refresh() }
        }
    }
}

// MARK: - Cột trái: cài đặt

/// Logo + toàn bộ cài đặt trong một thẻ kính, cuộn được.
struct SettingsColumn: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                LogoMark(size: 38).shadow(color: .white.opacity(0.3), radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("TA-LIVEDUB").font(.system(size: 11, weight: .medium)).kerning(5).foregroundStyle(Theme.gold)
                    Text("Cài đặt").font(Theme.heading(28)).foregroundStyle(.white)
                }
            }
            SettingsPanel()
                .scrollContentBackground(.hidden)
                .card(padding: 4, fill: Theme.cardDeep)
        }
    }
}

struct SettingsPanel: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var s: DubSettings

    var body: some View {
        Form {
            ComputeSection()
            volumeSection
            ExtensionSection()
            translateSection
            voiceSection
            dataSection
        }
        .formStyle(.grouped)
    }

    /// Hay chỉnh nhất: để trên cùng.
    private var volumeSection: some View {
        Section("Âm lượng & tốc độ") {
            slider("Giọng đọc", icon: "person.wave.2.fill", value: $s.volume, range: 0...2,
                   label: "\(Int(s.volume * 100))%")
            slider("Video gốc khi đang đọc", icon: "speaker.wave.1.fill", value: $s.duckVolume, range: 0...1,
                   label: "\(Int(s.duckVolume * 100))%")
            slider("Tốc độ đọc", icon: "hare.fill", value: $s.speed, range: 0.8...1.4, step: 0.05,
                   label: String(format: "×%.2f", s.speed))
        }
    }

    private var translateSection: some View {
            Section("Dịch") {
                if s.useRemote {
                    RemoteTranslatorRow()
                } else {
                Picker("Mức dịch", selection: $s.tier) {
                    ForEach(TranslateTier.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                switch s.tier {
                case .fast:
                    Picker("Model dịch", selection: $s.localModel) {
                        ForEach(LocalModel.allCases) { m in
                            Text(m.title + (LlamaServer.isInstalled(m) ? "" : " (chưa cài)")).tag(m)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    Text(s.localModel.note).font(.caption).foregroundStyle(.secondary)
                    if !LlamaServer.isInstalled(s.localModel) {
                        missing("Chưa cài \(s.localModel.title).")
                        Button("Cài model…") { c.showSetup = true }
                    }
                case .lan:
                    RemoteLMRows()
                case .api:
                    Picker("Nhà cung cấp", selection: Binding(get: { s.apiProvider }, set: { s.switchProvider($0) })) {
                        ForEach(APIProvider.allCases) { Text($0.title).tag($0) }
                    }
                    TextField("Base URL", text: $s.apiBaseURL)
                    TextField("Model", text: $s.apiModel)
                    SecureField("API key", text: $s.apiKey)
                }
                }
                Picker("Ngôn ngữ gốc", selection: $s.language) {
                    ForEach(SourceLanguage.allCases) { Text($0.displayName).tag($0) }
                }
                TextField("Tên riêng giữ nguyên (cách nhau dấu phẩy)", text: $s.names)
                Toggle("Lọc từ khi livestream", isOn: $s.liveFilter)
            }
    }

    private var voiceSection: some View {
            Section("Giọng đọc") {
                if s.useRemote {
                    RemoteVoiceRows()
                } else {
                Picker("Bộ đọc", selection: $s.voiceEngine) {
                    ForEach(SpeechEngineKind.allCases) { Text($0.title).tag($0) }
                }
                switch s.voiceEngine {
                case .piper:
                    if c.piperVoice.isAvailable {
                        voicePicker(c.piperVoice.voices, selection: $s.piperVoiceID)
                    } else { missing("Chưa cài giọng Piper → đang dùng giọng Apple.")
                        Button("Cài giọng…") { c.showSetup = true } }
                case .vieneu:
                    if c.vieneuVoice.isAvailable {
                        voicePicker(c.vieneuVoice.voices, selection: $s.vieneuVoiceID)
                    } else { missing("Chưa cài giọng VieNeu → đang dùng giọng Apple.")
                        Button("Cài giọng…") { c.showSetup = true } }
                case .apple:
                    Picker("Giọng", selection: $s.appleVoiceID) {
                        Text("Mặc định").tag("")
                        ForEach(Speaker.vietnameseVoices(), id: \.identifier) { Text($0.name).tag($0.identifier) }
                    }
                }
                }
                Picker("Câu dài hơn khe", selection: $s.overflow) {
                    ForEach(OverflowPolicy.allCases) { Text($0.title).tag($0) }
                }
                Text("Giọng tự đọc nhanh hơn (tối đa ×1,4) cho vừa thời gian câu; vẫn dài thì đọc tràn sang khoảng lặng, rồi cắt khi tới câu sau.")
                    .font(.caption).foregroundStyle(.secondary)
            }
    }

    private var dataSection: some View {
            Section("Model & dữ liệu") {
                Text(DataLocation.current().path).font(.caption).textSelection(.enabled)
                HStack {
                    Button("Cài đặt model & giọng…") { c.showSetup = true }
                    Spacer()
                    RamText()
                        .font(.caption).monospacedDigit()
                }
                HStack {
                    Text("Cache: \(formatBytes(AppPaths.cacheBytes()))").font(.caption)
                    Spacer()
                    Button("Xoá cache bản dịch") { AppPaths.clearCache(); c.status = "Đã xoá cache bản dịch." }
                }
            }
    }

    private func slider(_ title: String, icon: String, value: Binding<Double>, range: ClosedRange<Double>,
                        step: Double? = nil, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon).foregroundStyle(Theme.cyan).frame(width: 20)
                Text(title)
                Spacer()
                Text(label).monospacedDigit().foregroundStyle(.white)
            }
            if let step { Slider(value: value, in: range, step: step).labelsHidden().controlSize(.small) }
            else { Slider(value: value, in: range).labelsHidden().controlSize(.small) }
        }
    }

    private func missing(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
    }

    private func voicePicker(_ voices: [NeuralVoice], selection: Binding<String>) -> some View {
        Picker("Giọng", selection: selection) {
            Section("Nam") { ForEach(voices.filter(\.isMale)) { Text("\($0.name) — \($0.detail)").tag($0.id) } }
            Section("Nữ") { ForEach(voices.filter { !$0.isMale }) { Text("\($0.name) — \($0.detail)").tag($0.id) } }
        }
    }
}

// MARK: - Máy ngoài (bản 3.0)

/// "Dịch và đọc trên: Máy này | Máy ngoài" (máy khác trong mạng nhà chạy TA-LiveSub Server 1.2+).
struct ComputeSection: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var s: DubSettings
    @EnvironmentObject var link: RemoteLinkState
    @State private var draft = ""

    var body: some View {
        Section("Dịch và đọc trên") {
            Picker("Dịch và đọc trên", selection: Binding(get: { s.compute }, set: { v in
                s.compute = v
                if v == "remote", s.remoteHost.isEmpty { c.scanRemote() }   // chưa có địa chỉ: tự dò luôn
                c.paintLink()
            })) {
                Text("Máy này").tag("local")
                Text("Máy ngoài").tag("remote")
            }
            .pickerStyle(.segmented).labelsHidden()
            if s.useRemote {
                Text(link.text.isEmpty ? "Đang kết nối…" : link.text)
                    .font(.caption).textSelection(.enabled)
                    .foregroundStyle(link.tone == "ok" ? Color.green : link.tone == "bad" ? Color.red
                                     : link.tone == "warn" ? Color.orange : Color.secondary)
                HStack {
                    TextField("Địa chỉ", text: $draft, prompt: Text("IP máy chạy TA-LiveSub Server, ví dụ 192.168.1.20"))
                        .onSubmit(commitHost)
                    Button(link.scanning ? "Đang tìm…" : "Tìm máy") { c.scanRemote() }
                        .disabled(link.scanning)
                        .help("Tìm máy chạy TA-LiveSub Server trong mạng nhà (cổng 8765)")
                }
                if !link.found.isEmpty {
                    Picker("Máy tìm thấy", selection: Binding(get: { s.remoteHost }, set: { s.remoteHost = $0; draft = $0; c.paintLink() })) {
                        ForEach(link.found, id: \.ip) { Text($0.label).tag($0.ip) }
                        if !link.found.contains(where: { $0.ip == s.remoteHost }) { Text(s.remoteHost).tag(s.remoteHost) }
                    }
                }
                Text("Máy ngoài làm phần nặng: model dịch và giọng đọc. Mac chỉ nhận phụ đề, phát giọng và hạ tiếng video. "
                     + "Mất kết nối giữa chừng: giọng tạm đọc trên Mac và app tự nối lại.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { draft = s.remoteHost; c.paintLink() }
        .onChange(of: s.remoteHost) { _, h in if draft != h { draft = h } }
    }

    /// Bỏ "http://", cổng, đường dẫn: chỉ giữ IP / tên máy.
    private func commitHost() {
        var h = draft.trimmingCharacters(in: .whitespaces)
        if let r = h.range(of: "://") { h = String(h[r.upperBound...]) }
        h = String(h.split(separator: "/").first ?? "")
        if let colon = h.lastIndex(of: ":"), !h.contains("]") { h = String(h[..<colon]) }
        draft = h
        if h != s.remoteHost { s.remoteHost = h; c.paintLink() }
    }
}

/// Mục Dịch khi dùng máy ngoài: bộ dịch do server chọn.
struct RemoteTranslatorRow: View {
    @EnvironmentObject var link: RemoteLinkState
    var body: some View {
        Text(link.translatorText).font(.caption)
            .foregroundStyle(link.translatorWarn ? Color.orange : Color.secondary)
    }
}

/// Mục Giọng đọc khi dùng máy ngoài: giọng theo danh sách server gửi về (+ giọng Apple của máy này).
struct RemoteVoiceRows: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var s: DubSettings
    @EnvironmentObject var link: RemoteLinkState

    var body: some View {
        let session = c.remoteSession
        Picker("Bộ đọc", selection: $s.remoteEngine) {
            ForEach(RemoteSynth.engines, id: \.self) { k in
                let ok = session.engineInfo(k)["available"] as? Bool ?? false
                Text((k == "piper" ? SpeechEngineKind.piper.title : SpeechEngineKind.vieneu.title)
                     + (ok || !session.connected ? "" : " (máy ngoài chưa cài)")).tag(k)
            }
            Text("Giọng Apple (máy này)").tag("apple")
        }
        .id(link.voiceSig)
        if s.remoteEngine == "apple" {
            Picker("Giọng", selection: $s.appleVoiceID) {
                Text("Mặc định").tag("")
                ForEach(Speaker.vietnameseVoices(), id: \.identifier) { Text($0.name).tag($0.identifier) }
            }
        } else {
            let voices = session.voices(s.remoteEngine)
            if !voices.isEmpty {
                Picker("Giọng", selection: Binding(get: { c.remoteSynth.voiceID }, set: { s.remoteVoice = $0 })) {
                    Section("Nam") { ForEach(voices.filter(\.male), id: \.id) { v in Text(v.detail.isEmpty ? v.name : "\(v.name) — \(v.detail)").tag(v.id) } }
                    Section("Nữ") { ForEach(voices.filter { !$0.male }, id: \.id) { v in Text(v.detail.isEmpty ? v.name : "\(v.name) — \(v.detail)").tag(v.id) } }
                }
                .id(link.voiceSig + s.remoteEngine)
            }
            if !session.connected {
                Label("Chưa kết nối máy ngoài → tạm đọc bằng giọng trên máy này.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if voices.isEmpty {
                Label("Máy ngoài chưa cài giọng này → tạm đọc bằng giọng trên máy này. Cài giọng trong cửa sổ TA-LiveSub Server trên máy đó (Cài đặt model…).",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Cột phải: video đang lồng tiếng

struct MainPanel: View {
    @EnvironmentObject var c: DubController
    @State private var srtText = ""
    @State private var showInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if (showInput || c.cues.isEmpty) && c.source != .chrome { inputCard } else { HeroCard(onPaste: { showInput = true }) }
            if !c.cues.isEmpty {
                PlayerBar()
                CueList()
            } else {
                EmptyHint().frame(maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("YOUTUBE · CHROME").font(.system(size: 11, weight: .medium)).kerning(5).foregroundStyle(Theme.gold)
                Text("Lồng tiếng Việt").font(Theme.heading(28)).foregroundStyle(.white)
            }
            Spacer()
            RamText().font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text2)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Theme.card))
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Thử với phụ đề SRT")
            TextEditor(text: $srtText)
                .font(.system(.caption, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.cardDeep))
                .frame(minHeight: 120, maxHeight: 200)
                .overlay(alignment: .topLeading) {
                    if srtText.isEmpty {
                        Text("Dán nội dung file .srt / .vtt vào đây… (hoặc mở YouTube trong Chrome và bấm \"Lồng tiếng video này\")")
                            .foregroundStyle(.white.opacity(0.35)).padding(14).allowsHitTesting(false)
                    }
                }
            HStack {
                Button("Mở file…") { openFile() }.buttonStyle(PillButtonStyle())
                if FileManager.default.fileExists(atPath: AppPaths.home.appendingPathComponent("tests/mau-2-phut.srt").path) {
                    Button("File mẫu 2 phút") { loadSample() }.buttonStyle(PillButtonStyle())
                }
                Spacer()
                if !c.cues.isEmpty { Button("Huỷ") { showInput = false }.buttonStyle(PillButtonStyle()) }
                Button("Nạp phụ đề") { if c.load(text: srtText, title: "Phụ đề dán tay") { showInput = false } }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(srtText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .card()
    }

    private func openFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = ["srt", "vtt", "json"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
        guard p.runModal() == .OK, let u = p.url, let t = try? String(contentsOf: u, encoding: .utf8) else { return }
        srtText = t
        if c.load(text: t, title: u.deletingPathExtension().lastPathComponent) { showInput = false }
    }

    private func loadSample() {
        let u = AppPaths.home.appendingPathComponent("tests/mau-2-phut.srt")
        guard let t = try? String(contentsOf: u, encoding: .utf8) else { c.status = "Không thấy \(u.path)"; return }
        srtText = t
        if c.load(text: t, title: "Mẫu 2 phút") { showInput = false }
    }
}

/// Thẻ lớn gradient: video đang lồng tiếng, trạng thái, số liệu.
struct HeroCard: View {
    var onPaste: () -> Void
    @EnvironmentObject var c: DubController
    @EnvironmentObject var live: LiveState

    var body: some View {
        ZStack(alignment: .trailing) {
            // Hoạ tiết chìm phía phải.
            Text("DUB").font(.system(size: 170, weight: .ultraLight))
                .foregroundStyle(.white.opacity(0.07)).offset(x: 60, y: 40)
                .allowsHitTesting(false)
            LogoMark(size: 120).padding(.trailing, 28)
                .shadow(color: .white.opacity(0.35), radius: 16)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(badge).font(.system(size: 10, weight: .semibold)).kerning(2)
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Theme.cyan))
                    if c.source == .chrome {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(.white)
                            .padding(5).background(Circle().fill(Color.black.opacity(0.35)))
                    }
                }
                Text(title).font(Theme.heading(26)).foregroundStyle(.white).lineLimit(2)
                Text(c.status).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2).textSelection(.enabled)
                HStack(spacing: 8) {
                    if !c.cues.isEmpty {
                        Chip(icon: c.isTranslating ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill",
                             text: "Đã dịch \(c.translatedCount)/\(c.cues.count)")
                        Chip(icon: "waveform", text: "Giọng sẵn \(live.voicedAhead) câu", tint: Theme.pink)
                    }
                }
                HStack(spacing: 8) {
                    if !c.cues.isEmpty {
                        Button("Dịch lại") { c.retranslate() }.buttonStyle(PillButtonStyle(prominent: true))
                        Button("Xuất .srt tiếng Việt") { c.exportSRT() }.buttonStyle(PillButtonStyle())
                    }
                    if c.source != .chrome { Button("Dán phụ đề khác") { onPaste() }.buttonStyle(PillButtonStyle()) }
                }
            }
            .padding(.trailing, 170)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(minHeight: 190)
        .background(
            // Vệt sáng vàng sau kính, như mẫu.
            Ellipse().fill(Theme.gold.opacity(0.28)).frame(width: 420, height: 160).blur(radius: 60).offset(x: 160, y: 40)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glass(radius: 24, amount: 0.10)
    }

    private var badge: String {
        if c.source == .chrome { return c.chromeVideoId == nil ? "ĐÃ DỪNG" : "ĐANG LỒNG TIẾNG" }
        return c.cues.isEmpty ? "SẴN SÀNG" : "PHỤ ĐỀ DÁN TAY"
    }

    private var title: String {
        if c.source == .chrome { return c.title.isEmpty ? "Video trên Chrome" : c.title }
        return c.title.isEmpty ? "Chưa có video" : c.title
    }
}

/// Chưa có video: hướng dẫn ngắn.
struct EmptyHint: View {
    var body: some View {
        VStack(spacing: 14) {
            LogoMark(size: 70).opacity(0.85)
            Text("Mở video YouTube trong Chrome").font(Theme.heading(18)).foregroundStyle(.white)
            Text("Bấm biểu tượng TA-LiveDub trên thanh Chrome → \"Lồng tiếng video này\".\nApp tự dịch và đọc giọng Việt theo video.")
                .multilineTextAlignment(.center).font(.system(size: 13)).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
    }
}

/// RAM trống (đổi mỗi 2 s): view riêng để chỉ dòng này vẽ lại.
struct RamText: View {
    @EnvironmentObject var live: LiveState
    var body: some View {
        Text("RAM trống: \(formatBytes(live.ramFree)) / \(formatBytes(Memory.totalBytes))")
    }
}

/// Thanh điều khiển video: phát/dừng, tua, vị trí, tốc độ.
struct PlayerBar: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var live: LiveState
    @State private var dragging: Double?

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Button { c.togglePlay() } label: {
                    Image(systemName: c.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(Theme.accentDiag))
                        .shadow(color: .white.opacity(0.4), radius: 10)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                Button { c.seek(live.now - 5) } label: { Image(systemName: "gobackward.5") }.buttonStyle(.plain)
                Button { c.seek(live.now + 5) } label: { Image(systemName: "goforward.5") }.buttonStyle(.plain)
                Text("\(TimeFormat.short(dragging ?? live.now)) / \(TimeFormat.short(c.duration))")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                Slider(value: Binding(get: { dragging ?? live.now }, set: { dragging = $0 }), in: 0...c.duration) { editing in
                    if !editing, let d = dragging { c.seek(d); dragging = nil }
                }
                .controlSize(.small)
                Picker("", selection: Binding(get: { c.rate }, set: { c.setRate($0) })) {
                    Text("0,75×").tag(0.75); Text("1×").tag(1.0); Text("1,25×").tag(1.25); Text("1,5×").tag(1.5)
                }
                .labelsHidden()
                .frame(width: 76)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            if !c.lagText.isEmpty {
                Text(c.lagText).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card(padding: 12)
    }
}

struct CueList: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var live: LiveState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(text: "Danh sách câu")
                Spacer()
                Text("\(c.cues.count) câu · bấm một câu để nghe").font(.system(size: 11)).foregroundStyle(Theme.text2)
            }
            .padding(.horizontal, 6)
            ScrollViewReader { proxy in
                List(c.cues) { cue in
                    CueRow(cue: cue, text: c.displayText(cue), speaking: c.speakingIndex == cue.id,
                           current: live.currentIndex == cue.id)
                        .equatable()
                        .id(cue.id)
                        .contentShape(Rectangle())
                        .onTapGesture { c.preview(cue.id) }
                }
                .scrollContentBackground(.hidden)
                .onChange(of: c.speakingIndex) { _, i in
                    if let i { withAnimation { proxy.scrollTo(i, anchor: .center) } }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .card(padding: 10)
    }
}

/// Một dòng câu. Không đọc DubController trực tiếp: chỉ vẽ lại khi dữ liệu của chính dòng này đổi.
struct CueRow: View, Equatable {
    let cue: Cue
    let text: String?
    let speaking: Bool
    let current: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(TimeFormat.short(cue.start)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(speaking ? Theme.cyan : Theme.text2).frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(cue.source).font(.system(size: 12)).foregroundStyle(Theme.text2)
                switch cue.state {
                case .pending: Text("…").foregroundStyle(.white.opacity(0.3))
                case .skipped: Text("(không đọc)").font(.caption).foregroundStyle(.white.opacity(0.3))
                default: Text(text ?? "").font(.system(size: 14, weight: speaking ? .medium : .regular))
                        .foregroundStyle(.white)
                }
            }
            Spacer()
            if speaking { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.cyan) }
        }
        .padding(.vertical, 4)
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(speaking ? AnyShapeStyle(LinearGradient(colors: [Theme.gold.opacity(0.22), Color.white.opacity(0.06)],
                                                              startPoint: .leading, endPoint: .trailing))
                      : current ? AnyShapeStyle(Color.white.opacity(0.06)) : AnyShapeStyle(Color.clear))
                .padding(.horizontal, 4)
        )
    }
}

// MARK: - Extension Chrome

struct ExtensionSection: View {
    @EnvironmentObject var c: DubController
    @EnvironmentObject var bridge: BridgeServer

    var body: some View {
        Section("Nguồn: Chrome (extension)") {
            if let err = bridge.lastError {
                Label(err, systemImage: "xmark.octagon").foregroundStyle(.red).font(.caption)
            }
            HStack {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(statusText)
                Spacer()
                if bridge.pairedExtId != nil {
                    Button("Huỷ ghép đôi") { bridge.unpair() }.controlSize(.small)
                }
            }
            if bridge.pairedExtId == nil {
                DisclosureGroup("Cách cài extension (làm 1 lần)", isExpanded: $showGuide) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("1.")
                            Button("Mở trang extension của Chrome") { openChromeExtensions() }
                        }
                        Text("2. Bật \"Developer mode\" ở góc trên bên phải trang đó.")
                        HStack {
                            Text("3.")
                            Button(copied ? "Đã chép ✓" : "Chép đường dẫn thư mục extension") { copyFolderPath() }
                            Button("Xem trong Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([DataLocation.extensionFolder()])
                            }
                        }
                        Text("   Bấm \"Load unpacked\" → nhấn ⌘⇧G → dán (⌘V) → Enter → bấm \"Select\".")
                        Text("4. Ghim biểu tượng TA-LiveDub trên thanh Chrome (hình mảnh ghép), bấm vào nó → \"Ghép đôi với app\" → app hỏi thì bấm Cho phép.")
                        if let chromeMissing { Text(chromeMissing).foregroundStyle(.red) }
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Phụ đề dán tay (SRT) ở khung bên phải vẫn dùng được để thử.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @State private var showGuide = true
    @State private var copied = false
    @State private var chromeMissing: String?

    /// Mở chrome://extensions trong Chrome (trang chrome:// chỉ Chrome mở được, không mở qua trình duyệt mặc định).
    private func openChromeExtensions() {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            chromeMissing = "Không thấy Google Chrome trên máy. Cài Chrome rồi thử lại."
            return
        }
        chromeMissing = nil
        NSWorkspace.shared.open([URL(string: "chrome://extensions/")!], withApplicationAt: chrome,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private func copyFolderPath() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(DataLocation.extensionFolder().path, forType: .string)
        copied = true
        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); copied = false }
    }

    private var connected: Bool { bridge.socketCount > 0 }

    private var color: Color {
        if !bridge.isRunning { return .red }
        if bridge.pairedExtId == nil { return .orange }
        return connected ? .green : .yellow
    }

    private var statusText: String {
        if !bridge.isRunning { return "Cầu nối chưa chạy" }
        if bridge.pairedExtId == nil { return "Chưa ghép đôi extension" }
        return connected ? "Extension đã kết nối" : "Đã ghép đôi · chưa mở YouTube"
    }
}
