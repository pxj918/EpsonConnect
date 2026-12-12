import SwiftUI
import EpsonConnectKit

struct PrinterListView: View {
    @EnvironmentObject private var state: AppState
    @State private var showComposer = false

    var body: some View {
        NavigationView {
            Group {
                if !state.signedIn {
                    emptyState
                } else if state.printers.isEmpty {
                    emptyState
                } else {
                    List {
                        Section {
                            ForEach(state.printers) { p in
                                Button {
                                    state.selectedPrinter = p
                                } label: {
                                    row(for: p)
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text("账号下的设备")
                        } footer: {
                            Text("选一台，然后点右上角「打印」挑文件。")
                                .font(.caption2)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("我的打印机")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Task { await state.loadPrinters() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(!state.signedIn || state.isBusy)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("打印") { showComposer = true }
                        .disabled(state.selectedPrinter == nil)
                }
            }
            .sheet(isPresented: $showComposer) {
                if let printer = state.selectedPrinter {
                    PrintComposerView(printer: printer)
                        .environmentObject(state)
                }
            }
            .overlay(alignment: .bottom) {
                if state.isBusy {
                    busyBar
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func row(for p: EpsonPrinter) -> some View {
        HStack(spacing: 12) {
            Image(systemName: state.selectedPrinter?.id == p.id
                  ? "printer.fill" : "printer")
                .font(.title2)
                .foregroundStyle(state.selectedPrinter?.id == p.id
                                 ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(p.name ?? "未命名设备")
                    .font(.body.weight(.medium))
                Text(p.id)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            statusBadge(p.status)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    private func statusBadge(_ status: String?) -> some View {
        let (text, color): (String, Color) = {
            switch (status ?? "").lowercased() {
            case "idle", "ready", "standby": return ("空闲", .green)
            case "printing", "busy":         return ("打印中", .orange)
            case "error", "offline":         return ("离线", .red)
            default:                          return (status ?? "未知", .gray)
            }
        }()
        return Text(text)
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var busyBar: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(state.phaseText.isEmpty ? "处理中…" : state.phaseText)
                .font(.caption)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.thinMaterial, in: Capsule())
        .padding(.bottom, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: state.signedIn ? "printer.dotmatrix" : "person.badge.key")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text(state.signedIn ? "这个账号下没有已注册的打印机" : "先去「账号」页登录")
                .font(.headline)
            Text(state.signedIn
                 ? "在 Epson Smart Panel 或 epsonconnect.com 里把打印机注册到同一账号，再回来刷新。"
                 : "填 client_id / client_secret 和 Epson 账号邮箱密码。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
