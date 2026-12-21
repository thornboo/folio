import CommonCrypto
import Foundation
import zlib

/// Read-only compatibility with password-protected exports. A password is
/// supplied for this read only. The archive stores no password or derived key.
enum StatementZIPEncryption {
    private typealias Failure = XLSXReader.Failure

    case traditional(check: UInt8)
    case aes(keyBytes: Int)

    var overhead: Int {
        switch self {
        case .traditional: 12
        case .aes(let length): length / 2 + 2 + 10
        }
    }

    func open(_ payload: ArraySlice<UInt8>, password: String?) throws -> Data {
        guard payload.count >= overhead else { throw Failure.invalid }
        guard let password, (1...1024).contains(password.utf8.count) else { throw Failure.encrypted }
        try Task.checkCancellation()
        switch self {
        case .traditional(let check):
            var reader = LegacyReader()
            for byte in password.utf8 { reader.update(byte) }
            var last: UInt8 = 0
            for byte in payload.prefix(12) { last = reader.decode(byte) }
            guard last == check else { throw Failure.encrypted }
            var result = Data(payload.dropFirst(12))
            try result.withUnsafeMutableBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for index in bytes.indices {
                    if index & 0xffff == 0 { try Task.checkCancellation() }
                    bytes[index] = reader.decode(bytes[index])
                }
            }
            // The caller must still check the complete uncompressed file CRC.
            return result
        case .aes(let keyBytes):
            return try Self.openAES(payload, password: password, keyBytes: keyBytes)
        }
    }

    /// PKWARE APPNOTE §6.1. Legacy ZIP uses the uncomplemented CRC state.
    private struct LegacyReader {
        private static let table: [UInt32] = (0...255).map {
            var byte = UInt8($0)
            return ~UInt32(truncatingIfNeeded: crc32(uLong(UInt32.max), &byte, 1))
        }

        private var a: UInt32 = 0x1234_5678
        private var b: UInt32 = 0x2345_6789
        private var c: UInt32 = 0x3456_7890

        mutating func update(_ byte: UInt8) {
            a = (a >> 8) ^ Self.table[Int((a ^ UInt32(byte)) & 255)]
            b = (b &+ (a & 255)) &* 134_775_813 &+ 1
            c = (c >> 8) ^ Self.table[Int((c ^ (b >> 24)) & 255)]
        }

        mutating func decode(_ byte: UInt8) -> UInt8 {
            let temp = c | 2
            let value = byte ^ UInt8(truncatingIfNeeded: (temp &* (temp ^ 1)) >> 8)
            update(value)
            return value
        }
    }

    /// WinZip AE-1/AE-2 use a per-entry salt and a truncated ciphertext MAC.
    /// Verify both the password check and the MAC before exposing compressed data.
    private static func openAES(_ payload: ArraySlice<UInt8>, password: String, keyBytes: Int) throws -> Data {
        let salt = Array(payload.prefix(keyBytes / 2))
        let header = salt.count + 2
        let body = payload.dropFirst(header).dropLast(10)
        let count = 2 * keyBytes + 2
        var material = [UInt8](repeating: 0, count: count)
        defer { _ = memset_s(&material, count, 0, count) }
        let status = password.withCString { bytes in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), bytes, password.utf8.count, salt, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1000, &material, count)
        }
        guard status == kCCSuccess else { throw Failure.invalid }
        let expected = Array(payload.prefix(header).suffix(2) + payload.suffix(10))
        var mac = [UInt8](repeating: 0, count: 20)
        material.withUnsafeBytes { keys in
            body.withUnsafeBytes { input in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA1), keys.baseAddress?.advanced(by: keyBytes), keyBytes,
                    input.baseAddress, input.count, &mac)
            }
        }
        let actual = Array(material.suffix(2) + mac.prefix(10))
        guard timingsafe_bcmp(actual, expected, 12) == 0 else { throw Failure.encrypted }
        return try decryptCounterBlocks(body, material: material, keyBytes: keyBytes)
    }

    /// WinZip counts blocks from one in little-endian order. CommonCrypto's
    /// native CTR only supports big-endian counters, so encrypt bounded batches
    /// of counter blocks with the system AES primitive and XOR with the payload.
    private static func decryptCounterBlocks(
        _ body: ArraySlice<UInt8>, material: [UInt8], keyBytes: Int
    ) throws -> Data {
        let capacity = 16 * 1024
        var counters = [UInt32](repeating: 0, count: capacity / 4)
        var mask = [UInt8](repeating: 0, count: capacity)
        defer { _ = memset_s(&mask, capacity, 0, capacity) }
        var result = Data(body)
        try result.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for start in stride(from: 0, to: bytes.count, by: capacity) {
                try Task.checkCancellation()
                let count = min(capacity, bytes.count - start)
                let blocks = (count + 15) / 16
                for i in 0..<blocks {
                    counters[i * 4] = UInt32(start / 16 + i + 1).littleEndian
                }
                var written = 0
                let status = CCCrypt(
                    CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                    material, keyBytes, nil, counters, blocks * 16, &mask, capacity, &written)
                guard status == kCCSuccess, written == blocks * 16 else { throw Failure.invalid }
                for i in 0..<count { bytes[start + i] ^= mask[i] }
            }
        }
        return result
    }
}
