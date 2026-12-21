import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ShareFailure: Error, LocalizedError {
    case unavailable, unsupported, size, full, changed, empty

    var errorDescription: String? {
        switch self {
        case .unavailable: "无法访问共享收件箱，请检查 folio 和分享扩展的 App Groups 配置。"
        case .unsupported: "请选择静态图片、CSV、TSV、XLSX 账单或 ZIP 压缩包。"
        case .size: "每份文件最多 16 MB，一次最多 24 项、合计 96 MB。请分批分享。"
        case .full: "收件箱已满。请先在 folio 中处理或移除一些项目。"
        case .changed: "共享内容已变化，请刷新收件箱或重新分享。"
        case .empty: "没有可读取的内容，请确认文件已下载。"
        }
    }
}

/// Only random identifiers, ordinals, digests, format and origin codes cross
/// the container boundary. Never use a provider's filename as a path.
struct ShareFile: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case image, csv, tsv, xlsx, zip }
    /// Old three-part filenames belong to the share sheet. A shortcut always
    /// carries its origin, even when it can only queue a review.
    enum Origin: Hashable, Sendable {
        case shareSheet
        case shortcut(UUID?)

        var suffix: String {
            switch self {
            case .shareSheet: ""
            case .shortcut(let grant): "." + (grant?.uuidString ?? "review")
            }
        }

        init?(suffix: String?) {
            guard let suffix else {
                self = .shareSheet
                return
            }
            if suffix == "review" {
                self = .shortcut(nil)
            } else if let grant = UUID(uuidString: suffix) {
                self = .shortcut(grant)
            } else {
                return nil
            }
        }
    }

    let batch: UUID
    let index: Int
    let digest: String
    let kind: Kind
    let received: Date
    let size: Int
    var origin: Origin = .shareSheet

    var id: String { "\(batch.uuidString).\(index).\(digest)" }
    var name: String { "\(index).\(digest).\(kind.rawValue)" + origin.suffix }

    static func fingerprint(_ data: Data) -> String {
        let alphabet = Array("0123456789abcdef".utf8)
        return String(
            decoding: SHA256.hash(data: data).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] },
            as: UTF8.self)
    }

    static func read(_ url: URL, maximumBytes: Int = ShareWriter.maximumBytes) throws -> Data {
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost" else {
            throw ShareFailure.unsupported
        }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ShareFailure.unsupported }
        guard let size = info.fileSize, size > 0 else { throw ShareFailure.empty }
        guard size <= maximumBytes else { throw ShareFailure.size }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var bytes = Data()
        while let block = try file.read(upToCount: 128 * 1024), !block.isEmpty {
            guard bytes.count + block.count <= maximumBytes else { throw ShareFailure.size }
            bytes.append(block)
        }
        guard bytes.count == size else { throw ShareFailure.changed }
        return bytes
    }
}

/// The extension publishes a whole directory with one rename. Readers never
/// observe an incomplete attachment, even if the host kills a share halfway.
struct ShareFolder: Sendable {
    let root: URL
    private var fm: FileManager { FileManager.default }

    init(root: URL? = nil) throws {
        var folder: URL
        if let root {
            folder = root
        } else {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "FolioAppGroup") as? String,
                group.hasPrefix("group."),
                let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            else { throw ShareFailure.unavailable }
            folder = base.appending(path: "Library/Application Support/folio-incoming")
        }
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        self.root = folder
    }

    func files() throws -> [ShareFile] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        let batches = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
        var files = [ShareFile]()
        for batch in batches {
            let name = batch.lastPathComponent
            guard let id = UUID(uuidString: name) else { continue }
            let props = try batch.resourceValues(forKeys: keys)
            guard props.isDirectory == true, props.isSymbolicLink != true else { continue }
            let received = props.creationDate ?? .distantPast
            for file in try fm.contentsOfDirectory(at: batch, includingPropertiesForKeys: [.fileSizeKey]) {
                let parts = file.lastPathComponent.components(separatedBy: ".")
                guard (3...4).contains(parts.count), let index = Int(parts[0]),
                    (0..<ShareWriter.maximumCount).contains(index),
                    parts[1].utf8.count == 64, parts[1].allSatisfy(\.isHexDigit),
                    let kind = ShareFile.Kind(rawValue: parts[2]),
                    let origin = ShareFile.Origin(suffix: parts.count == 4 ? parts[3] : nil)
                else { continue }
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
                    continue
                }
                files.append(
                    ShareFile(
                        batch: id, index: index, digest: parts[1], kind: kind, received: received, size: size,
                        origin: origin))
            }
        }
        return files.sorted {
            if $0.batch == $1.batch { return $0.index < $1.index }
            if $0.received == $1.received { return $0.batch.uuidString < $1.batch.uuidString }
            return $0.received < $1.received
        }
    }

    func data(for file: ShareFile) throws -> Data {
        let bytes = try ShareFile.read(root.appending(path: file.batch.uuidString).appending(path: file.name))
        guard bytes.count == file.size, ShareFile.fingerprint(bytes) == file.digest else { throw ShareFailure.changed }
        return bytes
    }

    private func write(_ operation: () throws -> Void) throws {
        var coordination: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: root, options: [], error: &coordination) { _ in
            result = Result { try operation() }
        }
        guard coordination == nil, let result else { throw ShareFailure.unavailable }
        try result.get()
    }

    func publish(_ staging: URL, batch: UUID, files incoming: [ShareFile]) throws {
        try write {
            let current = try files()
            let digests = Set(current.map(\.digest))
            let new = incoming.filter { !digests.contains($0.digest) }
            guard new.count + current.count <= 160,
                (current + new).reduce(0, { $0 + $1.size }) <= 256 * 1024 * 1024
            else { throw ShareFailure.full }
            for file in incoming where digests.contains(file.digest) {
                try fm.removeItem(at: staging.appending(path: file.name))
            }
            if new.isEmpty {
                try fm.removeItem(at: staging)
            } else {
                try fm.moveItem(at: staging, to: root.appending(path: batch.uuidString))
            }
        }
    }

    func remove(_ files: [ShareFile]) throws {
        try write {
            for file in files {
                let folder = root.appending(path: file.batch.uuidString)
                let item = folder.appending(path: file.name)
                if fm.fileExists(atPath: item.path) { try fm.removeItem(at: item) }
                if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try fm.removeItem(at: folder) }
            }
        }
    }

    func discardAbandonedWrites() throws {
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
        where url.lastPathComponent.hasPrefix(".partial-") {
            if let date = try url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                date.timeIntervalSinceNow < -86400
            {
                try? fm.removeItem(at: url)
            }
        }
    }
}
