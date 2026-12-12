import SwiftUI
import EpsonConnectKit

@main
struct EpsonConnectApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .task { await state.restoreSession() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        TabView {
            PrinterListView()
                .tabItem { Label("打印机", systemImage: "printer") }

            SettingsView()
                .tabItem { Label("账号", systemImage: "person.crop.circle") }

            LogView()
                .tabItem { Label("日志", systemImage: "text.alignleft") }
        }
    }
}

// MARK: - 日志页

private struct LogRow: Identifiable {
    let id: Int
    let text: String
}

struct LogView: View {
    @EnvironmentObject private var state: AppState

    private var rows: [LogRow] {
        state.log.enumerated()
            .map { LogRow(id: $0.offset, text: $0.element) }
            .reversed()
    }

    var body: some View {
        NavigationView {
            List(rows) { row in
                Text(row.text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            .listStyle(.plain)
            .navigationTitle("运行日志")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { state.clearLog() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
