import Foundation
import LocalAuthentication

public enum BiometricAuthResult: Sendable, Equatable {
    case authenticated
    case cancelled
    case unavailable
    case failed(String)
}

/// Face ID / Touch ID 生物识别与隐私书架解锁服务 (SPEC §5.2 & §8.1)
public final class BiometricAuthService: Sendable {
    public static let shared = BiometricAuthService()

    public init() {}

    public func authenticatePrivateVault(reason: String = "验证身份以解锁私密书架") async -> BiometricAuthResult {
        let context = LAContext()
        context.localizedCancelTitle = "取消"

        var error: NSError?
        let policy: LAPolicy
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            policy = .deviceOwnerAuthenticationWithBiometrics
        } else if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            policy = .deviceOwnerAuthentication
        } else {
            return .unavailable
        }

        do {
            let success = try await context.evaluatePolicy(policy, localizedReason: reason)
            return success ? .authenticated : .failed("验证未通过")
        } catch let laError as LAError {
            switch laError.code {
            case .userCancel, .systemCancel, .appCancel:
                return .cancelled
            default:
                AppLogger.warning(.auth, "Biometric auth failed code=\(laError.code.rawValue) reason=\(laError.localizedDescription)")
                return .failed(laError.localizedDescription)
            }
        } catch {
            AppLogger.error(.auth, "Biometric auth unexpected error", error: error)
            return .failed(error.localizedDescription)
        }
    }
}
