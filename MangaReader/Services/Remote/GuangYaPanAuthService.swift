import Foundation
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins

/// 光鸭网盘加密凭据（对齐 upstream implementation 的 guangya_credential.py，存 Keychain）
public struct GuangYaPanCredential: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var deviceID: String
    public var expiresAt: Int
    public var clientID: String
    public var isClientMode: Bool

    public init(
        accessToken: String,
        refreshToken: String = "",
        deviceID: String = "",
        expiresAt: Int = 0,
        clientID: String = GuangYaPanAuthService.clientIDMac,
        isClientMode: Bool = true
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.deviceID = deviceID
        self.expiresAt = expiresAt
        self.clientID = clientID
        self.isClientMode = isClientMode
    }

    public func toJSONString() throws -> String {
        let data = try JSONEncoder().encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    public static func fromJSONString(_ raw: String) throws -> GuangYaPanCredential {
        try JSONDecoder().decode(GuangYaPanCredential.self, from: Data(raw.utf8))
    }

    /// 优先用 expiresAt，若为 0 则从 JWT payload 解析 exp
    public var effectiveExpiresAt: Int {
        if expiresAt > 0 { return expiresAt }
        return GuangYaPanAuthService.parseJWTExpiration(accessToken) ?? 0
    }

    public func needsRefresh(marginSeconds: Int = 300, now: Date = Date()) -> Bool {
        let exp = effectiveExpiresAt
        guard exp > 0 else { return false }
        return Int(now.timeIntervalSince1970) >= (exp - marginSeconds)
    }
}

public struct GuangYaPanQRSession: Sendable, Equatable {
    public let deviceID: String
    public let deviceCode: String
    public let verificationURL: String
    public let userCode: String
    public let clientID: String
    public let isClientMode: Bool
    public let pollInterval: TimeInterval
}

public enum GuangYaPanQRPollState: Sendable, Equatable {
    case pending
    case confirmed(GuangYaPanCredential)
    case expired
    case failed(String)
}

public struct GuangYaPanSMSSession: Sendable, Equatable {
    public let phoneNumber: String
    public let deviceID: String
    public let captchaToken: String
    public let verificationID: String
}

public enum GuangYaPanAuthError: Error, LocalizedError, Equatable {
    case captchaRequired(url: String)
    case rateLimited(String)
    case invalidResponse(String)
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .captchaRequired(let url): return "需要完成人机验证：\(url)"
        case .rateLimited(let msg): return "请求过于频繁，请稍后重试（\(msg)）"
        case .invalidResponse(let msg): return "光鸭服务端响应异常：\(msg)"
        case .serverError(let msg): return msg
        }
    }
}

/// 光鸭网盘原生认证服务（参考 upstream implementation：Device Code 扫码登录 + 4 步短信验证码登录 + Token 自动续期）
public final class GuangYaPanAuthService: Sendable {
    public static let shared = GuangYaPanAuthService()

    public static let accountBaseURL = "https://account.guangyapan.com"
    /// macOS 客户端 client_id（签发客户端 aud，非会员大文件直链不报 code=254）
    public static let clientIDMac = "al9eLEtLE7_pp8GR"
    /// Web 端固定 client_id
    public static let clientIDWeb = "aMe-8VSlkrbQXpUR"
    /// 携带 offline 才能拿到可长期续期的 refresh_token
    public static let clientScope = "user sso offline profile"
    public static let webScope = "user"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - 1. Device Code 扫码登录

    public func startQRSession(clientMode: Bool = true) async throws -> GuangYaPanQRSession {
        let deviceID = Self.generateDeviceID()
        let cid = clientMode ? Self.clientIDMac : Self.clientIDWeb
        let scope = clientMode ? Self.clientScope : Self.webScope

        let payload: [String: Any] = [
            "scope": scope,
            "client_id": cid
        ]
        let json = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/device/code",
            payload: payload,
            clientID: cid,
            deviceID: deviceID
        )

        try Self.throwIfServerError(json, prefix: "获取二维码失败")

        guard let deviceCode = json["device_code"] as? String, !deviceCode.isEmpty,
              let scanURL = json["verification_uri_complete"] as? String, !scanURL.isEmpty else {
            throw GuangYaPanAuthError.invalidResponse("光鸭返回的扫码信息不完整")
        }

        let userCode = (json["user_code"] as? String) ?? ""
        let interval = (json["interval"] as? Double) ?? 2.0

        return GuangYaPanQRSession(
            deviceID: deviceID,
            deviceCode: deviceCode,
            verificationURL: scanURL,
            userCode: userCode,
            clientID: cid,
            isClientMode: clientMode,
            pollInterval: max(1.5, interval)
        )
    }

    public func pollQRToken(session qr: GuangYaPanQRSession) async throws -> GuangYaPanQRPollState {
        let payload: [String: Any] = [
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": qr.deviceCode,
            "client_id": qr.clientID
        ]
        let json = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/token",
            payload: payload,
            clientID: qr.clientID,
            deviceID: qr.deviceID
        )
        return Self.parseQRPollPayload(json, qrSession: qr)
    }

    public static func parseQRPollPayload(_ json: [String: Any], qrSession: GuangYaPanQRSession) -> GuangYaPanQRPollState {
        if let err = json["error"] as? String, !err.isEmpty {
            if err == "authorization_pending" || err == "slow_down" {
                return .pending
            }
            if err == "expired_token" {
                return .expired
            }
            let desc = (json["error_description"] as? String) ?? (json["msg"] as? String) ?? err
            return .failed(desc)
        }
        if let cred = extractCredential(from: json, deviceID: qrSession.deviceID, clientID: qrSession.clientID, isClientMode: qrSession.isClientMode) {
            return .confirmed(cred)
        }
        return .pending
    }

    // MARK: - 2. 4 步短信验证码登录（captcha/init -> verification -> verification/verify -> signin）

    public static func normalizePhoneNumber(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("+") { return trimmed }
        let digits = trimmed.filter(\.isNumber)
        if digits.count == 11 {
            return "+86 \(digits)"
        }
        return trimmed
    }

    public func sendSMSCode(phoneNumber rawPhone: String) async throws -> GuangYaPanSMSSession {
        let phone = Self.normalizePhoneNumber(rawPhone)
        let deviceID = Self.generateDeviceID()
        let cid = Self.clientIDWeb

        // Step 1: /v1/shield/captcha/init (对齐 guangyaclient)
        let initJSON = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/shield/captcha/init",
            payload: [
                "client_id": cid,
                "action": "POST:/v1/auth/verification",
                "device_id": deviceID,
                "meta": ["phone_number": phone]
            ],
            clientID: cid,
            deviceID: deviceID
        )
        let captchaToken = (initJSON["captcha_token"] as? String) ?? ""
        if captchaToken.isEmpty {
            if let captchaURL = initJSON["url"] as? String, !captchaURL.isEmpty {
                throw GuangYaPanAuthError.captchaRequired(url: captchaURL)
            }
            try Self.throwIfServerError(initJSON, prefix: "初始化短信验证失败")
            throw GuangYaPanAuthError.invalidResponse("未返回 captcha_token")
        }

        // Step 2: /v1/auth/verification (x-captcha-token 放请求头)
        let sendJSON = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/verification",
            payload: [
                "phone_number": phone,
                "target": "ANY",
                "client_id": cid
            ],
            clientID: cid,
            deviceID: deviceID,
            extraHeaders: ["x-captcha-token": captchaToken]
        )
        try Self.throwIfServerError(sendJSON, prefix: "发送短信验证码失败")
        let verificationID = (sendJSON["verification_id"] as? String) ?? ""
        guard !verificationID.isEmpty else {
            throw GuangYaPanAuthError.invalidResponse("未返回 verification_id")
        }

        return GuangYaPanSMSSession(
            phoneNumber: phone,
            deviceID: deviceID,
            captchaToken: captchaToken,
            verificationID: verificationID
        )
    }

    public func verifySMSCode(session sms: GuangYaPanSMSSession, code: String) async throws -> GuangYaPanCredential {
        let cid = Self.clientIDWeb
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)

        // Step 3: /v1/auth/verification/verify (字段名为 verification_code)
        let verifyJSON = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/verification/verify",
            payload: [
                "verification_id": sms.verificationID,
                "verification_code": cleanCode,
                "client_id": cid
            ],
            clientID: cid,
            deviceID: sms.deviceID
        )
        try Self.throwIfServerError(verifyJSON, prefix: "验证码校验失败")
        guard let verificationToken = verifyJSON["verification_token"] as? String, !verificationToken.isEmpty else {
            throw GuangYaPanAuthError.invalidResponse("未返回 verification_token")
        }

        // Step 4: /v1/auth/signin (x-captcha-token 放请求头，字段为 username + verification_code)
        let signinJSON = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/signin",
            payload: [
                "verification_code": cleanCode,
                "verification_token": verificationToken,
                "username": sms.phoneNumber,
                "client_id": cid
            ],
            clientID: cid,
            deviceID: sms.deviceID,
            extraHeaders: ["x-captcha-token": sms.captchaToken]
        )
        try Self.throwIfServerError(signinJSON, prefix: "短信登录失败")
        guard let cred = Self.extractCredential(from: signinJSON, deviceID: sms.deviceID, clientID: cid, isClientMode: false) else {
            throw GuangYaPanAuthError.invalidResponse("登录成功但未返回 access_token")
        }
        return cred
    }

    // MARK: - 3. Token 自动续期（严格保持原 client_id，防止丢失客户端 aud）

    public func refreshToken(credential: GuangYaPanCredential) async throws -> GuangYaPanCredential {
        guard !credential.refreshToken.isEmpty else {
            throw GuangYaPanAuthError.serverError("Token 已过期且无 refresh_token，请重新登录")
        }
        let cid = credential.clientID.isEmpty ? Self.clientIDMac : credential.clientID
        let payload: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": credential.refreshToken,
            "client_id": cid
        ]
        let json = try await postJSON(
            urlString: "\(Self.accountBaseURL)/v1/auth/token",
            payload: payload,
            clientID: cid,
            deviceID: credential.deviceID,
            extraHeaders: ["x-action": "401"]
        )
        try Self.throwIfServerError(json, prefix: "刷新光鸭 Token 失败")

        guard var updated = Self.extractCredential(
            from: json,
            deviceID: credential.deviceID,
            clientID: cid,
            isClientMode: credential.isClientMode
        ) else {
            throw GuangYaPanAuthError.invalidResponse("刷新未返回 access_token")
        }
        if updated.refreshToken.isEmpty {
            updated.refreshToken = credential.refreshToken
        }
        return updated
    }

    // MARK: - 4. 原生 CoreImage 二维码渲染 + Helpers

    public static func renderQRCodeImage(from text: String, scale: CGFloat = 10) -> CGImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(transformed, from: transformed.extent)
    }

    public static func parseJWTExpiration(_ jwt: String) -> Int? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - base64.count % 4) % 4
        if pad > 0 { base64 += String(repeating: "=", count: pad) }
        guard let data = Data(base64Encoded: base64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? NSNumber else {
            return nil
        }
        return exp.intValue
    }

    public static func extractCredential(
        from json: [String: Any],
        deviceID: String,
        clientID: String,
        isClientMode: Bool
    ) -> GuangYaPanCredential? {
        guard let access = json["access_token"] as? String, !access.isEmpty else { return nil }
        let refresh = (json["refresh_token"] as? String) ?? ""
        let expiresIn = (json["expires_in"] as? NSNumber)?.intValue ?? 0
        let expiresAt = expiresIn > 0 ? Int(Date().timeIntervalSince1970) + expiresIn : (parseJWTExpiration(access) ?? 0)
        return GuangYaPanCredential(
            accessToken: access,
            refreshToken: refresh,
            deviceID: deviceID,
            expiresAt: expiresAt,
            clientID: clientID,
            isClientMode: isClientMode
        )
    }

    public static func generateDeviceID() -> String {
        let bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func throwIfServerError(_ json: [String: Any], prefix: String) throws {
        if let err = json["error"] as? String, !err.isEmpty {
            let desc = (json["error_description"] as? String) ?? (json["msg"] as? String) ?? err
            if desc.contains("频繁") || err.lowercased().contains("rate") {
                throw GuangYaPanAuthError.rateLimited(desc)
            }
            throw GuangYaPanAuthError.serverError("\(prefix)：\(desc)")
        }
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
            let msg = (json["msg"] as? String) ?? (json["message"] as? String) ?? "code=\(code)"
            if code == 429 || code == 4050 || msg.contains("频繁") {
                throw GuangYaPanAuthError.rateLimited(msg)
            }
            throw GuangYaPanAuthError.serverError("\(prefix)：\(msg) (\(code))")
        }
    }

    private func postJSON(
        urlString: String,
        payload: [String: Any],
        clientID: String,
        deviceID: String,
        extraHeaders: [String: String] = [:]
    ) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw GuangYaPanAuthError.invalidResponse("无效 URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://www.guangyapan.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.guangyapan.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/147.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue(clientID, forHTTPHeaderField: "X-Client-Id")
        request.setValue(deviceID, forHTTPHeaderField: "X-Device-Id")
        request.setValue("0.0.1", forHTTPHeaderField: "x-client-version")
        request.setValue("PC-Chrome", forHTTPHeaderField: "x-device-name")
        request.setValue("MacIntel", forHTTPHeaderField: "x-os-version")
        request.setValue("1", forHTTPHeaderField: "x-platform-version")
        request.setValue("301", forHTTPHeaderField: "x-protocol-version")
        request.setValue("9.0.2", forHTTPHeaderField: "x-sdk-version")
        request.setValue("wdi10.\(deviceID)\(Self.generateDeviceID())", forHTTPHeaderField: "x-device-sign")
        for (k, v) in extraHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw GuangYaPanAuthError.invalidResponse("HTTP \(code) 非 JSON 响应")
        }
        return obj
    }
}
