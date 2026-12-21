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
        var parts: [MailBill.Part] = []
        if let body = try body(message) { parts.append(body) }
        var bytes = 0
        var files = 0
        for (index, item) in message.attachments.enumerated() {
            try Task.checkCancellation()
            let origin = "附件 \(index + 1)"
            let format = format(of: item)
            do {
                guard item.data.count <= ShareWriter.maximumBytes else { throw MailBillError.limit }
                if format == "zip" {
                    let zip = try XLSXArchive(item.data)
                    let names = zip.filenames.filter { !$0.hasPrefix("__MACOSX/") && !$0.hasSuffix(".DS_Store") }
                    guard names.count + files <= ShareWriter.maximumCount else { throw MailBillError.limit }
                    guard !names.isEmpty else { throw MailBillError.archive }
                    for (number, name) in names.enumerated() {
                        try Task.checkCancellation()
                        // ZIP names are never paths or display text. A nested archive stays unopened.
                        let ext = (name as NSString).pathExtension.lowercased()
                        let location = "\(origin) · 压缩包内第 \(number + 1) 份"
                        try append(
                            zip.read(name), format: ext, origin: location, to: &parts, bytes: &bytes, files: &files)
                    }
                } else {
                    try append(item.data, format: format, origin: origin, to: &parts, bytes: &bytes, files: &files)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch MailBillError.limit {
                throw MailBillError.limit
            } catch XLSXReader.Failure.encrypted {
                parts.append(.init(origin: origin, notice: "压缩包已加密。请在本机解压后单独导入账单。"))
            } catch {
                parts.append(.init(origin: origin, notice: MailBillError.archive.errorDescription))
            }
        }
        try Task.checkCancellation()
        return try MailBill(parts: parts)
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

    private static func append(
        _ data: Data, format: String, origin: String, to parts: inout [MailBill.Part], bytes: inout Int,
        files: inout Int
    ) throws {
        bytes += data.count
        files += 1
        guard files <= ShareWriter.maximumCount, bytes <= 64 * 1_024 * 1_024, data.count <= ShareWriter.maximumBytes
        else { throw MailBillError.limit }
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

    /// The user supplies one opening password for one PDF, never for the whole message.
    @concurrent
    static func unlock(_ bill: MailBill, at index: Int, password: String) async throws -> MailBill {
        try Task.checkCancellation()
        var parts = bill.parts
        guard parts.indices.contains(index), let data = parts[index].lockedPDF else { throw MailBillError.pdf }
        parts[index] = try pdf(data, origin: parts[index].origin, password: password)
        try Task.checkCancellation()
        return try MailBill(parts: parts)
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
