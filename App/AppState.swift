import Foundation
import SwiftUI
import EpsonConnectKit

@MainActor
final class AppState: ObservableObject {

    // MARK: 配置（UserDefaults 持久化，密码不落盘）
    //
    // 注意：这里故意不用 didSet。@Published 的 didSet 触发时读取 self.clientID
    // 拿到的还是旧值（属性包装器已知行为），会造成「改完凭据还是用旧的登录」。
    // 改为在 signIn 里显式落盘 + 重建 client。

    @Published var clientID: String = UserDefaults.standard.string(forKey: "epson.clientID") ?? ""
    @Published var clientSecret: String = UserDefaults.standard.string(forKey: "epson.clientSecret") ?? ""
    @Published var email: String = UserDefaults.standard.string(forKey: "epson.email") ?? ""

    // MARK: 运行状态

    @Published private(set) var isBusy = false
    @Published private(set) var phaseText = ""
    @Published private(set) var printers: [EpsonPrinter] = []
    @Published var selectedPrinter: EpsonPrinter?
    @Published private(set) var signedIn = false
    @Published private(set) var log: [String] = []
    @Published var lastError: String?

    private var client: EpsonConnectClient
    private let store: EpsonTokenStore = KeychainTokenStore()

    init() {
        let cfg = EpsonConnectClient.Config(
            clientID: UserDefaults.standard.string(forKey: "epson.clientID") ?? "",
            clientSecret: UserDefaults.standard.string(forKey: "epson.clientSecret") ?? ""
        )
        self.client = EpsonConnectClient(config: cfg)
    }

    private func persistConfig() {
        let d = UserDefaults.standard
        d.set(clientID, forKey: "epson.clientID")
        d.set(clientSecret, forKey: "epson.clientSecret")
        d.set(email, forKey: "epson.email")
    }

    /// 用当前界面上的凭据重建客户端，丢弃旧令牌
    private func rebuildClient() {
        let cfg = EpsonConnectClient.Config(clientID: clientID, clientSecret: clientSecret)
        client = EpsonConnectClient(config: cfg)
        signedIn = false
    }

    // MARK: 日志

    func append(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        log.append("[\(f.string(from: Date()))] \(s)")
        if log.count > 600 { log.removeFirst(log.count - 600) }
    }

    func clearLog() { log.removeAll() }

    // MARK: 会话

    /// 冷启动时把 Keychain 里的令牌捡回来，能直接用就不必重新输密码
    func restoreSession() async {
        guard let cached = store.load() else {
            append("没有缓存令牌")
            return
        }
        await client.adopt(token: cached)
        if cached.isExpired {
            append("缓存令牌已过期，尝试续期…")
            do {
                let fresh = try await client.refresh()
                store.save(fresh)
                signedIn = true
                append("续期成功，有效期 \(fresh.expiresIn)s")
            } catch {
                append("续期失败：\(describe(error))")
                store.save(nil)
                signedIn = false
            }
        } else {
            signedIn = true
            append("复用缓存令牌，剩余 \(Int(cached.expiresAt.timeIntervalSinceNow))s")
        }
    }

    func signIn(password: String) async {
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            lastError = "先填 client_id 和 client_secret"
            return
        }
        guard !email.isEmpty, !password.isEmpty else {
            lastError = "邮箱和密码都要填"
            return
        }
        persistConfig()
        rebuildClient()
        await run("登录") {
            let t = try await self.client.signIn(email: self.email, password: password)
            self.store.save(t)
            self.signedIn = true
            self.append("令牌到手，有效期 \(t.expiresIn)s")
            await self.loadPrinters()
        }
    }

    func signOut() {
        store.save(nil)
        Task { await client.signOut() }
        signedIn = false
        printers = []
        selectedPrinter = nil
        append("已退出")
    }

    // MARK: 打印机

    func loadPrinters() async {
        await run("拉取打印机") {
            let list = try await self.client.printers()
            self.printers = list
            if self.selectedPrinter == nil { self.selectedPrinter = list.first }
            self.append("找到 \(list.count) 台设备")
            for p in list {
                self.append("  · \(p.name ?? "未命名")  id=\(p.id)  status=\(p.status ?? "-")")
            }
        }
    }

    // MARK: 打印

    func printFile(at url: URL, settings: EpsonPrintSettings) async {
        guard let printer = selectedPrinter else {
            lastError = "先选一台打印机"
            return
        }

        // fileImporter 给的是沙盒外的 URL，必须开安全作用域
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let mime = Self.mimeType(for: url)
        await run("提交打印") {
            self.append("文件 \(url.lastPathComponent)  (\(mime))")
            let status = try await self.client.print(
                fileURL: url,
                mimeType: mime,
                printerID: printer.id,
                jobName: url.deletingPathExtension().lastPathComponent,
                settings: settings,
                pollInterval: 2,
                timeout: 300
            ) { [weak self] phase in
                Task { @MainActor in self?.phaseText = Self.describe(phase) }
            }
            self.append("任务结束：\(status.displayName)")
            self.phaseText = "完成 · \(status.displayName)"
        }
    }

    // MARK: 包装

    private func run(_ name: String, _ body: @escaping () async throws -> Void) async {
        isBusy = true
        lastError = nil
        phaseText = name
        append("▶︎ \(name)")
        do {
            try await body()
        } catch {
            let msg = describe(error)
            lastError = msg
            append("✗ \(msg)")
        }
        isBusy = false
    }

    private func describe(_ error: Error) -> String {
        if let e = error as? EpsonAPIError {
            var s = e.message
            if let st = e.status { s = "HTTP \(st) · " + s }
            if let c = e.code { s += " [\(c)]" }
            if let body = e.body, !body.isEmpty { s += "\n\(body.prefix(600))" }
            return s
        }
        return error.localizedDescription
    }

    nonisolated static func describe(_ p: EpsonConnectClient.Phase) -> String {
        switch p {
        case .authenticating:            return "认证中…"
        case .creatingJob(let id):       return id.map { "已建单 \($0)，准备上传" } ?? "建单中…"
        case .uploading(let bytes):      return "上传中 \(bytes / 1024) KB…"
        case .starting(let id):          return "下发任务 \(id)…"
        case .polling(let st):           return "状态：\(st.displayName)"
        }
    }

    nonisolated static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "pdf":        return "application/pdf"
        case "jpg", "jpeg": return "image/jpeg"
        case "png":        return "image/png"
        case "heic":       return "image/heic"
        case "tif", "tiff": return "image/tiff"
        default:           return "application/octet-stream"
        }
    }
}
