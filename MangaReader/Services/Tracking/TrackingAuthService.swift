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

/// 追踪凭证的 Keychain 存储抽象（KeychainService 为生产实现；单元测试注入内存实现）
public protocol TrackingSecretStore: Sendable {
    func saveSecret(_ secret: String, forAccount account: String) throws
    func loadSecret(forAccount account: String) -> String?
    func deleteSecret(forAccount account: String)
}

extension KeychainService: TrackingSecretStore {}

/// 系统通过 URL Scheme 唤起 App 投递 OAuth 回调时的处理结果
public enum IncomingTrackingCallbackResult: Equatable, Sendable {
    case ignored                              // 非追踪回调，或没有可直接使用的令牌
    case resumedPendingSession                // 已交还给进行中的网页授权
    case credentialSaved(TrackingCredential)  // 无进行中授权时直接完成 AniList 登录
    case failed(String)
}

/// Bangumi / AniList 第三方认证服务（ASWebAuthenticationSession OAuth 2.0 + AniList Auth Pin 手动令牌 + Keychain 强制加密存储）
public final class TrackingAuthService: @unchecked Sendable {
    public static let shared = TrackingAuthService()
    public static let callbackScheme = "mangareader"
    /// 系统唤起 App 时可接受的回调 scheme（Info.plist 同时注册了新旧两个品牌 scheme）
    public static let callbackSchemes: Set<String> = ["mangareader", "taka"]
    public static let redirectURI = "mangareader://oauth/tracking"
    public static let userAgent = "Taka-iOS/1.0 (https://github.com/ppw-stack/taka)"

    /// AniList 开发者应用设置页：创建应用并登记 Redirect URL
    public static let anilistAppSettingsURL = URL(string: "https://anilist.co/settings/developer/apps")!
    /// Bangumi 开发者平台：创建应用并获取 App ID / App Secret
    public static let bangumiAppSettingsURL = URL(string: "https://bgm.tv/dev/apps")!
    /// AniList Auth Pin：把应用 Redirect URL 设为此地址后，授权页会直接显示 access_token 供手动复制
    public static let anilistAuthPinRedirectURI = "https://anilist.co/api/v2/oauth/pin"
    /// 无进行中授权会话时，系统回调直接完成登录所发出的通知（object 为 TrackingCredential）
    public static let didSaveCredentialFromIncomingCallback = Notification.Name("com.mangareader.tracking.didSaveCredentialFromIncomingCallback")

    private static let callbackTimeout: TimeInterval = 10 * 60

    private let session: URLSession
    private let keychain: any TrackingSecretStore
    private let defaults: UserDefaults
    private let pendingLock = NSLock()
    private var pendingCallback: CheckedContinuation<URL, Error>?   // 由 pendingLock 保护

    public init(
        session: URLSession = .shared,
        keychain: any TrackingSecretStore = KeychainService.shared,
        defaults: UserDefaults = .standard
    ) {
        self.session = session
        self.keychain = keychain
        self.defaults = defaults
    }

    // MARK: - Client ID 记忆（Client ID 非机密，可存 UserDefaults；Client Secret 绝不持久化）

    private static func clientIDDefaultsKey(for provider: TrackingProvider) -> String {
        "com.mangareader.tracking.\(provider.rawValue).clientID"
    }

    public func saveLastUsedClientID(_ clientID: String, for provider: TrackingProvider) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: Self.clientIDDefaultsKey(for: provider))
    }

    public func loadLastUsedClientID(for provider: TrackingProvider) -> String? {
        defaults.string(forKey: Self.clientIDDefaultsKey(for: provider))
    }

    // MARK: - 回调路由（ASWebAuthenticationSession 拦截 与 系统 onOpenURL 兜底 共用）

    private var pendingCallbackID: UUID?   // 与 pendingCallback 同受 pendingLock 保护

    private func hasPendingCallback() -> Bool {
        pendingLock.lock(); defer { pendingLock.unlock() }
        return pendingCallback != nil
    }

    /// 仅供单元测试同步「等待中的回调已登记」这一时刻
    var hasPendingCallbackForTesting: Bool { hasPendingCallback() }

    /// 仅当仍有等待中的回调时才恢复，保证续体只被恢复一次（会话拦截与系统回调可能同时到达）。
    /// 传入 `id` 时只在该次授权仍待处理时生效，避免上一次授权遗留的超时定时器取消新的授权。
    private func finishPendingCallback(id: UUID? = nil, with result: Result<URL, Error>) {
        pendingLock.lock()
        let continuation = pendingCallback
        let currentID = pendingCallbackID
        let matches = id == nil || id == currentID
        if matches {
            pendingCallback = nil
            pendingCallbackID = nil
        }
        pendingLock.unlock()
        guard matches else { return }
        continuation?.resume(with: result)
    }

    private static func describeCallback(_ url: URL) -> String {
        // 回调 URL 的 query / fragment 含令牌或授权码，只保留 scheme 与路径
        "\(url.scheme?.lowercased() ?? "")://\(url.host ?? "")\(url.path)"
    }

    /// 等待 OAuth 回调：`start` 返回 false 表示授权页无法打开。单次等待超过 10 分钟按取消处理。
    @MainActor
    func awaitCallback(provider: TrackingProvider, start: () -> Bool) async throws -> URL {
        let attemptID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pendingLock.lock()
            pendingCallback = continuation
            pendingCallbackID = attemptID
            pendingLock.unlock()

            guard start() else {
                AppLogger.warning(.tracking, "OAuth 授权页无法打开 provider=\(provider.rawValue)")
                finishPendingCallback(id: attemptID, with: .failure(TrackingAuthError.invalidResponse("无法打开授权页，请稍后重试")))
                return
            }
            AppLogger.info(.tracking, "OAuth 等待网页授权回调 provider=\(provider.rawValue)")

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.callbackTimeout * 1_000_000_000))
                guard let self, self.hasPendingCallback() else { return }
                AppLogger.info(.tracking, "OAuth 等待回调超时 provider=\(provider.rawValue)")
                self.finishPendingCallback(id: attemptID, with: .failure(TrackingAuthError.oauthCancelled))
            }
        }
    }

    /// 处理系统通过 URL Scheme 唤起 App 的 OAuth 回调。
    /// - 有进行中的网页授权：把回调交给它（兜底 ASWebAuthenticationSession 未能拦截的情况，或在 Safari 中完成授权）。
    /// - 没有进行中的授权：AniList 隐式授权回调自带 access_token，直接验证并保存，随后发出 `didSaveCredentialFromIncomingCallback`。
    public func handleIncomingCallback(_ url: URL) async -> IncomingTrackingCallbackResult {
        guard let scheme = url.scheme?.lowercased(), Self.callbackSchemes.contains(scheme) else {
            return .ignored
        }
        let callbackDesc = Self.describeCallback(url)
        if hasPendingCallback() {
            AppLogger.info(.tracking, "收到系统 OAuth 回调，交还进行中的授权 callback=\(callbackDesc)")
            finishPendingCallback(with: .success(url))
            #if canImport(UIKit)
            Task { @MainActor in WebAuthSessionHolder.shared.cancelIfActive() }
            #endif
            return .resumedPendingSession
        }

        // Bangumi 回调只有授权码，必须配合 Client Secret 换取令牌，无法脱离进行中的授权完成。
        guard let token = Self.extractAccessTokenFromCallback(url) else {
            AppLogger.warning(.tracking, "收到回调但没有进行中的授权，且不含 access_token，已忽略 callback=\(callbackDesc)")
            return .ignored
        }
        AppLogger.info(.tracking, "冷启动收到 OAuth 回调，直接验证令牌 callback=\(callbackDesc)")
        do {
            let credential = try await verifyAndSaveToken(
                provider: .anilist,
                accessToken: token,
                clientID: loadLastUsedClientID(for: .anilist)
            )
            await MainActor.run {
                NotificationCenter.default.post(name: Self.didSaveCredentialFromIncomingCallback, object: credential)
            }
            return .credentialSaved(credential)
        } catch {
            AppLogger.error(.tracking, "冷启动回调登录失败 callback=\(callbackDesc)", error: error)
            return .failed(error.localizedDescription)
        }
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

    // MARK: - Token Verification（AniList Auth Pin 手动粘贴 / OAuth 回调令牌校验后写入 Keychain）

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
        if provider == .anilist, Self.looksLikeTruncatedJWT(trimmed) {
            throw TrackingAuthError.invalidResponse(Self.truncatedAniListTokenMessage)
        }

        let profile: (username: String, nickname: String?)
        do {
            switch provider {
            case .bangumi:
                profile = try await fetchBangumiViewer(accessToken: trimmed)
            case .anilist:
                profile = try await fetchAniListViewer(accessToken: trimmed)
            }
        } catch {
            // 不记录令牌本身；错误描述只含 HTTP 状态或网络错误
            AppLogger.error(.tracking, "Token 验证失败 provider=\(provider.rawValue) reason=\(error.localizedDescription)", error: error)
            throw error
        }
        AppLogger.info(.tracking, "Token 验证通过 provider=\(provider.rawValue) user=\(profile.username)")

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

        let callbackURL: URL = try await awaitCallback(provider: provider) { [self] in
            let anchor = WebAuthPresentationContextProvider()
            let authSession = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: Self.callbackScheme
            ) { url, error in
                _ = anchor
                // 仅当回调尚未被系统 onOpenURL 兜底路径接管时才恢复，避免重复恢复
                guard hasPendingCallback() else { return }

                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    finishPendingCallback(with: .failure(TrackingAuthError.oauthCancelled))
                    return
                }
                if let error {
                    finishPendingCallback(with: .failure(error))
                    return
                }
                guard let url else {
                    finishPendingCallback(with: .failure(TrackingAuthError.missingOAuthCallbackToken))
                    return
                }
                finishPendingCallback(with: .success(url))
            }
            authSession.presentationContextProvider = anchor
            authSession.prefersEphemeralWebBrowserSession = false
            // 会话必须被强引用持有到授权结束，否则会被释放并立即取消
            WebAuthSessionHolder.shared.session = authSession
            let started = authSession.start()
            if !started { WebAuthSessionHolder.shared.session = nil }
            return started
        }
        defer { WebAuthSessionHolder.shared.cancelIfActive() }

        return try await completeAuthorization(
            provider: provider,
            clientID: clientID,
            clientSecret: clientSecret,
            callbackURL: callbackURL
        )
    }

    /// 在系统浏览器（Safari）中打开授权页；回调经 URL Scheme 唤起 App，由 `handleIncomingCallback` 投递。
    @MainActor
    public func authorizeWithSystemBrowser(
        provider: TrackingProvider,
        clientID: String,
        openURL: (URL) -> Void
    ) async throws -> TrackingCredential {
        guard let authURL = Self.buildOAuthAuthorizeURL(provider: provider, clientID: clientID) else {
            throw TrackingAuthError.invalidResponse("Client ID 不能为空")
        }
        let callbackURL: URL = try await awaitCallback(provider: provider) {
            openURL(authURL)
            return true
        }
        return try await completeAuthorization(
            provider: provider,
            clientID: clientID,
            clientSecret: nil,
            callbackURL: callbackURL
        )
    }

    private func completeAuthorization(
        provider: TrackingProvider,
        clientID: String,
        clientSecret: String?,
        callbackURL: URL
    ) async throws -> TrackingCredential {
        saveLastUsedClientID(clientID, for: provider)
        let authorized: TrackingCredential
        do {
            authorized = try await finishAuthorization(
                provider: provider,
                clientID: clientID,
                clientSecret: clientSecret,
                callbackURL: callbackURL
            )
        } catch {
            AppLogger.error(.tracking, "OAuth 授权失败 provider=\(provider.rawValue)", error: error)
            throw error
        }
        AppLogger.info(.tracking, "OAuth 授权成功 provider=\(provider.rawValue) user=\(authorized.username)")
        return authorized
    }

    private func finishAuthorization(
        provider: TrackingProvider,
        clientID: String,
        clientSecret: String?,
        callbackURL: URL
    ) async throws -> TrackingCredential {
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
                    return decodeTokenParameter(String(kv[1]))
                }
            }
        }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "access_token" })?.value.flatMap(decodeTokenParameter)
    }

    /// AniList access_token 是 `头部.载荷.签名` 三段式 JWT；以 `eyJ` 开头却不足两个 `.`，说明复制时只选到了一部分。
    public static func looksLikeTruncatedJWT(_ value: String) -> Bool {
        value.hasPrefix("eyJ") && value.filter { $0 == "." }.count < 2
    }

    public static let truncatedAniListTokenMessage =
        "令牌不完整：AniList 的 access_token 是用两个「.」分成三段的长字符串，你粘贴的内容只有其中一段。请重新全选复制，确保一直选到结尾。"

    /// 解析用户手动粘贴的内容：完整回调链接、URL 片段（`access_token=...&token_type=Bearer`）或裸 access_token。
    public static func extractAccessToken(fromPastedInput input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().contains("access_token=") {
            if let url = URL(string: trimmed), let token = extractAccessTokenFromCallback(url) {
                return token
            }
            for pair in trimmed.split(whereSeparator: { $0 == "&" || $0 == "?" || $0 == "#" }) {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0].lowercased().hasSuffix("access_token") {
                    return decodeTokenParameter(String(kv[1]))
                }
            }
            return nil
        }

        // 裸令牌：不应包含空白、URL 结构或查询串符号
        if trimmed.contains(where: { $0.isWhitespace }) || trimmed.contains("://") || trimmed.contains("=") {
            return nil
        }
        return trimmed
    }

    private static func decodeTokenParameter(_ raw: String) -> String? {
        let decoded = raw.removingPercentEncoding ?? raw
        return decoded.isEmpty ? nil : decoded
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
/// 强引用持有进行中的网页授权会话（ASWebAuthenticationSession 被释放即被系统取消）
@MainActor
final class WebAuthSessionHolder {
    static let shared = WebAuthSessionHolder()
    var session: ASWebAuthenticationSession?

    func cancelIfActive() {
        session?.cancel()
        session = nil
    }
}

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
