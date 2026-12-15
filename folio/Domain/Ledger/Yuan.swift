import Foundation

enum Yuan {
    /// Convert decimal input to fen without rounding or passing through floating point.
    static func parse(_ text: String) -> Int64? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = input.split(separator: ".", omittingEmptySubsequences: false)
        guard !input.isEmpty, (1...2).contains(parts.count), input != ".",
            parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
            let units = Int64(parts[0].isEmpty ? "0" : String(parts[0]))
        else { return nil }

        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2, let fen = Int64((fraction + "00").prefix(2)) else { return nil }
        let (whole, overflow) = units.multipliedReportingOverflow(by: 100)
        let (total, addedOverflow) = whole.addingReportingOverflow(fen)
        guard !overflow, !addedOverflow else { return nil }
        return total
    }

    static func input(_ fen: Int64) -> String {
        let fraction = String(format: "%02d", Int(fen.magnitude % 100))
        return "\(fen < 0 ? "-" : "")\(fen.magnitude / 100).\(fraction)"
    }

    static func format(_ fen: Int64) -> String {
        let whole = (fen.magnitude / 100).formatted(.number.locale(Locale(identifier: "zh_CN")))
        let fraction = String(format: "%02d", Int(fen.magnitude % 100))
        return "\(fen < 0 ? "−" : "")¥\(whole).\(fraction)"
    }
}
