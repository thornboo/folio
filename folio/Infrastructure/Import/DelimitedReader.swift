import CoreFoundation
import Foundation

/// Decode local exports without interpreting their headers, IDs, dates or money.
enum DelimitedReader {
    private enum Failure: FolioUserError {
        case size, shape, encoding, quoting

        var errorDescription: String? {
            switch self {
            case .size: "账单文件超过 16 MB，请缩短导出时间范围。"
            case .shape: "账单行列过多，请分成较小的文件导入。"
            case .encoding: "无法读取账单文本，请检查文件或重新导出 UTF-8 格式的 CSV。"
            case .quoting: "账单的引号或分隔符不完整，请重新导出后再试。"
            }
        }
    }

    private static let comma: UInt8 = 44, tab: UInt8 = 9, quote: UInt8 = 34
    private static let cr: UInt8 = 13, lf: UInt8 = 10

    static func rows(_ data: Data) throws -> [[String]] {
        guard data.count <= 16 * 1024 * 1024 else { throw Failure.size }
        let bytes = Array(try decode(data).utf8)
        let separator = delimiter(bytes)
        var result: [[String]] = []
        var row: [String] = []
        var index = 0
        var cells = 0
        repeat {
            guard result.count < 20_000, row.count < 128, cells < 1_000_000 else { throw Failure.shape }
            row.append(try field(bytes, separator: separator, index: &index))
            cells += 1
            if index < bytes.count && bytes[index] == separator {
                index += 1
            } else {
                result.append(row)
                row = []
                if index < bytes.count {
                    let newline = bytes[index]
                    index += 1
                    if newline == cr && index < bytes.count && bytes[index] == lf { index += 1 }
                }
            }
        } while index < bytes.count || !row.isEmpty
        return result
    }

    private static func decode(_ data: Data) throws -> String {
        let text: String?
        if data.starts(with: [0xef, 0xbb, 0xbf]) {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            guard data.count.isMultiple(of: 2) else { throw Failure.encoding }
            text = String(data: data.dropFirst(2), encoding: data.first == 0xff ? .utf16LittleEndian : .utf16BigEndian)
        } else {
            let gb = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(gb))
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: encoding)
        }
        guard let text, !text.isEmpty else { throw Failure.encoding }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0...8, 11, 12, 14...31, 127...159, 0xfffd: throw Failure.encoding
            default: break
            }
        }
        return text
    }

    /// Vote per record so a long preamble or a tab-padded order number cannot dominate the file.
    private static func delimiter(_ bytes: [UInt8]) -> UInt8 {
        var quoted = false
        var commas = 0
        var tabs = 0
        var votes = 0
        for (index, byte) in bytes.enumerated() {
            if byte == quote { quoted.toggle() }
            if quoted { continue }
            switch byte {
            case comma: commas += 1
            case tab:
                if index + 1 == bytes.count || bytes[index + 1] != comma { tabs += 1 }
            case cr, lf:
                votes += (tabs - commas).signum()
                commas = 0
                tabs = 0
            default: break
            }
        }
        return votes + (tabs - commas).signum() > 0 ? tab : comma
    }

    private static func field(_ bytes: [UInt8], separator: UInt8, index: inout Int) throws -> String {
        let start = index
        func padding(_ byte: UInt8) -> Bool { byte == 32 || (byte == tab && separator == comma) }
        func boundary(_ byte: UInt8) -> Bool { byte == separator || byte == cr || byte == lf }
        while index < bytes.count && padding(bytes[index]) { index += 1 }
        // Some exports use ="00123" to preserve IDs. Keep that notation literal.
        let literal = index + 1 < bytes.count && bytes[index] == 61 && bytes[index + 1] == quote
        if literal { index += 1 }
        guard index < bytes.count && bytes[index] == quote else {
            while index < bytes.count && !boundary(bytes[index]) {
                guard bytes[index] != quote else { throw Failure.quoting }
                index += 1
            }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        var value = Array(bytes[start..<index])
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte != quote {
                value.append(byte)
            } else if index < bytes.count && bytes[index] == quote {
                value.append(quote)
                index += 1
            } else {
                while index < bytes.count && padding(bytes[index]) {
                    value.append(bytes[index])
                    index += 1
                }
                guard index == bytes.count || boundary(bytes[index]) else { throw Failure.quoting }
                if literal { return String(decoding: bytes[start..<index], as: UTF8.self) }
                return String(decoding: value, as: UTF8.self)
            }
        }
        throw Failure.quoting
    }
}
