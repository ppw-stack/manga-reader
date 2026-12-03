import Foundation
import AuthenticationServices
#if canImport(UIKit)
import UIKit
#endif

public struct TrackingCredential: Codable, Sendable, Equatable {
    public let provider: TrackingProvider
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date?
    public let username: String
    public let nickname: String?
    public let clientID: String?
    public let clientSecret: String?

    public init(
        provider: TrackingProvider,
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        username: String,
        nickname: String? = nil,
        clientID: String? = nil,
        clientSecret: String? = nil
    ) {
        self.provider = provider
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.username = username
        self.nickname = nickname
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    public var displayAccountName: String {
        if let nickname, !nickname.isEmpty, nickname != username {
            return "\(nickname) (@\(username))"
        }
        return username
    }

    public func toJSONString() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let str = String(data: data, encoding: .utf8) else {
            throw TrackingAuthError.invalidResponse("凭证序列化失败")
        }
        return str
    }

    public static func fromJSONString(_ raw: String) throws -> TrackingCredential {
        guard let data = raw.data(using: .utf8) else {
            throw TrackingAuthError.invalidResponse("凭证数据无效")
        }
        return try JSONDecoder().decode(TrackingCredential.self, from: data)
    }
}

public enum TrackingAuthError: Error, LocalizedError {
    case emptyToken
    case unauthorized
    case oauthCancelled
    case missingOAuthCallbackToken
    case invalidResponse(String)
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .emptyToken:
            return "请输入有效的 Access Token"
        case .unauthorized:
            return "令牌无效或已过期，请检查后重试"
        case .oauthCancelled:
            return "已取消网页授权"
        case .missingOAuthCallbackToken:
            return "授权回调中未包含访问令牌或授权码"
        case .invalidResponse(let msg):
            return "认证响应异常：\(msg)"
        case .httpError(let code):
            return "认证服务器错误 (HTTP \(code))"
        }
    }
}

/// Bangumi / AniList 第三方认证服务（个人 Access Token + ASWebAuthenticationSession OAuth 2.0 + Keychain 强制加密存储）
public final class TrackingAuthService: @unchecked Sendable {
    public static let shared = TrackingAuthService()
    public static let callbackScheme = "mangareader"
    public static let redirectURI = "mangareader://oauth/tracking"
    public static let userAgent = "MangaReader-iOS/1.0 (https://github.com/ppw-stack/stitch-ios-manga-reader-library)"

    private let session: URLSession
    private let keychain: KeychainService

    public init(session: URLSession = .shared, keychain: KeychainService = .shared) {
        self.session = session
        self.keychain = keychain
    }

    // MARK: - Keychain Persistence (严禁写入 SwiftData / UserDefaults)

    public func saveCredential(_ credential: TrackingCredential) throws {
        let json = try credential.toJSONString()
        try keychain.saveSecret(json, forAccount: credential.provider.keychainAccount)
    }

    public func loadCredential(for provider: TrackingProvider) -> TrackingCredential? {
        guard let raw = keychain.loadSecret(forAccount: provider.keychainAccount) else { return nil }
        return try? TrackingCredential.fromJSONString(raw)
    }

    public func logout(provider: TrackingProvider) {
        keychain.deleteSecret(forAccount: provider.keychainAccount)
    }

    public var authorizedProvidersCount: Int {
        TrackingProvider.allCases.filter { loadCredential(for: $0) != nil }.count
    }

    // MARK: - Personal Access Token Verification

    public func verifyAndSaveToken(
        provider: TrackingProvider,
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        clientID: String? = nil,
        clientSecret: String? = nil
    ) async throws -> TrackingCredential {
        let trimmed = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TrackingAuthError.emptyToken }

        let profile: (username: String, nickname: String?)
        switch provider {
        case .bangumi:
            profile = try await fetchBangumiViewer(accessToken: trimmed)
        case .anilist:
            profile = try await fetchAniListViewer(accessToken: trimmed)
        }

        let cred = TrackingCredential(
            provider: provider,
            accessToken: trimmed,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            username: profile.username,
            nickname: profile.nickname,
            clientID: clientID,
            clientSecret: clientSecret
        )
        try saveCredential(cred)
        return cred
    }

    // MARK: - Refresh Token (Bangumi OAuth2)

    @discardableResult
    public func refreshBangumiTokenIfPossible() async throws -> TrackingCredential {
        guard let current = loadCredential(for: .bangumi),
              let refreshToken = current.refreshToken, !refreshToken.isEmpty,
              let clientID = current.clientID, !clientID.isEmpty,
              let clientSecret = current.clientSecret, !clientSecret.isEmpty else {
            throw TrackingAuthError.unauthorized
        }

        guard let url = URL(string: "https://bgm.tv/oauth/access_token") else {
            throw TrackingAuthError.invalidResponse("URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: String] = [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": refreshToken,
            "redirect_uri": Self.redirectURI
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw TrackingAuthError.unauthorized
        }
        let dto = try JSONDecoder().decode(BangumiTokenExchangeDTO.self, from: data)
        let expiresAt = dto.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
        let updated = TrackingCredential(
            provider: .bangumi,
            accessToken: dto.access_token,
            refreshToken: dto.refresh_token ?? refreshToken,
            expiresAt: expiresAt,
            username: current.username,
            nickname: current.nickname,
            clientID: clientID,
            clientSecret: clientSecret
        )
        try saveCredential(updated)
        return updated
    }

    // MARK: - ASWebAuthenticationSession OAuth 2.0

    public static func buildOAuthAuthorizeURL(provider: TrackingProvider, clientID: String) -> URL? {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        switch provider {
        case .bangumi:
            var comps = URLComponents(string: "https://bgm.tv/oauth/authorize")
            comps?.queryItems = [
                URLQueryItem(name: "client_id", value: trimmedID),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "redirect_uri", value: redirectURI)
            ]
            return comps?.url
        case .anilist:
            var comps = URLComponents(string: "https://anilist.co/api/v2/oauth/authorize")
            comps?.queryItems = [
                URLQueryItem(name: "client_id", value: trimmedID),
                URLQueryItem(name: "response_type", value: "token")
            ]
            return comps?.url
        }
    }

    #if canImport(UIKit)
    @MainActor
    public func authorizeWithWebSession(
        provider: TrackingProvider,
        clientID: String,
        clientSecret: String? = nil
    ) async throws -> TrackingCredential {
        guard let authURL = Self.buildOAuthAuthorizeURL(provider: provider, clientID: clientID) else {
            throw TrackingAuthError.invalidResponse("Client ID 不能为空")
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let anchor = WebAuthPresentationContextProvider()
            let authSession = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: Self.callbackScheme
            ) { url, error in
                _ = anchor
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: TrackingAuthError.oauthCancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(throwing: TrackingAuthError.missingOAuthCallbackToken)
                    return
                }
                continuation.resume(returning: url)
            }
            authSession.presentationContextProvider = anchor
            authSession.prefersEphemeralWebBrowserSession = false
            authSession.start()
        }

        switch provider {
        case .anilist:
            guard let token = Self.extractAccessTokenFromCallback(callbackURL) else {
                throw TrackingAuthError.missingOAuthCallbackToken
            }
            return try await verifyAndSaveToken(
                provider: .anilist,
                accessToken: token,
                clientID: clientID
            )

        case .bangumi:
            guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value,
                  !code.isEmpty else {
                throw TrackingAuthError.missingOAuthCallbackToken
            }
            let secret = (clientSecret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.isEmpty else {
                throw TrackingAuthError.invalidResponse("Bangumi OAuth 需要填写 Client Secret")
            }
            let exchanged = try await exchangeBangumiCode(
                code: code,
                clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                clientSecret: secret
            )
            let expiresAt = exchanged.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) }
            return try await verifyAndSaveToken(
                provider: .bangumi,
                accessToken: exchanged.access_token,
                refreshToken: exchanged.refresh_token,
                expiresAt: expiresAt,
                clientID: clientID,
                clientSecret: secret
            )
        }
    }
    #endif

    public static func extractAccessTokenFromCallback(_ url: URL) -> String? {
        if let fragment = url.fragment {
            for pair in fragment.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 && kv[0] == "access_token" {
                    return String(kv[1]).removingPercentEncoding ?? String(kv[1])
                }
            }
        }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "access_token" })?.value
    }

    // MARK: - Internal API Calls

    private struct BangumiMeDTO: Decodable {
        let username: String?
        let nickname: String?
        let id: Int?
    }

    private struct BangumiTokenExchangeDTO: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Int?
    }

    private func fetchBangumiViewer(accessToken: String) async throws -> (String, String?) {
        guard let url = URL(string: "https://api.bgm.tv/v0/me") else {
            throw TrackingAuthError.invalidResponse("URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw TrackingAuthError.invalidResponse("无有效 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw TrackingAuthError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw TrackingAuthError.httpError(http.statusCode)
        }
        let dto = try JSONDecoder().decode(BangumiMeDTO.self, from: data)
        let user = dto.username ?? dto.id.map(String.init) ?? "bangumi_user"
        return (user, dto.nickname)
    }

    private func fetchAniListViewer(accessToken: String) async throws -> (String, String?) {
        guard let url = URL(string: "https://graphql.anilist.co") else {
            throw TrackingAuthError.invalidResponse("URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": "query { Viewer { id name } }"])

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw TrackingAuthError.invalidResponse("无有效 HTTP 响应")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw TrackingAuthError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw TrackingAuthError.httpError(http.statusCode)
        }

        struct ViewerResp: Decodable {
            struct DataObj: Decodable {
                struct Viewer: Decodable {
                    let id: Int?
                    let name: String?
                }
                let Viewer: Viewer?
            }
            let data: DataObj?
        }
        let decoded = try JSONDecoder().decode(ViewerResp.self, from: data)
        guard let name = decoded.data?.Viewer?.name, !name.isEmpty else {
            throw TrackingAuthError.unauthorized
        }
        return (name, nil)
    }

    private func exchangeBangumiCode(code: String, clientID: String, clientSecret: String) async throws -> BangumiTokenExchangeDTO {
        guard let url = URL(string: "https://bgm.tv/oauth/access_token") else {
            throw TrackingAuthError.invalidResponse("URL 无效")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body: [String: String] = [
            "grant_type": "authorization_code",
            "client_id": clientID,
            "client_secret": clientSecret,
            "code": code,
            "redirect_uri": Self.redirectURI
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw TrackingAuthError.unauthorized
        }
        return try JSONDecoder().decode(BangumiTokenExchangeDTO.self, from: data)
    }
}

#if canImport(UIKit)
@MainActor
private final class WebAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
#endif
