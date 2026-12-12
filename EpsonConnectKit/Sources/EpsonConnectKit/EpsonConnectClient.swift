import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Epson Connect REST 客户端。
///
/// 全流程：
///   1. signIn(email:password:)            → OAuth2 令牌
///   2. printers()                          → 账号下已注册的设备
///   3. createJob(...)                      → job_id + upload_uri
///   4. upload(ticket:fileURL:)             → 把 PDF/JPEG 传上去
///   5. startJob(printerID:jobID:)          → 真正下发打印
///   6. jobStatus(printerID:jobID:)         → 轮询
///
/// 用 actor 保证令牌刷新不会并发打架。
public actor EpsonConnectClient {

    public struct Config: Sendable {
        public var baseURL: URL
        public var clientID: String
        public var clientSecret: String
        public var userAgent: String
        /// 单文件上限，Epson 服务端限制 100 MB，这里留余量
        public var maxUploadBytes: Int

        public init(baseURL: URL = URL(string: "https://api.epsonconnect.com")!,
                    clientID: String,
                    clientSecret: String,
                    userAgent: String = "EpsonConnectIOS/1.0 (Swift)",
                    maxUploadBytes: Int = 100 * 1024 * 1024) {
            self.baseURL = baseURL
            self.clientID = clientID
            self.clientSecret = clientSecret
            self.userAgent = userAgent
            self.maxUploadBytes = maxUploadBytes
        }
    }

    /// 阶段回调，UI 层拿来更新进度条文案
    public enum Phase: Sendable {
        case authenticating
        case creatingJob(jobID: String?)
        case uploading(bytes: Int)
        case starting(jobID: String)
        case polling(status: EpsonJobStatus)
    }

    private let config: Config
    private let session: URLSession
    private var token: EpsonToken?

    public init(config: Config) {
        self.config = config
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 30   // 大文件上传给足时间
        cfg.httpAdditionalHeaders = ["Accept": "application/json"]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - 令牌

    /// 用 Epson Connect 账号换令牌。subject=printer 表示 printer 作用域。
    @discardableResult
    public func signIn(email: String, password: String) async throws -> EpsonToken {
        guard !config.clientID.isEmpty, !config.clientSecret.isEmpty else {
            throw EpsonAPIError(kind: .precondition, message: "client_id / client_secret 未配置")
        }
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("api/1/printing/oauth2/auth/token"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "subject", value: "printer")]

        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8",
                     forHTTPHeaderField: "Content-Type")
        req.setValue(basicAuth(), forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")

        let form = [
            "grant_type": "password",
            "username": email,
            "password": password
        ]
        req.httpBody = form
            .map { "\(urlEscape($0.key))=\(urlEscape($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, resp) = try await send(req)
        try validate(resp, data)
        let t = try decodeToken(data)
        self.token = t
        return t
    }

    /// 用 refresh_token 续期
    @discardableResult
    public func refresh() async throws -> EpsonToken {
        guard let current = token, !current.refreshToken.isEmpty else {
            throw EpsonAPIError(kind: .precondition, message: "没有可用的 refresh_token，请重新登录")
        }
        var comps = URLComponents(url: config.baseURL.appendingPathComponent("api/1/printing/oauth2/auth/token"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "subject", value: "printer")]

        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8",
                     forHTTPHeaderField: "Content-Type")
        req.setValue(basicAuth(), forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = "grant_type=refresh_token&refresh_token=\(urlEscape(current.refreshToken))"
            .data(using: .utf8)

        let (data, resp) = try await send(req)
        try validate(resp, data)
        let t = try decodeToken(data)
        self.token = t
        return t
    }

    public func adopt(token t: EpsonToken) { self.token = t }
    public func currentToken() -> EpsonToken? { token }
    public func signOut() { token = nil }

    /// 保证拿到一个未过期令牌，必要时自动续期
    private func validToken() async throws -> EpsonToken {
        guard let t = token else {
            throw EpsonAPIError(kind: .precondition, message: "尚未登录")
        }
        if t.isExpired { return try await refresh() }
        return t
    }

    // MARK: - 打印机

    public func printers() async throws -> [EpsonPrinter] {
        let t = try await validToken()
        var req = URLRequest(url: config.baseURL.appendingPathComponent("api/1/printing/printers"))
        req.httpMethod = "GET"
        req.setValue(t.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await send(req)
        try validate(resp, data)
        return try decodePrinters(data)
    }

    // MARK: - 建单

    public func createJob(printerID: String,
                          jobName: String,
                          settings: EpsonPrintSettings,
                          fileURL: URL) async throws -> EpsonJobTicket {
        let t = try await validToken()
        let size = try fileSize(fileURL)
        guard size <= config.maxUploadBytes else {
            throw EpsonAPIError(kind: .localFile,
                                message: "文件 \(size / 1024 / 1024) MB，超过上限 \(config.maxUploadBytes / 1024 / 1024) MB")
        }

        let path = "api/1/printing/printers/\(printerID)/jobs"
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(t.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONEncoder().encode(
            CreateJobRequest(jobName: jobName, settings: settings))

        let (data, resp) = try await send(req)
        try validate(resp, data)
        do {
            return try JSONDecoder().decode(EpsonJobTicket.self, from: data)
        } catch {
            throw EpsonAPIError(kind: .decoding,
                                status: (resp as? HTTPURLResponse)?.statusCode,
                                message: "建单响应解析失败：\(error.localizedDescription)",
                                body: String(data: data, encoding: .utf8))
        }
    }

    // MARK: - 上传

    /// 上传到建单返回的 upload_uri。该 URI 已带签名，不需要 Authorization 头。
    public func upload(ticket: EpsonJobTicket,
                       fileURL: URL,
                       mimeType: String) async throws {
        let boundary = "----EpsonConnectBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let tmp = try MultipartFileBuilder(boundary: boundary)
            .build(fieldName: "file",
                   fileURL: fileURL,
                   mimeType: mimeType,
                   filename: safeFilename(fileURL, mimeType: mimeType))
        defer { try? FileManager.default.removeItem(at: tmp) }

        var req = URLRequest(url: ticket.uploadURI)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)",
                     forHTTPHeaderField: "Content-Type")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        let bodySize = try fileSize(tmp)
        req.setValue(String(bodySize), forHTTPHeaderField: "Content-Length")

        let (data, resp) = try await uploadFile(req, from: tmp)
        try validate(resp, data)
    }

    // MARK: - 下发

    public func startJob(printerID: String, jobID: String) async throws {
        let t = try await validToken()
        let path = "api/1/printing/printers/\(printerID)/jobs/\(jobID)/print"
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(t.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = Data("{}".utf8)

        let (data, resp) = try await send(req)
        try validate(resp, data)
    }

    public func jobStatus(printerID: String, jobID: String) async throws -> EpsonJobStatus {
        let t = try await validToken()
        let path = "api/1/printing/printers/\(printerID)/jobs/\(jobID)/status"
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path))
        req.httpMethod = "GET"
        req.setValue(t.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await send(req)
        try validate(resp, data)
        return (try? JSONDecoder().decode(EpsonJobStatus.self, from: data)) ?? .unknown
    }

    public func cancelJob(printerID: String, jobID: String) async throws {
        let t = try await validToken()
        let path = "api/1/printing/printers/\(printerID)/jobs/\(jobID)/cancel"
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue(t.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue(config.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await send(req)
        try validate(resp, data)
    }

    // MARK: - 一条龙

    /// 建单 → 上传 → 下发 → 轮询，全程通过 onPhase 报告进度。
    @discardableResult
    public func print(fileURL: URL,
                      mimeType: String,
                      printerID: String,
                      jobName: String,
                      settings: EpsonPrintSettings,
                      pollInterval: TimeInterval = 2,
                      timeout: TimeInterval = 300,
                      onPhase: (@Sendable (Phase) -> Void)? = nil) async throws -> EpsonJobStatus {

        onPhase?(.creatingJob(jobID: nil))
        let ticket = try await createJob(printerID: printerID,
                                         jobName: jobName,
                                         settings: settings,
                                         fileURL: fileURL)
        onPhase?(.creatingJob(jobID: ticket.jobID))

        let incomingSize = try fileSize(fileURL)
        onPhase?(.uploading(bytes: incomingSize))
        try await upload(ticket: ticket, fileURL: fileURL, mimeType: mimeType)

        onPhase?(.starting(jobID: ticket.jobID))
        try await startJob(printerID: printerID, jobID: ticket.jobID)

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let st = try await jobStatus(printerID: printerID, jobID: ticket.jobID)
            onPhase?(.polling(status: st))
            if st.isTerminal { return st }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        return .unknown
    }

    // MARK: - 底层

    private func send(_ req: URLRequest) async throws -> (Data, URLResponse) {
        #if canImport(FoundationNetworking)
        // corelibs-foundation（Windows / Linux）没有 URLSession.data(for:)，
        // 用 dataTask + continuation 等价实现，保证这套代码在非 Apple 平台也能编译。
        do {
            return try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let task = session.dataTask(with: req) { data, resp, err in
                    if let err {
                        cont.resume(throwing: err)
                        return
                    }
                    cont.resume(returning: (data ?? Data(), resp ?? Self.emptyResponse(req)))
                }
                task.resume()
            }
        } catch {
            throw EpsonAPIError(kind: .transport,
                                message: "网络请求失败：\(error.localizedDescription)")
        }
        #else
        do {
            return try await session.data(for: req)
        } catch {
            throw EpsonAPIError(kind: .transport,
                                message: "网络请求失败：\(error.localizedDescription)")
        }
        #endif
    }

    private func uploadFile(_ req: URLRequest, from file: URL) async throws -> (Data, URLResponse) {
        #if canImport(FoundationNetworking)
        do {
            return try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let task = session.uploadTask(with: req, fromFile: file) { data, resp, err in
                    if let err {
                        cont.resume(throwing: err)
                        return
                    }
                    cont.resume(returning: (data ?? Data(), resp ?? Self.emptyResponse(req)))
                }
                task.resume()
            }
        } catch {
            throw EpsonAPIError(kind: .transport,
                                message: "上传失败：\(error.localizedDescription)")
        }
        #else
        return try await session.upload(for: req, fromFile: file)
        #endif
    }

    private static func emptyResponse(_ req: URLRequest) -> URLResponse {
        URLResponse(url: req.url ?? URL(string: "https://api.epsonconnect.com")!,
                    mimeType: nil,
                    expectedContentLength: 0,
                    textEncodingName: nil)
    }

    private func validate(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw EpsonAPIError.from(status: http.statusCode, data: data)
        }
    }

    private func basicAuth() -> String {
        let raw = "\(config.clientID):\(config.clientSecret)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    private func decodeToken(_ data: Data) throws -> EpsonToken {
        do {
            let decoded = try JSONDecoder().decode(EpsonToken.self, from: data)
            // 服务端不带 obtained_at，强制刷新为现在
            return EpsonToken(accessToken: decoded.accessToken,
                              refreshToken: decoded.refreshToken,
                              expiresIn: decoded.expiresIn,
                              tokenType: decoded.tokenType,
                              obtainedAt: Date())
        } catch {
            throw EpsonAPIError(kind: .decoding,
                                message: "令牌响应解析失败：\(error.localizedDescription)",
                                body: String(data: data, encoding: .utf8))
        }
    }

    /// 打印机列表可能是裸数组，也可能包在 {"printers":[...]} 里，两种都吃。
    private func decodePrinters(_ data: Data) throws -> [EpsonPrinter] {
        let dec = JSONDecoder()
        if let arr = try? dec.decode([EpsonPrinter].self, from: data) {
            return arr
        }
        if let raw = try? JSONSerialization.jsonObject(with: data),
           let obj = raw as? [String: Any] {
            for key in ["printers", "items", "results", "data"] {
                guard let list = obj[key] else { continue }
                guard let sub = try? JSONSerialization.data(withJSONObject: list) else { continue }
                if let arr = try? dec.decode([EpsonPrinter].self, from: sub) {
                    return arr
                }
            }
        }
        throw EpsonAPIError(kind: .decoding,
                            message: "打印机列表解析失败",
                            body: String(data: data, encoding: .utf8))
    }

    private func fileSize(_ url: URL) throws -> Int {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw EpsonAPIError(kind: .localFile,
                                message: "读不到文件：\(url.lastPathComponent)")
        }
        guard let n = attrs[.size] as? NSNumber else {
            throw EpsonAPIError(kind: .localFile, message: "文件大小未知")
        }
        return n.intValue
    }

    private func safeFilename(_ url: URL, mimeType: String) -> String {
        let base = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: " ", with: "_")
        let ext: String
        if !url.pathExtension.isEmpty {
            ext = url.pathExtension.lowercased()
        } else {
            switch mimeType {
            case "application/pdf": ext = "pdf"
            case "image/jpeg": ext = "jpg"
            case "image/png": ext = "png"
            default: ext = "bin"
            }
        }
        return "\(base.isEmpty ? "document" : base).\(ext)"
    }

    private func urlEscape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
