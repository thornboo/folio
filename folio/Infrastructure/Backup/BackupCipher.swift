import CommonCrypto
import CryptoKit
import Foundation
import Security

/// v1 authenticates the entire clear header as AES-GCM additional data:
/// ASCII "FOLIOBAK" | 0x01 | 16-byte salt | 12-byte nonce | ciphertext | 16-byte tag.
/// The header ends after the salt. v1 fixes PBKDF2-HMAC-SHA256 at 600,000 rounds
/// with an NFC UTF-8 password and a 32-byte key. Changes require a new version.
enum BackupCipher {
    enum Failure: LocalizedError, Equatable {
        case invalidPassword
        case invalidFile
        case unsupportedVersion
        case tooLarge
        case authentication
        case encryption

        var errorDescription: String? {
            switch self {
            case .invalidPassword:
                "备份密码至少需要 8 个字符，不能全为空白，最长 1024 字节。"
            case .invalidFile:
                "这不是有效的 folio 备份文件。"
            case .unsupportedVersion:
                "当前版本不支持此备份，请更新 folio 后重试。"
            case .tooLarge:
                "备份文件超出大小限制。"
            case .authentication:
                "密码错误或备份文件已损坏。"
            case .encryption:
                "无法完成备份加密操作，请重试。"
            }
        }
    }

    private static let magic = Data("FOLIOBAK".utf8)
    private static let version: UInt8 = 1
    private static let saltBytes = 16
    private static let headerBytes = magic.count + 1 + saltBytes
    private static let overhead = headerBytes + 12 + 16

    static let maxPayloadBytes = 128 * 1024 * 1024 + 1024
    static let maxFileBytes = maxPayloadBytes + overhead

    static func validatePassword(_ password: String) throws {
        _ = try normalizedPassword(password)
    }

    static func seal(_ payload: Data, password: String) throws -> Data {
        guard !payload.isEmpty else { throw Failure.invalidFile }
        guard payload.count <= maxPayloadBytes else { throw Failure.tooLarge }
        var salt = [UInt8](repeating: 0, count: saltBytes)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes, &salt) == errSecSuccess else {
            throw Failure.encryption
        }
        let key = try deriveKey(password, salt: salt)
        var header = magic
        header.append(version)
        header.append(contentsOf: salt)
        // CryptoKit generates a fresh nonce for each seal and includes it in combined.
        do {
            let box = try AES.GCM.seal(payload, using: key, authenticating: header)
            guard let combined = box.combined else { throw Failure.encryption }
            return header + combined
        } catch {
            throw Failure.encryption
        }
    }

    static func open(_ file: Data, password: String) throws -> Data {
        guard file.count <= maxFileBytes else { throw Failure.tooLarge }
        guard file.count > overhead, file.starts(with: magic) else { throw Failure.invalidFile }
        guard file[file.startIndex + magic.count] == version else { throw Failure.unsupportedVersion }
        let header = file.prefix(headerBytes)
        let key = try deriveKey(password, salt: Array(header.suffix(saltBytes)))
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(headerBytes))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw Failure.authentication
        }
    }

    private static func normalizedPassword(_ password: String) throws -> String {
        let normalized = password.precomposedStringWithCanonicalMapping
        guard normalized.utf8.count <= 1024, normalized.count >= 8, !normalized.allSatisfy(\.isWhitespace) else {
            throw Failure.invalidPassword
        }
        return normalized
    }

    private static func deriveKey(_ password: String, salt: [UInt8]) throws -> SymmetricKey {
        let normalized = try normalizedPassword(password)
        let keyBytes = 32
        var key = [UInt8](repeating: 0, count: keyBytes)
        defer { _ = memset_s(&key, keyBytes, 0, keyBytes) }
        let status = normalized.withCString { bytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), bytes, normalized.utf8.count,
                salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                600_000, &key, keyBytes
            )
        }
        guard status == kCCSuccess else { throw Failure.encryption }
        return SymmetricKey(data: key)
    }
}
