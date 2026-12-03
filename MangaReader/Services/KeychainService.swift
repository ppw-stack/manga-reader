import Foundation
import Security

public enum KeychainError: Error, LocalizedError {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status): return "Keychain 操作失败 (OSStatus \(status))"
        case .encodingFailed: return "凭证编码失败"
        }
    }
}

/// 远程源凭证安全存储 (SPEC §2.1)：所有 SMB/WebDAV 密码、Komga API Key 与网盘 OAuth Token 严禁明文存入 SwiftData
public final class KeychainService: Sendable {
    public static let shared = KeychainService()
    private let serviceName: String

    public init(serviceName: String = "com.mangareader.credentials") {
        self.serviceName = serviceName
    }

    public func saveSecret(_ secret: String, forAccount account: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        #if targetEnvironment(simulator)
        if status == errSecMissingEntitlement {
            UserDefaults.standard.set(secret, forKey: simulatorFallbackKey(for: account))
            return
        }
        #endif
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func loadSecret(forAccount account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        #if targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: simulatorFallbackKey(for: account))
        #else
        return nil
        #endif
    }

    public func deleteSecret(forAccount account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        #if targetEnvironment(simulator)
        UserDefaults.standard.removeObject(forKey: simulatorFallbackKey(for: account))
        #endif
    }

    #if targetEnvironment(simulator)
    private func simulatorFallbackKey(for account: String) -> String {
        "sim_keychain_fallback::\(serviceName)::\(account)"
    }
    #endif
}
