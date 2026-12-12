import Foundation

/// 所有对外抛出的错误统一收敛到这里，方便 UI 层直接展示 message。
public struct EpsonAPIError: Error, LocalizedError, Sendable {

    public enum Kind: Sendable {
        /// 网络层失败（DNS / TLS / 超时）
        case transport
        /// HTTP 非 2xx
        case http
        /// 2xx 但响应体不是预期 JSON
        case decoding
        /// 本地文件读不了 / 太大 / 扩展名不认识
        case localFile
        /// 业务前置条件不满足（没登录、没选打印机）
        case precondition
    }

    public let kind: Kind
    public let status: Int?
    public let code: String?
    public let message: String
    public let body: String?

    public init(kind: Kind,
                status: Int? = nil,
                code: String? = nil,
                message: String,
                body: String? = nil) {
        self.kind = kind
        self.status = status
        self.code = code
        self.message = message
        self.body = body
    }

    public var errorDescription: String? {
        var s = message
        if let status { s = "HTTP \(status) · " + s }
        if let code, !code.isEmpty { s += " [\(code)]" }
        return s
    }

    /// Epson 的错误体形如 {"code":"...","message":"..."}
    static func from(status: Int, data: Data) -> EpsonAPIError {
        let body = String(data: data, encoding: .utf8) ?? "<\(data.count) bytes>"
        if let raw = try? JSONSerialization.jsonObject(with: data),
           let obj = raw as? [String: Any] {
            let code = obj["code"] as? String
            let msg = (obj["message"] as? String)
                ?? (obj["error_description"] as? String)
                ?? (obj["error"] as? String)
            if let msg {
                return EpsonAPIError(kind: .http, status: status, code: code, message: msg, body: body)
            }
        }
        return EpsonAPIError(kind: .http, status: status, message: "服务端返回非预期内容", body: body)
    }
}
