import Foundation
import CryptoKit

public enum CloudDriveProvider: String, Codable, CaseIterable, Sendable {
    case aliyun
    case baidu

    public var displayName: String {
        switch self {
        case .aliyun: return "阿里云盘"
        case .baidu: return "百度网盘"
        }
    }

    public var authorizeEndpoint: String {
        switch self {
        case .aliyun: return "https://openapi.alipan.com/oauth/authorize"
        case .baidu: return "https://openapi.baidu.com/oauth/2.0/authorize"
        }
    }

    public var keychainAccount: String {
        "cloud_drive_token_\(rawValue)"
    }
}

public struct CloudDriveOAuthConfig: Sendable {
    public let provider: CloudDriveProvider
    public let clientID: String
    public let redirectURI: String
    public let scope: String

    public init(provider: CloudDriveProvider, clientID: String, redirectURI: String, scope: String) {
        self.provider = provider
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.scope = scope
    }
}

/// 国内网盘官方 OpenAPI OAuth2 (PKCE) 与 HTTP Range 流式直读客户端 (SPEC §2.1 & §8.1)
public final class CloudDriveClient: Sendable {
    private let keychain: KeychainService

    public init(keychain: KeychainService = .shared) {
        self.keychain = keychain
    }

    /// 生成符合 RFC 7636 的 S256 PKCE code_challenge
    public static func makePKCECodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 构造官方 OpenAPI OAuth 授权链接
    public static func buildAuthorizationURL(config: CloudDriveOAuthConfig, codeVerifier: String) -> URL? {
        var comps = URLComponents(string: config.provider.authorizeEndpoint)
        comps?.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: config.scope),
            URLQueryItem(name: "code_challenge", value: makePKCECodeChallenge(from: codeVerifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        return comps?.url
    }

    /// 构造免下载直读 CBZ 的 HTTP Range 请求（Bearer Token 来自 Keychain）
    public func makeStreamingRangeRequest(
        downloadURL: URL,
        range: ClosedRange<Int64>,
        accessToken: String
    ) -> URLRequest {
        var req = URLRequest(url: downloadURL)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        return req
    }

    public func saveAccessToken(_ token: String, for provider: CloudDriveProvider) throws {
        try keychain.saveSecret(token, forAccount: provider.keychainAccount)
    }

    public func loadAccessToken(for provider: CloudDriveProvider) -> String? {
        keychain.loadSecret(forAccount: provider.keychainAccount)
    }

    public func clearAccessToken(for provider: CloudDriveProvider) {
        keychain.deleteSecret(forAccount: provider.keychainAccount)
    }
}
