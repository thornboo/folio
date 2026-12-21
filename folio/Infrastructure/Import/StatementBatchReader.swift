import Foundation

enum StatementBatchReader {
    private struct Failure: LocalizedError {
        let number: Int
        let detail: String
        var errorDescription: String? { "第 \(number) 份账单未能导入。\(detail)" }
    }

    /// Parse in selection order. Only return a complete batch, leaving overlap
    /// between statements for the reconciliation planner to explain.
    @concurrent
    static func read(_ urls: [URL]) async throws -> [StatementDocument] {
        try Task.checkCancellation()
        guard !urls.isEmpty else { throw ImportError.empty }
        guard urls.count <= ShareWriter.maximumCount else { throw ShareFailure.size }
        var documents = [StatementDocument]()
        var bytes = 0
        var rows = 0
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            do {
                let data = try contents(of: url)
                bytes += data.count
                guard bytes <= 96 * 1024 * 1024 else { throw ShareFailure.size }
                try Task.checkCancellation()
                let document = try StatementReader.decode(data, format: url.pathExtension)
                rows += document.lines.count + document.skipped.count
                guard rows <= 10_000 else {
                    throw Failure(number: index + 1, detail: "本批明细合计超过 10,000 行，请分批导入。")
                }
                documents.append(document)
            } catch let error as Failure {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let detail = (error as? LocalizedError)?.errorDescription ?? ImportError.access.localizedDescription
                throw Failure(number: index + 1, detail: detail)
            }
        }
        try Task.checkCancellation()
        return documents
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
