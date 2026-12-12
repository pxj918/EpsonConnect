import Foundation

// MARK: - 令牌

/// Epson Connect 的 OAuth2 令牌。
/// 服务端返回 access_token / refresh_token / expires_in / token_type，
/// 本地额外记录 obtainedAt 用于算过期。因为 obtainedAt 不在 JSON 里，
/// 必须手写 init(from:)，不能用合成实现。
public struct EpsonToken: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String
    public let expiresIn: Int
    public let tokenType: String
    public let obtainedAt: Date

    public init(accessToken: String,
                refreshToken: String,
                expiresIn: Int,
                tokenType: String,
                obtainedAt: Date = Date()) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.tokenType = tokenType
        self.obtainedAt = obtainedAt
    }

    enum CodingKeys: String, CodingKey {
        case accessToken  = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn    = "expires_in"
        case tokenType    = "token_type"
        case obtainedAt   = "obtained_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken  = try c.decode(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        expiresIn    = try c.decodeIfPresent(Int.self, forKey: .expiresIn) ?? 3600
        tokenType    = try c.decodeIfPresent(String.self, forKey: .tokenType) ?? "bearer"
        // 缓存里存了就用缓存的，没有就当作刚拿到
        obtainedAt   = try c.decodeIfPresent(Date.self, forKey: .obtainedAt) ?? Date()
    }

    /// 提前 90 秒判过期，避免请求发出瞬间刚好失效。
    public var expiresAt: Date { obtainedAt.addingTimeInterval(TimeInterval(max(0, expiresIn - 90))) }
    public var isExpired: Bool { Date() >= expiresAt }
    public var authorizationHeader: String { "\(tokenType) \(accessToken)" }
}

// MARK: - 打印机

/// /api/1/printing/printers 返回的一台设备。
/// 字段宽松解码：不同固件版本给的键不完全一样，缺了就留 nil。
public struct EpsonPrinter: Identifiable, Sendable, Hashable, Decodable {
    public let id: String
    public let name: String?
    public let status: String?
    public let model: String?
    public let connected: Bool?
    /// 原始 JSON，调试面板用
    public let raw: [String: String]

    enum CodingKeys: String, CodingKey {
        case id, name, status, model, connected
    }

    public init(id: String,
                name: String? = nil,
                status: String? = nil,
                model: String? = nil,
                connected: Bool? = nil,
                raw: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.status = status
        self.model = model
        self.connected = connected
        self.raw = raw
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let any = try AnyCodingKeyContainer(from: decoder)

        // id 有时叫 id，有时叫 printer_id / device_id
        guard let finalID = (try? c.decode(String.self, forKey: .id))
                ?? any.string("printer_id")
                ?? any.string("device_id") else {
            throw DecodingError.keyNotFound(
                CodingKeys.id,
                .init(codingPath: decoder.codingPath,
                      debugDescription: "打印机对象里没有 id / printer_id / device_id"))
        }

        id        = finalID
        name      = try? c.decode(String.self, forKey: .name)
        status    = try? c.decode(String.self, forKey: .status)
        model     = try? c.decode(String.self, forKey: .model)
        connected = try? c.decode(Bool.self, forKey: .connected)
        raw       = any.values
    }
}

// MARK: - 建单返回

/// POST /printers/{id}/jobs 的响应。upload_uri 已经是带签名的完整地址。
public struct EpsonJobTicket: Sendable, Decodable {
    public let jobID: String
    public let uploadURI: URL

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case uploadURI = "upload_uri"
    }

    public init(jobID: String, uploadURI: URL) {
        self.jobID = jobID
        self.uploadURI = uploadURI
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobID = try c.decode(String.self, forKey: .jobID)
        let s = try c.decode(String.self, forKey: .uploadURI)
        guard let u = URL(string: s) else {
            throw DecodingError.dataCorruptedError(forKey: .uploadURI, in: c,
                                                   debugDescription: "upload_uri 不是合法 URL: \(s)")
        }
        uploadURI = u
    }
}

// MARK: - 任务状态

public enum EpsonJobStatus: String, Sendable, Decodable, Equatable {
    case pending
    case processing
    case completed
    case cancelled
    case failed
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = EpsonJobStatus(rawValue: raw.lowercased()) ?? .unknown
    }

    public var isTerminal: Bool {
        switch self {
        case .completed, .cancelled, .failed: return true
        default: return false
        }
    }

    public var displayName: String {
        switch self {
        case .pending:    return "排队中"
        case .processing: return "打印中"
        case .completed:  return "已完成"
        case .cancelled:  return "已取消"
        case .failed:     return "失败"
        case .unknown:    return "未知"
        }
    }
}

// MARK: - 打印参数

public enum EpsonPrintMode: String, Sendable, Codable, Hashable, CaseIterable {
    case document
    case photo
}

public enum EpsonPaperSize: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case a4 = "ms_a4"
    case a5 = "ms_a5"
    case a6 = "ms_a6"
    case b5 = "ms_b5"
    case letter = "ms_letter"
    case legal = "ms_legal"
    case halfLetter = "ms_half_letter"
    case fourBySix = "ms_4x6"
    case fiveBySeven = "ms_5x7"
    case eightByTen = "ms_8x10"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .a4: return "A4"
        case .a5: return "A5"
        case .a6: return "A6"
        case .b5: return "B5"
        case .letter: return "Letter"
        case .legal: return "Legal"
        case .halfLetter: return "Half Letter"
        case .fourBySix: return "4×6 照片"
        case .fiveBySeven: return "5×7 照片"
        case .eightByTen: return "8×10 照片"
        }
    }
}

public enum EpsonPaperType: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case plain = "pt_plain"
    case plainLetterhead = "pt_plain_letterhead"
    case premiumPlain = "pt_premium_plain_paper"
    case photo = "pt_photo"
    case premiumPhoto = "pt_premium_photo_paper"
    case envelope = "pt_envelope"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .plain: return "普通纸"
        case .plainLetterhead: return "普通信纸"
        case .premiumPlain: return "高级普通纸"
        case .photo: return "照片纸"
        case .premiumPhoto: return "高级照片纸"
        case .envelope: return "信封"
        }
    }
}

public enum EpsonOrientation: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case portrait
    case landscape
    public var id: String { rawValue }
    public var displayName: String { self == .portrait ? "纵向" : "横向" }
}

public enum EpsonPrintQuality: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case standard
    case high
    public var id: String { rawValue }
    public var displayName: String { self == .standard ? "标准" : "高质量" }
}

public enum EpsonColorMode: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case color
    case mono
    public var id: String { rawValue }
    public var displayName: String { self == .color ? "彩色" : "黑白" }
}

public enum EpsonDuplex: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case none
    case long = "long-edge"
    case short = "short-edge"
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .none: return "单面"
        case .long: return "双面·长边翻"
        case .short: return "双面·短边翻"
        }
    }
    /// API 里实际传的值
    var apiValue: String {
        switch self {
        case .none: return "none"
        case .long: return "long"
        case .short: return "short"
        }
    }
}

/// 一套完整的打印参数。
public struct EpsonPrintSettings: Sendable, Equatable {
    public var mode: EpsonPrintMode
    public var paperSize: EpsonPaperSize
    public var paperType: EpsonPaperType
    public var orientation: EpsonOrientation
    public var quality: EpsonPrintQuality
    public var colorMode: EpsonColorMode
    public var duplex: EpsonDuplex
    public var copies: Int
    public var fitPage: Bool
    public var reverseOrder: Bool
    /// 页码范围，如 "1-2,4"；nil 表示全部
    public var pages: String?

    public init(mode: EpsonPrintMode = .document,
                paperSize: EpsonPaperSize = .a4,
                paperType: EpsonPaperType = .plain,
                orientation: EpsonOrientation = .portrait,
                quality: EpsonPrintQuality = .standard,
                colorMode: EpsonColorMode = .color,
                duplex: EpsonDuplex = .none,
                copies: Int = 1,
                fitPage: Bool = true,
                reverseOrder: Bool = false,
                pages: String? = nil) {
        self.mode = mode
        self.paperSize = paperSize
        self.paperType = paperType
        self.orientation = orientation
        self.quality = quality
        self.colorMode = colorMode
        self.duplex = duplex
        self.copies = max(1, copies)
        self.fitPage = fitPage
        self.reverseOrder = reverseOrder
        self.pages = pages
    }

    /// 按 Epson Connect 的文档模式默认值构造
    public static func document(for size: EpsonPaperSize = .a4) -> EpsonPrintSettings {
        EpsonPrintSettings(mode: .document, paperSize: size, paperType: .plain)
    }

    /// 照片模式：强制照片纸、高质量
    public static func photo(for size: EpsonPaperSize = .fourBySix) -> EpsonPrintSettings {
        EpsonPrintSettings(mode: .photo,
                           paperSize: size,
                           paperType: .photo,
                           quality: .high,
                           duplex: .none)
    }
}

// MARK: - 建单请求体编码

struct CreateJobRequest: Encodable {
    let jobName: String
    let printMode: String
    let printSettings: SettingsPayload

    enum CodingKeys: String, CodingKey {
        case jobName = "job_name"
        case printMode = "print_mode"
        case printSettings = "print_settings"
    }

    struct SettingsPayload: Encodable {
        let document: DocumentSettings?
        let photo: PhotoSettings?
    }

    struct DocumentSettings: Encodable {
        let paperSize: String
        let paperType: String
        let orientation: String
        let printQuality: String
        let reverseOrder: Bool
        let fitPage: Bool
        let fitWidth: Bool
        let pages: String?
        let copies: Int
        let collate: Bool
        let printRange: String
        let colorMode: String
        let duplex: String

        enum CodingKeys: String, CodingKey {
            case paperSize = "paper_size"
            case paperType = "paper_type"
            case orientation
            case printQuality = "print_quality"
            case reverseOrder = "reverse_order"
            case fitPage = "fit_page"
            case fitWidth = "fit_width"
            case pages
            case copies
            case collate
            case printRange = "print_range"
            case colorMode = "color_mode"
            case duplex = "2_sided"
        }
    }

    struct PhotoSettings: Encodable {
        let paperSize: String
        let paperType: String
        let orientation: String
        let printQuality: String
        let fitPage: Bool
        let copies: Int
        let colorMode: String

        enum CodingKeys: String, CodingKey {
            case paperSize = "paper_size"
            case paperType = "paper_type"
            case orientation
            case printQuality = "print_quality"
            case fitPage = "fit_page"
            case copies
            case colorMode = "color_mode"
        }
    }

    init(jobName: String, settings s: EpsonPrintSettings) {
        self.jobName = jobName
        self.printMode = s.mode.rawValue

        switch s.mode {
        case .document:
            self.printSettings = SettingsPayload(
                document: DocumentSettings(
                    paperSize: s.paperSize.rawValue,
                    paperType: s.paperType.rawValue,
                    orientation: s.orientation.rawValue,
                    printQuality: s.quality.rawValue,
                    reverseOrder: s.reverseOrder,
                    fitPage: s.fitPage,
                    fitWidth: false,
                    pages: s.pages,
                    copies: s.copies,
                    collate: s.copies > 1,
                    printRange: s.pages == nil ? "all" : "range",
                    colorMode: s.colorMode.rawValue,
                    duplex: s.duplex.apiValue
                ),
                photo: nil
            )
        case .photo:
            self.printSettings = SettingsPayload(
                document: nil,
                photo: PhotoSettings(
                    paperSize: s.paperSize.rawValue,
                    paperType: s.paperType.rawValue,
                    orientation: s.orientation.rawValue,
                    printQuality: s.quality.rawValue,
                    fitPage: s.fitPage,
                    copies: s.copies,
                    colorMode: s.colorMode.rawValue
                )
            )
        }
    }
}

// MARK: - 任意键容器（宽松解码用）

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { self.intValue = intValue; self.stringValue = "\(intValue)" }
    init(_ s: String) { self.stringValue = s }
}

struct AnyCodingKeyContainer {
    /// 全部拍平成字符串：打印机的真实字段里没有嵌套结构，调试展示够用。
    let values: [String: String]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyCodingKey.self)
        var out: [String: String] = [:]
        for key in c.allKeys {
            if let s = try? c.decode(String.self, forKey: key) {
                out[key.stringValue] = s
            } else if let i = try? c.decode(Int.self, forKey: key) {
                out[key.stringValue] = String(i)
            } else if let d = try? c.decode(Double.self, forKey: key) {
                out[key.stringValue] = String(d)
            } else if let b = try? c.decode(Bool.self, forKey: key) {
                out[key.stringValue] = b ? "true" : "false"
            }
        }
        self.values = out
    }

    func string(_ key: String) -> String? { values[key] }
}
