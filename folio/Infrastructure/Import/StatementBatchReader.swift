import Foundation

/// Only encrypted archives that still need user input survive a read. No URL,
/// archive member path, password or extracted file is persisted.
struct StatementBatchReader: Sendable {
    private enum Contents: Sendable {
        case locked(XLSXArchive, [String])
        case ready([StatementDocument])
    }

    private struct Part: Sendable {
        let shared: ShareFile?
        let size: Int
        var contents: Contents
    }

    private var parts = [Part]()
    private var rows = 0
    private static let maxBytes = 96 * 1_024 * 1_024

    var lockedNumber: Int? {
        parts.firstIndex { if case .locked = $0.contents { true } else { false } }.map { $0 + 1 }
    }
    var count: Int { parts.count }
    var lockedSize: Int? { lockedNumber.map { parts[$0 - 1].size } }

    /// A shared ZIP can describe several documents. Keep one reference per
    /// document so removal requires every member to have been reviewed.
    var result: (documents: [StatementDocument], files: [ShareFile])? {
        var documents = [StatementDocument]()
        var files = [ShareFile]()
        for part in parts {
            guard case .ready(let decoded) = part.contents else { return nil }
            documents.append(contentsOf: decoded)
            if let file = part.shared { files.append(contentsOf: repeatElement(file, count: decoded.count)) }
        }
        return (documents, files)
    }

    private struct Failure: LocalizedError {
        let number: Int
        let detail: String
        var errorDescription: String? { "第 \(number) 份账单未能导入。\(detail)" }
    }

    static func read(_ urls: [URL]) async throws -> [StatementDocument] {
        let staged = try await prepare(urls)
        guard let result = staged.result else {
            throw Failure(number: staged.lockedNumber ?? 1, detail: "请在批量对账中输入压缩包密码。")
        }
        return result.documents
    }

    @concurrent
    static func prepare(_ urls: [URL]) async throws -> Self {
        try prepare(count: urls.count) { index in
            let url = urls[index]
            return (try contents(of: url), url.pathExtension, nil)
        }
    }

    @concurrent
    static func prepare(_ files: [ShareFile], in folder: ShareFolder) async throws -> Self {
        try prepare(count: files.count) { index in
            let file = files[index]
            return (try folder.data(for: file), file.kind.rawValue, file)
        }
    }

    private static func prepare(count: Int, load: (Int) throws -> (Data, String, ShareFile?)) throws -> Self {
        try Task.checkCancellation()
        guard count > 0 else { throw ImportError.empty }
        guard count <= ShareWriter.maximumCount else { throw ShareFailure.size }
        var batch = Self()
        var input = 0
        var expanded = 0
        var documents = 0
        for index in 0..<count {
            try Task.checkCancellation()
            let number = index + 1
            try reading(number) {
                let (data, format, file) = try load(index)
                input += data.count
                guard input <= maxBytes else { throw ShareFailure.size }
                try Task.checkCancellation()
                let contents: Contents
                if format.lowercased() == "zip" {
                    let zip: XLSXArchive
                    do {
                        zip = try XLSXArchive(data, allowingEncrypted: true)
                    } catch is XLSXReader.Failure {
                        throw Failure(number: number, detail: "无法打开 ZIP，请检查压缩格式、大小或重新导出。")
                    }
                    let names = zip.filenames.filter {
                        !$0.hasPrefix("__MACOSX/") && ($0 as NSString).lastPathComponent != ".DS_Store"
                    }
                    guard !names.isEmpty else { throw ImportError.empty }
                    documents += names.count
                    for name in names {
                        guard ["csv", "tsv", "xlsx"].contains((name as NSString).pathExtension.lowercased()) else {
                            throw Failure(number: number, detail: "ZIP 内只能包含 CSV、TSV 或 XLSX 账单，请单独选择明细文件。")
                        }
                        let size = try zip.size(of: name)
                        guard size <= ShareWriter.maximumBytes else { throw ImportError.size }
                        expanded += size
                    }
                    contents = .locked(zip, names)
                } else {
                    documents += 1
                    expanded += data.count
                    contents = .ready([try batch.decode(data, format: format, number: number)])
                }
                guard documents <= ShareWriter.maximumCount, expanded <= maxBytes else {
                    throw Failure(number: number, detail: "解压后合计最多 24 份、96 MB，请分批导入。")
                }
                batch.parts.append(Part(shared: file, size: data.count, contents: contents))
                if case .locked(let zip, _) = contents, !zip.needsPassword {
                    try batch.extract(number, password: nil)
                }
            }
        }
        try Task.checkCancellation()
        return batch
    }

    /// Work on a value copy. A wrong password or corrupt last member cannot
    /// leak a partial preview, consume the row budget, or discard earlier work.
    @concurrent
    func unlocking(password: String) async throws -> Self {
        try Task.checkCancellation()
        guard let number = lockedNumber else { throw ImportError.stale }
        var next = self
        try Self.reading(number) { try next.extract(number, password: password) }
        try Task.checkCancellation()
        return next
    }

    private mutating func extract(_ number: Int, password: String?) throws {
        guard case .locked(let archive, let names) = parts[number - 1].contents else { throw ImportError.stale }
        var documents = [StatementDocument]()
        for name in names {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try archive.read(name, password: password)
            } catch XLSXReader.Failure.encrypted {
                throw Failure(number: number, detail: "密码不正确或压缩包已损坏，请核对后重试。")
            } catch is XLSXReader.Failure {
                throw Failure(number: number, detail: "无法读取 ZIP 内的文件，请重新导出。")
            }
            documents.append(try decode(data, format: (name as NSString).pathExtension, number: number))
        }
        parts[number - 1].contents = .ready(documents)
    }

    private mutating func decode(_ data: Data, format: String, number: Int) throws -> StatementDocument {
        let document = try StatementReader.decode(data, format: format)
        rows += document.lines.count + document.skipped.count
        guard rows <= 10_000 else {
            throw Failure(number: number, detail: "本批明细合计超过 10,000 行，请分批导入。")
        }
        return document
    }

    private static func reading(_ number: Int, operation: () throws -> Void) throws {
        do {
            try operation()
        } catch let error as Failure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let detail = (error as? LocalizedError)?.errorDescription ?? ImportError.access.localizedDescription
            throw Failure(number: number, detail: detail)
        }
    }

    /// Release each provider's URL before decoding. Replace file system errors
    /// with app-owned messages so paths never appear in the review.
    static func contents(of url: URL, maximumBytes: Int = ShareWriter.maximumBytes) throws -> Data {
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else { throw ImportError.access }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordination: NSError?
        var data: Data?
        var issue = ImportError.access
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { file in
            do {
                data = try ShareFile.read(file, maximumBytes: maximumBytes)
            } catch ShareFailure.size {
                issue = .size
            } catch ShareFailure.empty {
                issue = .empty
            } catch { issue = .access }
        }
        guard coordination == nil, let data else { throw issue }
        return data
    }
}
