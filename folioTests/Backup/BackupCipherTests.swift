import Foundation
import Testing

@testable import folio

struct BackupCipherTests {
    private typealias Failure = BackupCipher.Failure
    private let password = "示例-123456"

    @Test func opensIndependentVersionOneFixture() throws {
        // Node crypto, salt 00…0f, nonce 10…1b, header as AAD, PBKDF2-SHA256, AES-256-GCM.
        let fixture = try #require(
            Data(
                base64Encoded:
                    "Rk9MSU9CQUsBAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGzrxUCZUsDlH1vwI6Sy5HaM6FqKPLCuuEd+RMUI=")
        )
        let slice = (Data([0, 0]) + fixture).dropFirst(2)
        #expect(try BackupCipher.open(slice, password: password) == Data("Folio 测试".utf8))
    }

    @Test func concurrentBackupsHaveFreshSaltAndNonce() async throws {
        let payload = Data(0...255)
        async let first = BackupCipher.seal(payload, password: password)
        async let second = BackupCipher.seal(payload, password: password)
        let (one, two) = try await (first, second)
        #expect(one.count == payload.count + 53)
        #expect(one[9..<25] != two[9..<25])
        #expect(one[25..<37] != two[25..<37])
        #expect(try BackupCipher.open(one, password: password) == payload)
        #expect(try BackupCipher.open(two, password: password) == payload)
    }

    @Test func passwordsUseCanonicalUnicodeAndPreserveSpacesAndNulls() throws {
        let original = Data([1])
        let sealed = try BackupCipher.seal(original, password: " café-测试\0abc ")
        #expect(try BackupCipher.open(sealed, password: " cafe\u{301}-测试\0abc ") == original)
        #expect(throws: Failure.authentication) {
            try BackupCipher.open(sealed, password: "café-测试\0abc")
        }
        #expect(throws: Failure.authentication) {
            try BackupCipher.open(sealed, password: " café-测试\0xyz ")
        }
    }

    @Test func passwordRulesApplyBeforeDerivation() throws {
        try BackupCipher.validatePassword("这是八个中文字符")
        try BackupCipher.validatePassword(String(repeating: "é", count: 512))
        for invalid in ["", "1234567", " \t\n      ", String(repeating: "é", count: 513)] {
            #expect(throws: Failure.invalidPassword) {
                try BackupCipher.validatePassword(invalid)
            }
        }
        #expect(throws: Failure.invalidPassword) {
            try BackupCipher.seal(Data([1]), password: "1234567")
        }
    }

    @Test func detectsAlteredHeaderAndSealedBox() throws {
        let file = try BackupCipher.seal(Data([1, 2, 3]), password: password)
        var invalidMagic = file
        invalidMagic[0] ^= 1
        #expect(throws: Failure.invalidFile) {
            try BackupCipher.open(invalidMagic, password: password)
        }
        var unsupported = file
        unsupported[8] = 2
        #expect(throws: Failure.unsupportedVersion) {
            try BackupCipher.open(unsupported, password: password)
        }
        // Salt, nonce, ciphertext, tag.
        for index in [9, 25, 37, file.count - 1] {
            var altered = file
            altered[index] ^= 1
            #expect(throws: Failure.authentication) {
                try BackupCipher.open(altered, password: password)
            }
        }
        #expect(throws: Failure.authentication) {
            try BackupCipher.open(file.dropLast(), password: password)
        }
    }

    @Test func rejectsInvalidSizesBeforeDerivation() {
        #expect(BackupCipher.maxFileBytes == BackupCipher.maxPayloadBytes + 53)
        #expect(throws: Failure.invalidFile) {
            try BackupCipher.seal(Data(), password: password)
        }
        #expect(throws: Failure.invalidFile) {
            try BackupCipher.open(Data(count: 53), password: password)
        }
        #expect(throws: Failure.tooLarge) {
            try BackupCipher.seal(Data(count: BackupCipher.maxPayloadBytes + 1), password: password)
        }
        #expect(throws: Failure.tooLarge) {
            try BackupCipher.open(Data(count: BackupCipher.maxFileBytes + 1), password: password)
        }
    }
}
