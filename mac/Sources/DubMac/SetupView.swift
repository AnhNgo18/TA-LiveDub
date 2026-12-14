import AppKit
import SwiftUI

/// Trang "Cài đặt model & giọng đọc": chọn thư mục lưu, tích model AI và giọng cần dùng, app tự tải và cài.
struct SetupView: View {
    @ObservedObject var setup: SetupManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cài đặt model AI & giọng đọc").font(.title2.bold())
                Text("Tích chọn mục muốn dùng, app tự tải và cài. Cần mạng trong lúc tải; tải xong dịch và đọc hoàn toàn trên máy.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Không muốn tải model dịch? Bấm \"Để sau\" rồi chọn Dịch → **Máy khác** để dùng LM Studio của máy khác cùng mạng.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Thư mục lưu dữ liệu", systemImage: "folder").font(.headline)
                    Text(setup.root.path)
                        .font(.callout.monospaced()).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                    HStack {
                        Button("Chọn thư mục…") { setup.chooseFolder() }.disabled(setup.busy)
                        Button("Mở trong Finder") {
                            try? FileManager.default.createDirectory(at: setup.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([setup.root])
                        }
                        Spacer()
                        Text("Ổ đĩa còn trống: \(formatBytes(setup.freeBytes))").foregroundStyle(.secondary)
                    }
                    if let ls = DataLocation.liveSub {
                        Text("Máy đã có TA-LiveSub: phần đã tải ở \(ls.path) được dùng chung, không tải lại.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(6)
            }

            Text("Model AI dịch (chọn ít nhất 1)").font(.headline)
            VStack(spacing: 8) {
                ForEach(SetupItem.models) { SetupRow(item: $0, setup: setup) }
            }
            Text("Giọng đọc (không cài thì dùng giọng Apple có sẵn)").font(.headline)
            VStack(spacing: 8) {
                ForEach(SetupItem.voices) { SetupRow(item: $0, setup: setup) }
            }

            if !setup.lastLine.isEmpty {
                Text(setup.lastLine).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.tail)
            }

            Divider()
            HStack {
                let need = setup.neededBytes
                let enough = need < setup.freeBytes
                if need > 0 {
                    Text("Cần tải khoảng \(formatBytes(need))")
                        .foregroundStyle(enough ? Color.secondary : Color.red)
                    if !enough { Text("— ổ đĩa không đủ chỗ").foregroundStyle(.red) }
                } else if setup.allInstalled {
                    Label("Đã cài đủ tất cả", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                }
                Spacer()
                if setup.busy {
                    Button("Dừng tải") { setup.cancel() }
                } else {
                    Button(setup.hasAnyModel ? "Đóng" : "Để sau") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Button("Tải và cài đặt") { setup.install() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(setup.busy || need == 0 || !enough)
            }
        }
        .padding(24)
        .frame(width: 640)
    }
}

private struct SetupRow: View {
    let item: SetupItem
    @ObservedObject var setup: SetupManager

    var body: some View {
        let state = setup.states[item] ?? .notInstalled
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: Binding(
                get: { state.isInstalled || setup.selected.contains(item) },
                set: { setup.toggle(item, $0) }
            ))
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(setup.busy || state.isInstalled)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.headline)
                    if item.recommended { Text("Đề xuất").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2))) }
                    Spacer()
                    switch state {
                    case .installed(let shared):
                        Label(shared ? "Có sẵn" : "Đã cài", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .notInstalled:
                        Text("~\(formatBytes(item.bytes))").foregroundStyle(.secondary)
                    case .working:
                        ProgressView().controlSize(.small)
                    case .failed:
                        Label("Lỗi", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                Text(item.detail).font(.callout).foregroundStyle(.secondary)
                switch state {
                case .working(let text, let fraction):
                    if let fraction { ProgressView(value: fraction) }
                    Text(text).font(.caption).foregroundStyle(.secondary)
                case .failed(let msg):
                    Text(msg + " Bấm \"Tải và cài đặt\" để thử lại.").font(.caption).foregroundStyle(.red)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                default:
                    EmptyView()
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
    }
}
