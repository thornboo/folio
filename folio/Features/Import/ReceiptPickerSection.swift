import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ReceiptPickerSection: View {
    @Binding var images: [ReceiptImage]
    @Binding var busy: Bool
    @Binding var error: String?

    @Environment(\.scenePhase) private var phase
    @State private var photos: [PhotosPickerItem] = []
    @State private var filesPresented = false
    @Binding var inspecting: ReceiptImage?
    var fromInbox = false
    @State private var work: Task<Void, Never>?
    @State private var completed = 0
    @State private var total = 0

    private var remaining: Int { max(0, ReceiptPreview.maximumCount - images.count) }

    var body: some View {
        Section {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                row(image, number: index + 1)
            }
            if busy {
                HStack(spacing: 16) {
                    ProgressView(value: Double(completed), total: Double(max(1, total))) {
                        Text("本机检查中 · \(completed) / \(total)").font(.footnote).monospacedDigit()
                    }
                    Button("取消", action: stop).buttonStyle(.borderless)
                        .accessibilityIdentifier("receipts.cancelLoading")
                }
                .padding(.vertical, 4)
            } else if !fromInbox && remaining > 0 {
                let photoTitle = images.isEmpty ? "从照片选择" : "继续添加照片"
                PhotosPicker(
                    selection: $photos, maxSelectionCount: remaining, selectionBehavior: .ordered,
                    matching: .images, preferredItemEncoding: .current
                ) {
                    Label(photoTitle, systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("receipts.pick")
                Button {
                    filesPresented = true
                } label: {
                    Label("从文件选择图片", systemImage: "folder")
                }
                .accessibilityIdentifier("receipts.files")
            }
        } header: {
            HStack {
                Text("账单图片")
                Spacer()
                Text("\(images.count) / \(ReceiptPreview.maximumCount)").monospacedDigit()
            }
        } footer: {
            if fromInbox {
                Text("点开可检查或补充遮挡。移出的图片和尚未识别的图片会留在收件箱。")
            } else if images.isEmpty {
                Text("每张图片保留一笔交易，单张最多 16 MB。选择后先在本机检查敏感信息。")
            } else {
                Text("点开图片核对遮挡范围。自动遮挡可能有遗漏，手动补遮后该笔需自行核对。")
            }
        }
        .listRowBackground(FolioTheme.card)
        .onChange(of: photos) { _, selection in
            guard !selection.isEmpty else { return }
            photos = []
            prepare(selection.map(Input.photo))
        }
        .fileImporter(isPresented: $filesPresented, allowedContentTypes: [.image], allowsMultipleSelection: true) {
            result in
            switch result {
            case .success(let urls): prepare(urls.map(Input.file))
            case .failure(let failure):
                if (failure as? CocoaError)?.code != .userCancelled { error = "无法打开所选图片，请检查文件是否可用。" }
            }
        }
        .onChange(of: phase) {
            if phase == .background {
                stop()
                photos = []
                filesPresented = false
                images = []
            }
        }
        .onDisappear { stop() }
    }

    private func row(_ image: ReceiptImage, number: Int) -> some View {
        HStack(spacing: 10) {
            Button {
                inspecting = image
            } label: {
                HStack(spacing: 12) {
                    if let thumbnail = UIImage(data: image.jpeg) {
                        Image(uiImage: thumbnail).resizable().scaledToFit()
                            .frame(width: 44, height: 56).background(FolioTheme.cardSecondary)
                            .clipShape(.rect(cornerRadius: 6)).accessibilityHidden(true)
                            .privacySensitive().opacity(phase == .active ? 1 : 0)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("第 \(number) 张").font(.subheadline.weight(.medium))
                        if !image.inspected {
                            Text("隐私检查未完成，无法发送").foregroundStyle(FolioTheme.danger)
                        } else if image.text.isEmpty {
                            Text("需自行核对，不能自动入账").foregroundStyle(.secondary)
                        } else {
                            Text(image.redactions > 0 ? "已遮挡 \(image.redactions) 处，点开检查" : "点开检查并补充遮挡")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("receipts.image.\(number)")
            if !fromInbox || images.count > 1 {
                Button {
                    images.removeAll { $0.id == image.id }
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除第 \(number) 张图片")
                .accessibilityIdentifier("receipts.remove.\(number)")
            }
        }
        .disabled(busy)
    }

    private enum Input: Sendable {
        case photo(PhotosPickerItem)
        case file(URL)

        func read() async throws -> ReceiptImage {
            let file: ReceiptFile
            switch self {
            case .photo(let photo):
                guard let loaded = try await photo.loadTransferable(type: ReceiptFile.self) else {
                    throw ReceiptImageProcessor.Failure.invalid
                }
                file = loaded
            case .file(let url): file = try await ReceiptFile.read(url)
            }
            try Task.checkCancellation()
            return try await ReceiptImageProcessor.prepare(file.data)
        }
    }

    private func prepare(_ selection: [Input]) {
        guard phase != .background, !busy, !selection.isEmpty, remaining > 0 else { return }
        let items = Array(selection.prefix(remaining))
        completed = 0
        total = items.count
        busy = true
        error = nil
        work = Task {
            defer {
                if !Task.isCancelled {
                    work = nil
                    busy = false
                }
            }
            var failed = [String]()
            var duplicates = 0
            for (offset, item) in items.enumerated() {
                guard !Task.isCancelled else { return }
                do {
                    let image = try await item.read()
                    guard !Task.isCancelled, remaining > 0 else { return }
                    if images.contains(where: { $0.fingerprint == image.fingerprint }) {
                        duplicates += 1
                    } else {
                        images.append(image)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failed.append(String(offset + 1))
                }
                completed += 1
            }
            var notices: [String] = []
            if !failed.isEmpty {
                notices.append("本次选择的第 \(failed.joined(separator: "、")) 张读取失败。请选用 16 MB 以内的静态图片。")
            }
            if duplicates > 0 { notices.append("已跳过 \(duplicates) 张相同图片。") }
            if items.count < selection.count { notices.append("本批最多 \(ReceiptPreview.maximumCount) 张，其余图片请分批选择。") }
            if !notices.isEmpty { error = notices.joined() }
        }
    }

    private func stop() {
        guard work != nil else { return }
        work?.cancel()
        work = nil
        busy = false
    }
}

/// Read the temporary representation while it is valid. Both pickers have the
/// same byte limit and neither copies the original into the app's documents.
private struct ReceiptFile: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        // Ask for a temporary copy. Some Photos providers cannot vend an
        // in-place file. Read only this selection while the callback owns it.
        FileRepresentation(importedContentType: .image) { file in
            try await read(file.file)
        }
    }

    @concurrent
    static func read(_ url: URL) async throws -> Self {
        guard url.isFileURL else { throw ReceiptImageProcessor.Failure.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let limit = ReceiptImageProcessor.maximumInputBytes
        var result = Data()
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { item in
            do {
                let info = try item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? 0) <= limit else { return }
                let handle = try FileHandle(forReadingFrom: item)
                defer { try? handle.close() }
                var data = Data()
                while let bytes = try handle.read(upToCount: 128 * 1024), !bytes.isEmpty {
                    guard !Task.isCancelled, data.count + bytes.count <= limit else { return }
                    data.append(bytes)
                }
                result = data
            } catch { return }
        }
        try Task.checkCancellation()
        guard failure == nil, !result.isEmpty else { throw ReceiptImageProcessor.Failure.invalid }
        return Self(data: result)
    }
}
