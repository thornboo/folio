import Foundation
import zlib

/// Bounded classic ZIP reader for Open XML parts and mailed statements. No paths are written to disk.
struct XLSXArchive {
    private typealias Failure = XLSXReader.Failure

    private struct Part {
        let payload: Range<Int>
        let size: Int
        let crc: Int
        let method: Int
    }

    private let bytes: [UInt8]
    private let parts: [String: Part]

    var filenames: [String] { parts.keys.filter { !$0.hasSuffix("/") }.sorted() }

    init(_ data: Data) throws {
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
        var expanded = 0
        for _ in 0..<count {
            guard offset + 46 <= end, bytes.u32(offset) == 0x0201_4b50 else { throw Failure.invalid }
            let flags = bytes.u16(offset + 8)
            let method = bytes.u16(offset + 10)
            let crc = bytes.u32(offset + 16)
            let packed = bytes.u32(offset + 20)
            let size = bytes.u32(offset + 24)
            let nameLength = bytes.u16(offset + 28)
            let local = bytes.u32(offset + 42)
            let nameRange = offset + 46..<offset + 46 + nameLength
            if flags & 0x41 != 0 || method == 99 { throw Failure.encrypted }
            expanded += size
            guard expanded <= 64 * 1_024 * 1_024, nameLength <= 512 else { throw Failure.limit }
            guard method == 0 || method == 8, bytes.u16(offset + 34) == 0 else { throw Failure.invalid }
            offset = nameRange.upperBound + bytes.u16(offset + 30) + bytes.u16(offset + 32)
            guard offset <= end,
                let name = String(bytes: bytes[nameRange], encoding: .utf8), !name.isEmpty,
                parts[name] == nil, local + 30 + nameLength <= directory,
                bytes.u32(local) == 0x0403_4b50, bytes.u16(local + 6) == flags,
                bytes.u16(local + 8) == method, bytes.u16(local + 26) == nameLength,
                bytes[local + 30..<local + 30 + nameLength].elementsEqual(bytes[nameRange])
            else { throw Failure.invalid }

            // Streaming writers may put sizes and CRC in a trailing data descriptor.
            if flags & 8 == 0 {
                guard bytes.u32(local + 14) == crc, bytes.u32(local + 18) == packed,
                    bytes.u32(local + 22) == size
                else { throw Failure.invalid }
            }
            let start = local + 30 + nameLength + bytes.u16(local + 28)
            guard start + packed <= directory else { throw Failure.invalid }
            parts[name] = Part(payload: start..<start + packed, size: size, crc: crc, method: method)
        }
        guard offset == end else { throw Failure.invalid }
        self.bytes = bytes
        self.parts = parts
    }

    func read(_ name: String) throws -> Data {
        guard let part = parts[name] else { throw Failure.invalid }
        guard part.size <= 32 * 1_024 * 1_024 else { throw Failure.limit }
        let result: Data
        if part.method == 0 {
            guard part.payload.count == part.size else { throw Failure.invalid }
            result = Data(bytes[part.payload])
        } else {
            result = try inflateRaw(part)
        }
        let checksum = result.withUnsafeBytes {
            crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))
        }
        guard Int(checksum) == part.crc else { throw Failure.invalid }
        return result
    }

    private func inflateRaw(_ part: Part) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Failure.invalid }
        defer { inflateEnd(&stream) }
        // One spare byte lets zlib finish and detects a stream larger than its declared size.
        var output = Data(count: part.size + 1)
        let status = bytes.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(
                    mutating: source.baseAddress?.advanced(by: part.payload.lowerBound))
                stream.avail_in = uInt(part.payload.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_in == part.payload.count, stream.total_out == part.size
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
