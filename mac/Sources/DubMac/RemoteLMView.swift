#if canImport(DubCore)
import DubCore
#endif
import SwiftUI

/// Các dòng trong mục "Dịch" khi chọn "Máy khác": tìm / nhập máy chạy LM Studio, chọn model, dịch thử.
struct RemoteLMRows: View {
    @EnvironmentObject var s: DubSettings
    @StateObject private var lm = RemoteLM()
    @State private var showToken = false

    var body: some View {
        Text("Dùng LM Studio của một máy khác cùng mạng Wi-Fi để dịch — máy này không cần tải model.\nMáy kia: mở LM Studio → tab Developer → bật **Start Server** và **Serve on Local Network**.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        // 1. Tự tìm
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    Task { await lm.scan() }
                } label: {
                    Label(lm.scanning ? "Đang tìm trong mạng…" : "Tự tìm máy có LM Studio", systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(lm.scanning)
                if lm.scanning { ProgressView().controlSize(.small) }
            }
            ForEach(lm.found) { f in
                Button {
                    s.lanURL = f.host
                    connect()
                } label: {
                    HStack {
                        Image(systemName: f.isThisMac ? "laptopcomputer" : "desktopcomputer")
                        Text(f.host + (f.isThisMac ? " (máy này)" : "")).monospacedDigit()
                        Spacer()
                        Text("\(f.models) model").foregroundStyle(.secondary)
                        if RemoteLM.normalize(s.lanURL) == f.base { Image(systemName: "checkmark").foregroundStyle(.green) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4).padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            }
            if lm.scanned && !lm.scanning && lm.found.isEmpty {
                Text("Không thấy máy nào. Kiểm tra máy kia đã bật Server + \"Serve on Local Network\", hoặc nhập IP bên dưới.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }

        // 2. Hoặc nhập tay
        HStack {
            TextField("Địa chỉ máy kia", text: $s.lanURL, prompt: Text("vd 192.168.1.20"))
                .onSubmit { connect() }
            Button("Kết nối") { connect() }
                .disabled(s.lanURL.trimmingCharacters(in: .whitespaces).isEmpty || lm.status == .checking)
        }

        statusRow

        if !lm.models.isEmpty {
            Picker("Model dịch", selection: $s.lanModel) {
                if !lm.models.contains(where: { $0.id == s.lanModel }) { Text("Chọn model…").tag(s.lanModel) }
                ForEach(lm.models) { m in
                    Text(m.id + (m.loaded == true ? " · đã nạp" : "")).tag(m.id)
                }
            }
            HStack {
                Button(lm.testing ? "Đang dịch thử…" : "Dịch thử một câu") {
                    Task { await lm.test(url: s.lanURL, model: s.lanModel, key: s.lanKey) }
                }
                .disabled(lm.testing || s.lanModel.isEmpty)
                if lm.testing { ProgressView().controlSize(.small) }
            }
            if let r = lm.testResult {
                Text(r).font(.caption).foregroundStyle(r.hasPrefix("✓") ? Color.green : Color.red)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }

        DisclosureGroup("API token (chỉ khi máy kia bật yêu cầu token)", isExpanded: $showToken) {
            SecureField("Token", text: $s.lanKey)
        }
        .font(.callout)
        .task {
            showToken = !s.lanKey.isEmpty
            if !s.lanURL.isEmpty { connect() }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch lm.status {
        case .idle:
            EmptyView()
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("Đang kết nối…").font(.caption) }
        case .ok(let text):
            Label(text, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func connect() {
        Task {
            s.lanURL = s.lanURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard await lm.check(url: s.lanURL, key: s.lanKey) else { return }
            // Chưa chọn model (hoặc model cũ không còn) → chọn model đang nạp sẵn, không thì model đầu tiên.
            if !lm.models.contains(where: { $0.id == s.lanModel }) {
                s.lanModel = (lm.models.first { $0.loaded == true } ?? lm.models[0]).id
            }
        }
    }
}
