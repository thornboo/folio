import Foundation
import ImageIO
import UniformTypeIdentifiers

/// NSItemProvider can deliver on any queue. Cancellation from the UI and
/// publication are mutually exclusive with a provider writing a file.
final class ShareWriter: @unchecked Sendable {
    static let maximumCount = 24
    static let maximumBytes = 16 * 1024 * 1024
    private let folder: ShareFolder
    private let origin: ShareFile.Origin
    private let batch = UUID()
    private let staging: URL
    private let lock = NSLock()
    private var closed = false
    private var count = 0
    private var bytes = 0
    private var incoming = [ShareFile]()

    init(root: URL? = nil, origin: ShareFile.Origin = .shareSheet) throws {
        self.origin = origin
        folder = try ShareFolder(root: root)
        staging = folder.root.appending(path: ".partial-" + batch.uuidString)
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
    }

    deinit { cancel() }

    func append(file: URL, suggestedName: String?, type: UTType?) throws {
        let data = try ShareFile.read(file)
        let hint = [suggestedName, file.lastPathComponent].compactMap { $0 }.first {
            ["csv", "tsv", "xlsx", "zip"].contains(($0 as NSString).pathExtension.lowercased())
        }
        try append(data: data, suggestedName: hint, type: type)
    }

    func append(data: Data, suggestedName: String?, type: UTType?) throws {
        try lock.withLock {
            guard !closed else { throw ShareFailure.changed }
            guard !data.isEmpty else { throw ShareFailure.empty }
            guard count < Self.maximumCount, data.count <= Self.maximumBytes,
                bytes + data.count <= 96 * 1024 * 1024
            else { throw ShareFailure.size }
            let digest = ShareFile.fingerprint(data)
            count += 1
            bytes += data.count
            guard !incoming.contains(where: { $0.digest == digest }) else { return }
            let kind = try Self.kind(of: data, name: suggestedName, type: type)
            var file = ShareFile(
                batch: batch, index: count - 1, digest: digest, kind: kind, received: .now, size: data.count,
                origin: origin)
            // A shortcut's posting grant does not extend to documents inside an archive.
            if kind == .zip, case .shortcut = origin { file.origin = .shortcut(nil) }
            try data.write(
                to: staging.appending(path: file.name), options: [.withoutOverwriting, .completeFileProtection])
            incoming.append(file)
        }
    }

    func publish() throws {
        try lock.withLock {
            guard !closed, !incoming.isEmpty else { throw ShareFailure.empty }
            try folder.publish(staging, batch: batch, files: incoming)
            closed = true
        }
    }

    func cancel() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            try? FileManager.default.removeItem(at: staging)
        }
    }

    private static func kind(of data: Data, name: String?, type: UTType?) throws -> ShareFile.Kind {
        let suffix = ((name ?? "") as NSString).pathExtension.lowercased()
        let workbook = suffix == "xlsx" || type?.identifier == "org.openxmlformats.spreadsheetml.sheet"
        if workbook || suffix == "zip" || type == .zip {
            // A nonempty ZIP needs a local header, a directory entry and an end record.
            // The app validates each entry before extraction.
            guard data.count >= 30 + 46 + 22, data.starts(with: [0x50, 0x4b, 0x03, 0x04]),
                data.suffix(22 + Int(UInt16.max)).range(of: Data([0x50, 0x4b, 0x05, 0x06])) != nil
            else { throw ShareFailure.unsupported }
            return workbook ? .xlsx : .zip
        }
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetType(source) != nil
        {
            let image = try staticImage(data, source: source)
            guard CGImageSourceGetStatus(image) == .statusComplete else { throw ShareFailure.changed }
            return .image
        }
        if suffix == "csv" || type?.conforms(to: .commaSeparatedText) == true { return .csv }
        if suffix == "tsv" || type?.conforms(to: .tabSeparatedText) == true { return .tsv }
        throw ShareFailure.unsupported
    }

    static func staticImage(_ data: Data, source: CGImageSource? = nil) throws -> CGImageSource {
        let formats: [UTType] = [.jpeg, .png, .heic, .heif, .gif, .webP]
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = source ?? CGImageSourceCreateWithData(data as CFData, options),
            let type = CGImageSourceGetType(source), formats.contains(where: { $0.identifier == type as String }),
            CGImageSourceGetCount(source) == 1,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ShareFailure.unsupported }
        guard (1...32_768).contains(width), (1...32_768).contains(height), width * height <= 64_000_000
        else { throw ShareFailure.size }
        return source
    }
}
