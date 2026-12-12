import Foundation
#if canImport(Security)
import Security
#endif

/// 令牌持久化。优先 Keychain；Keychain 不可用（比如某些模拟器/越狱环境权限异常）
/// 时退回 Application Support 下的加密无关文件 —— 只是为了避免整个 App 不可用。
public protocol EpsonTokenStore: Sendable {
    func load() -> EpsonToken?
    func save(_ token: EpsonToken?)
}

public struct KeychainTokenStore: EpsonTokenStore {

    private let service: String
    private let account: String

    public init(service: String = "com.example.EpsonConnect.token",
                account: String = "epson-connect") {
        self.service = service
        self.account = account
    }

    public func load() -> EpsonToken? {
        #if canImport(Security)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(EpsonToken.self, from: data)
        #else
        return nil
        #endif
    }

    public func save(_ token: EpsonToken?) {
        #if canImport(Security)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        guard let token,
              let data = try? JSONEncoder().encode(token) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
        #endif
    }
}

/// 开发期备选：明文 JSON，方便用 Xcode 直接看内容。别上架用这个。
public struct FileTokenStore: EpsonTokenStore {

    private let url: URL

    public init(filename: String = "epson-token.json") {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory,
                                                in: .userDomainMask,
                                                appropriateFor: nil,
                                                create: true))
            ?? FileManager.default.temporaryDirectory
        self.url = dir.appendingPathComponent(filename)
    }

    public func load() -> EpsonToken? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(EpsonToken.self, from: data)
    }

    public func save(_ token: EpsonToken?) {
        guard let token else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(token) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
