import CoreFoundation
import Foundation
import zlib

/// Bounded classic ZIP reader for Open XML and statement imports. No paths are written to disk.
struct XLSXArchive {
    private typealias Failure = XLSXReader.Failure

    private struct Part {
        let payload: Range<Int>
        let size: Int
        let crc: Int?
        let method: Int
        let encryption: StatementZIPEncryption?
    }

    private struct AESField: Equatable {
        let version: Int
        let keyBytes: Int
        let method: Int
    }

    private let bytes: [UInt8]
    private let parts: [String: Part]

    var filenames: [String] { parts.keys.filter { !$0.hasSuffix("/") }.sorted() }

    var needsPassword: Bool { parts.values.contains { $0.encryption != nil } }

    func size(of name: String) throws -> Int {
        guard let part = parts[name] else { throw Failure.invalid }
        return part.size
    }

    init(_ data: Data, allowingEncrypted: Bool = false) throws {
        guard data.count <= 16 * 1_024 * 1_024 else { throw Failure.limit }
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) { throw Failure.encrypted }
        guard bytes.count >= 22 else { throw Failure.invalid }

        // Classic, single-disk ZIP. The optional comment is at most 65535 bytes.
        let last = bytes.count - 22
        guard
            let end = stride(from: last, through: max(0, last - 65_535), by: -1).first(where: {
                bytes.u32($0) == 0x0605_4b50 && $0 + bytes.u16($0 + 20) == last
            })
        else { throw Failure.invalid }
        let count = bytes.u16(end + 10)
        var offset = bytes.u32(end + 16)
        let directory = offset
        guard bytes.u32(end + 4) == 0, bytes.u16(end + 8) == count,
            directory + bytes.u32(end + 12) == end
        else { throw Failure.invalid }
        guard count <= 512 else { throw Failure.limit }

        var parts: [String: Part] = [:]
        var ranges: [Range<Int>] = []
        var expanded = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            guard offset + 46 <= end, bytes.u32(offset) == 0x0201_4b50 else { throw Failure.invalid }
            let flags = bytes.u16(offset + 8)
            let method = bytes.u16(offset + 10)
            let modified = bytes.u16(offset + 12)
            let crc = bytes.u32(offset + 16)
            let packed = bytes.u32(offset + 20)
            let size = bytes.u32(offset + 24)
            let nameLength = bytes.u16(offset + 28)
            let local = bytes.u32(offset + 42)
            let nameRange = offset + 46..<offset + 46 + nameLength
            if !allowingEncrypted && (flags & 0x41 != 0 || method == 99) { throw Failure.encrypted }
            // Only traditional or WinZip encryption, deflate options, data descriptor and UTF-8.
            guard flags & ~0x080f == 0, bytes.u16(offset + 34) == 0 else { throw Failure.invalid }
            expanded += size
            guard expanded <= 64 * 1_024 * 1_024, nameLength <= 512 else { throw Failure.limit }
            let extraEnd = nameRange.upperBound + bytes.u16(offset + 30)
            offset = extraEnd + bytes.u16(offset + 32)
            guard offset <= end,
                let name = Self.filename(bytes[nameRange], utf8: flags & 0x800 != 0),
                parts[name] == nil, local + 30 + nameLength <= directory,
                bytes.u32(local) == 0x0403_4b50, bytes.u16(local + 6) == flags,
                bytes.u16(local + 8) == method, bytes.u16(local + 26) == nameLength,
                bytes[local + 30..<local + 30 + nameLength].elementsEqual(bytes[nameRange])
            else { throw Failure.invalid }

            let localExtra = local + 30 + nameLength
            let start = localExtra + bytes.u16(local + 28)
            guard start + packed <= directory else { throw Failure.invalid }
            let aes = try Self.aesField(bytes, in: nameRange.upperBound..<extraEnd)
            guard try Self.aesField(bytes, in: localExtra..<start) == aes, (method == 99) == (aes != nil)
            else { throw Failure.invalid }
            let compression = aes?.method ?? method
            guard compression == 0 || compression == 8 else { throw Failure.invalid }

            let encryption: StatementZIPEncryption?
            if let aes {
                guard flags & 1 != 0, aes.version == 1 || crc == 0 else { throw Failure.invalid }
                encryption = .aes(keyBytes: aes.keyBytes)
            } else if flags & 1 != 0 {
                guard modified == bytes.u16(local + 10) else { throw Failure.invalid }
                encryption = .traditional(check: UInt8(flags & 8 == 0 ? crc >> 24 : modified >> 8))
            } else {
                encryption = nil
            }
            let overhead = encryption?.overhead ?? 0
            guard packed >= overhead, compression != 0 || packed - overhead == size else { throw Failure.invalid }

            // Streaming writers can put zero placeholders in the local header.
            let descriptor = flags & 8 != 0
            for (index, expected) in [crc, packed, size].enumerated() {
                let value = bytes.u32(local + 14 + 4 * index)
                guard value == expected || (descriptor && value == 0) else { throw Failure.invalid }
            }
            var recordEnd = start + packed
            if descriptor {
                guard recordEnd + 12 <= directory else { throw Failure.invalid }
                if bytes.u32(recordEnd) == 0x0807_4b50,
                    recordEnd + 16 <= directory, bytes.u32(recordEnd + 4) == crc
                {
                    recordEnd += 4
                }
                guard bytes.u32(recordEnd) == crc, bytes.u32(recordEnd + 4) == packed,
                    bytes.u32(recordEnd + 8) == size
                else { throw Failure.invalid }
                recordEnd += 12
            }
            ranges.append(local..<recordEnd)
            parts[name] = Part(
                payload: start..<start + packed, size: size, crc: aes?.version == 2 ? nil : crc,
                method: compression, encryption: encryption)
        }
        guard offset == end else { throw Failure.invalid }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.0.upperBound <= $0.1.lowerBound }) else {
            throw Failure.invalid
        }
        self.bytes = bytes
        self.parts = parts
    }

    private static func filename(_ raw: ArraySlice<UInt8>, utf8: Bool) -> String? {
        var value = String(bytes: raw, encoding: .utf8)
        if value == nil && !utf8 {
            let gb = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(gb))
            value = String(bytes: raw, encoding: encoding)
        }
        guard let name = value?.replacingOccurrences(of: "\\", with: "/"), !name.isEmpty,
            !name.hasPrefix("/"), !name.contains(":"), !name.split(separator: "/").contains(".."),
            !name.unicodeScalars.contains(where: {
                $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) || $0.value == 0xfffd
            })
        else { return nil }
        return name
    }

    private static func aesField(_ bytes: [UInt8], in range: Range<Int>) throws -> AESField? {
        var field: AESField?
        var offset = range.lowerBound
        while offset < range.upperBound {
            guard offset + 4 <= range.upperBound else { throw Failure.invalid }
            let kind = bytes.u16(offset)
            let length = bytes.u16(offset + 2)
            guard offset + 4 + length <= range.upperBound else { throw Failure.invalid }
            if kind == 0x9901 {
                guard field == nil, length == 7, bytes.u16(offset + 6) == 0x4541,
                    (1...2).contains(bytes.u16(offset + 4)), (1...3).contains(bytes[offset + 8])
                else { throw Failure.invalid }
                field = AESField(
                    version: bytes.u16(offset + 4), keyBytes: 8 + 8 * Int(bytes[offset + 8]),
                    method: bytes.u16(offset + 9))
            }
            offset += 4 + length
        }
        return field
    }

    func read(_ name: String, password: String? = nil) throws -> Data {
        guard let part = parts[name] else { throw Failure.invalid }
        guard part.size <= 32 * 1_024 * 1_024 else { throw Failure.limit }
        try Task.checkCancellation()
        let payload = bytes[part.payload]
        let compressed = try part.encryption?.open(payload, password: password) ?? Data(payload)
        let result: Data
        do {
            result = part.method == 0 ? compressed : try inflateRaw(compressed, size: part.size)
        } catch Failure.invalid where part.encryption != nil {
            throw Failure.encrypted
        }
        try Task.checkCancellation()
        // AE-2 has already been authenticated and always stores a zero CRC.
        guard let crc = part.crc else { return result }
        let checksum = result.withUnsafeBytes {
            crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))
        }
        guard Int(checksum) == crc else { throw part.encryption == nil ? Failure.invalid : Failure.encrypted }
        return result
    }

    private func inflateRaw(_ input: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.invalid }
        defer { inflateEnd(&stream) }
        // One spare byte lets zlib finish and detects a stream larger than its declared size.
        var output = Data(count: size + 1)
        let status = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_in == input.count, stream.total_out == size
        else { throw Failure.invalid }
        output.removeLast()
        return output
    }
}

// Callers validate the whole fixed-length header before accessing its little-endian fields.
extension Array where Element == UInt8 {
    fileprivate func u16(_ i: Int) -> Int { Int(self[i]) | (Int(self[i + 1]) << 8) }
    fileprivate func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
}
