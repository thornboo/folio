import Foundation
import LocalAuthentication
import Observation

/// The only persisted preference is the opt-in flag. A successful challenge
/// belongs to this foreground session, never to a backup or a shortcut.
@MainActor @Observable
final class AppLock {
    typealias Challenge = @MainActor (LAContext, String) async throws -> Bool
    private static let key = "appLockEnabled"
    private let preferences: UserDefaults?
    private let challenge: Challenge
    private var pending: LAContext?
    private(set) var enabled: Bool
    private(set) var isLocked: Bool
    private(set) var message: String?
    var verifying: Bool { pending != nil }

    init(preferences: UserDefaults?, challenge: @escaping Challenge = AppLock.authenticate) {
        self.preferences = preferences
        self.challenge = challenge
        let optedIn = preferences?.bool(forKey: Self.key) == true
        enabled = optedIn
        isLocked = optedIn
    }

    func setEnabled(_ value: Bool) async {
        guard let preferences, !isLocked, value != enabled else { return }
        let reason = value ? "验证身份后开启账本应用锁" : "验证身份后关闭账本应用锁"
        _ = await verify(reason) {
            preferences.set(value, forKey: Self.key)
            enabled = value
        }
    }

    func unlock() async -> Bool {
        guard isLocked else { return false }
        return await verify("解锁本机账本") { isLocked = false }
    }

    func relock() {
        pending?.invalidate()
        pending = nil
        message = nil
        isLocked = enabled
    }

    /// A prewarmed process may have read defaults before protected data
    /// became available. Refresh in the stricter direction only.
    func refreshProtection() {
        guard !enabled, preferences?.bool(forKey: Self.key) == true else { return }
        enabled = true
        relock()
    }

    private func verify(_ reason: String, onSuccess: () -> Void) async -> Bool {
        guard pending == nil else { return false }
        message = nil
        let context = LAContext()
        pending = context
        defer { if pending === context { pending = nil } }
        do {
            let accepted = try await challenge(context, reason)
            guard pending === context, !Task.isCancelled else { return false }
            guard accepted else {
                message = "未通过身份验证，请重试。"
                return false
            }
            // No suspension between checking the challenge and granting access.
            onSuccess()
            return true
        } catch {
            guard pending === context, !Task.isCancelled else { return false }
            if (error as? LAError)?.code == .passcodeNotSet {
                message = "请先在系统设置中启用设备密码，再重试。"
            } else {
                message = "身份验证未完成，请重试。"
            }
            return false
        }
    }

    private static func authenticate(_ context: LAContext, reason: String) async throws -> Bool {
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if let error { throw error }
            return false
        }
        return try await withCheckedThrowingContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { accepted, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: accepted) }
            }
        }
    }
}
