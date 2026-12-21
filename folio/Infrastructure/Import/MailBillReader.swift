import Foundation
import PDFKit

/// Local bytes in, an untrusted preview out. This reader has no ledger, mail account,
/// network client, model or standing posting authority.
enum MailBillReader {
    @concurrent
    static func read(_ url: URL) async throws -> MailBill {
        guard url.pathExtension.lowercased() == "eml" else { throw MailBillError.fileType }
        try Task.checkCancellation()
        let data: Data
        do {
            data = try StatementBatchReader.contents(of: url, maximumBytes: MailMIME.maxBytes)
        } catch ImportError.size { throw MailBillError.limit }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> MailBill {
        try Task.checkCancellation()
        return try extract(MailMIME.decode(data))
    }

    static func extract(_ message: MailMessage) throws -> MailBill {
        guard message.attachments.count <= ShareWriter.maximumCount else { throw MailBillError.limit }
        var parts: [MailBill.Part] = []
        if let body = try body(message) { parts.append(body) }
        var budget = AttachmentBudget()
        for (index, item) in message.attachments.enumerated() {
            try Task.checkCancellation()
            let origin = "附件 \(index + 1)"
            let format = format(of: item)
            do {
                guard item.data.count <= ShareWriter.maximumBytes else { throw MailBillError.limit }
                if format == "zip" {
                    try archive(item.data, origin: origin, to: &parts, budget: &budget)
                } else {
                    try budget.reserve(item.data.count)
                    try append(item.data, format: format, origin: origin, to: &parts)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch MailBillError.limit, XLSXReader.Failure.limit {
                throw MailBillError.limit
            } catch XLSXReader.Failure.encrypted {
                parts.append(.init(origin: origin, notice: "暂不支持这种加密方式，请在本机解压后单独导入账单。"))
            } catch {
                parts.append(.init(origin: origin, notice: MailBillError.archive.errorDescription))
            }
        }
        try Task.checkCancellation()
        return try MailBill(parts: parts)
    }

    private struct AttachmentBudget {
        var files = 0
        var bytes = 0

        mutating func reserve(_ count: Int) throws {
            guard files < ShareWriter.maximumCount, (0...ShareWriter.maximumBytes).contains(count),
                bytes + count <= 64 * 1_024 * 1_024
            else { throw MailBillError.limit }
            files += 1
            bytes += count
        }
    }

    private static func archive(
        _ data: Data, origin: String, to parts: inout [MailBill.Part], budget: inout AttachmentBudget,
        password: String? = nil
    ) throws {
        let zip = try XLSXArchive(data, allowingEncrypted: true)
        let names = zip.filenames.filter { !$0.hasPrefix("__MACOSX/") && !$0.hasSuffix(".DS_Store") }
        guard !names.isEmpty else { throw MailBillError.archive }
        // Reserve even locked members against the original message's shared budget.
        // Unlock uses these same immutable bytes and verifies each expanded size.
        for name in names { try budget.reserve(zip.size(of: name)) }
        if zip.needsPassword && password == nil {
            parts.append(.init(origin: origin, notice: "ZIP 已加密。仅在本机解锁本次选中的附件，不保存密码。", lockedZIP: data))
            return
        }
        for (number, name) in names.enumerated() {
            try Task.checkCancellation()
            let payload = try zip.read(name, password: password)
            guard payload.count == (try zip.size(of: name)) else { throw MailBillError.archive }
            // No filesystem paths or display names come from the archive. Never open nested ZIP files.
            let ext = (name as NSString).pathExtension.lowercased()
            let location = "\(origin) · 压缩包内第 \(number + 1) 份"
            try append(payload, format: ext, origin: location, to: &parts)
        }
    }

    private static func body(_ message: MailMessage) throws -> MailBill.Part? {
        // Multipart alternatives describe one message. Never count both versions.
        var fallback: MailBill.Part?
        if let html = message.html {
            do {
                let content = try MailHTML.extract(html)
                fallback = try MailBodyReader.read(content.text, tables: content.tables, origin: "邮件正文")
                if let fallback, !fallback.documents.isEmpty || fallback.summary != nil { return fallback }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fallback = .init(origin: "邮件正文", notice: "无法完整读取 HTML 正文，请核对原邮件。")
            }
        }
        guard let text = message.plainText else { return fallback }
        do { return try MailBodyReader.read(text, origin: "邮件正文") ?? fallback } catch is CancellationError {
            throw CancellationError()
        } catch { return .init(origin: "邮件正文", notice: "无法完整读取正文，请核对原邮件。") }
    }

    private static func format(of item: MailMessage.Attachment) -> String {
        let ext = (item.filename as NSString).pathExtension.lowercased()
        if !ext.isEmpty { return ext }
        switch item.mediaType {
        case "text/csv": return "csv"
        case "text/tab-separated-values": return "tsv"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return "xlsx"
        case "application/pdf": return "pdf"
        case "application/zip", "application/x-zip-compressed": return "zip"
        default: return ""
        }
    }

    private static func append(_ data: Data, format: String, origin: String, to parts: inout [MailBill.Part]) throws {
        let title = "\(origin) · \(format.uppercased())"
        do {
            switch format {
            case "csv", "tsv", "xlsx":
                let document = try StatementReader.decode(data, format: format)
                parts.append(.init(origin: title, documents: [document], statementFile: true))
            case "pdf":
                parts.append(try pdf(data, origin: title))
            default:
                parts.append(.init(origin: origin, notice: "暂不支持这类附件，请核对原件。"))
            }
            // Stop at the first overfull document instead of retaining a large folder of worksheets.
            _ = try MailBill(parts: parts)
        } catch MailBillError.limit {
            throw MailBillError.limit
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let notice = (error as? LocalizedError)?.errorDescription ?? "附件无法读取，请核对原件。"
            parts.append(.init(origin: title, notice: notice))
        }
    }

    /// One password opens one selected attachment. Failure leaves the original preview intact.
    @concurrent
    static func unlock(_ bill: MailBill, at index: Int, password: String) async throws -> MailBill {
        try Task.checkCancellation()
        var parts = bill.parts
        guard parts.indices.contains(index) else { throw MailBillError.fileType }
        let part = parts[index]
        if let data = part.lockedPDF {
            parts[index] = try pdf(data, origin: part.origin, password: password)
        } else if let data = part.lockedZIP {
            guard !password.isEmpty else { throw MailBillError.archivePassword }
            var expanded = [MailBill.Part]()
            var budget = AttachmentBudget()
            do {
                try archive(data, origin: part.origin, to: &expanded, budget: &budget, password: password)
            } catch XLSXReader.Failure.encrypted {
                throw MailBillError.archivePassword
            } catch XLSXReader.Failure.limit {
                throw MailBillError.limit
            } catch is XLSXReader.Failure {
                throw MailBillError.archive
            }
            parts.replaceSubrange(index...index, with: expanded)
        } else {
            throw MailBillError.fileType
        }
        try Task.checkCancellation()
        return try MailBill(parts: parts, manuallyUnlocked: true)
    }

    private static func pdf(_ data: Data, origin: String, password: String? = nil) throws -> MailBill.Part {
        guard data.starts(with: "%PDF-".utf8), let document = PDFDocument(data: data) else { throw MailBillError.pdf }
        if document.isLocked {
            guard let password else { return .init(origin: origin, lockedPDF: data) }
            guard document.unlock(withPassword: password), !document.isLocked else { throw MailBillError.password }
        }
        guard document.allowsCopying, (1...50).contains(document.pageCount) else { throw MailBillError.pdf }
        var text = ""
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index), page.numberOfCharacters <= 100_000,
                let content = page.string, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                text.utf8.count + content.utf8.count < 2 * 1_024 * 1_024
            else { throw MailBillError.pdf }
            text += content + "\n"
        }
        guard let part = try MailBodyReader.read(text, origin: origin) else { throw MailBillError.noBill }
        return part
    }
}
