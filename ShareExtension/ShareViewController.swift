import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let extensionContext else { return }
        let session = ShareSession(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(session: session))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        preferredContentSize = CGSize(width: 420, height: 370)
    }
}

private struct ShareView: View {
    let session: ShareSession

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("保存 \(session.count) 项到本机收件箱", systemImage: "tray.and.arrow.down")
                        .font(.headline)
                    Text("文件仅保存在本机。ZIP 压缩包请在 folio 内打开核对。其他账单中符合已启用规则的支出会在打开应用后自动入账。")
                        .foregroundStyle(.secondary)
                    if let issue = session.issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                    if session.saving {
                        ProgressView(value: Double(session.completed), total: Double(session.count)) {
                            Text("正在保存第 \(session.completed + 1) 项，共 \(session.count) 项")
                        }
                    } else if session.canSave {
                        Button(action: session.save) {
                            Text("保存到收件箱").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .accessibilityIdentifier("share.save")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("分享到 folio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel, action: session.cancel)
                        .accessibilityIdentifier("share.cancel")
                }
            }
        }
        .interactiveDismissDisabled(session.saving)
        .onDisappear(perform: session.cancel)
    }
}

@MainActor
@Observable
private final class ShareSession {
    private let context: NSExtensionContext
    private let providers: [NSItemProvider]
    private var writer: ShareWriter?
    private var loading: Progress?
    private var finished = false

    private(set) var completed = 0
    private(set) var issue: String?
    var count: Int { providers.count }
    var saving: Bool { writer != nil }
    var canSave: Bool { !finished && !saving && (1...ShareWriter.maximumCount).contains(count) }

    init(context: NSExtensionContext) {
        self.context = context
        providers = context.inputItems.compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] }
        if count == 0 {
            issue = ShareFailure.unsupported.errorDescription
        } else if count > ShareWriter.maximumCount {
            issue = "一次最多保存 \(ShareWriter.maximumCount) 项，请分批分享。"
        }
    }

    func save() {
        guard canSave else { return }
        do {
            issue = nil
            completed = 0
            writer = try ShareWriter()
            loadNext()
        } catch {
            fail(error)
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        loading?.cancel()
        writer?.cancel()
        writer = nil
        context.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func fail(_ error: Error) {
        writer?.cancel()
        writer = nil
        issue = (error as? ShareFailure)?.errorDescription ?? "未能保存这批内容。请确认文件已下载到本机，再试一次。"
    }

    private func loadNext() {
        guard let writer, !finished else { return }
        if completed == count {
            do {
                try writer.publish()
                finished = true
                self.writer = nil
                context.completeRequest(returningItems: nil)
            } catch {
                fail(error)
            }
            return
        }

        let provider = providers[completed]
        let candidates = Representation.candidates(for: provider)
        load(provider, candidates: candidates[...], writer: writer)
    }

    private func load(_ provider: NSItemProvider, candidates: ArraySlice<Representation>, writer: ShareWriter) {
        guard let first = candidates.first else {
            fail(CocoaError(.fileReadUnknown))
            return
        }
        loading = first.read(from: provider, writer: writer) { [weak self] result in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                self.loading = nil
                switch result {
                case .success:
                    self.completed += 1
                    self.loadNext()
                case .failure(let error):
                    self.fail(error)
                case nil:
                    self.load(self.providers[self.completed], candidates: candidates.dropFirst(), writer: writer)
                }
            }
        }
    }
}

private enum Representation: Sendable {
    case file(String)
    case fileURL
    case data(String)

    static func candidates(for provider: NSItemProvider) -> [Self] {
        let identifiers = provider.registeredTypeIdentifiers
        let primary = identifiers.first { identifier in
            if identifier == "org.openxmlformats.spreadsheetml.sheet" { return true }
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .image) || type.conforms(to: .commaSeparatedText)
                || type.conforms(to: .tabSeparatedText)
        }
        let specific = primary ?? identifiers.first { $0 == UTType.zip.identifier }
        let hasFileURL = identifiers.contains(UTType.fileURL.identifier)
        let isLinkOrText =
            provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.text.identifier)
        let generic = identifiers.contains(UTType.data.identifier) && (hasFileURL || !isLinkOrText)

        var result: [Self] = []
        if let specific { result.append(.file(specific)) }
        if hasFileURL { result.append(.fileURL) }
        if generic { result.append(.file(UTType.data.identifier)) }
        if let specific {
            result.append(.data(specific))
        } else if generic && !hasFileURL {
            result.append(.data(UTType.data.identifier))
        }
        return result
    }

    // Only try another representation when the provider could not supply this one.
    // A validation or storage failure aborts the entire batch.
    func read(
        from provider: NSItemProvider, writer: ShareWriter,
        completion: @escaping @Sendable (Result<Void, Error>?) -> Void
    ) -> Progress? {
        let name = provider.suggestedName
        switch self {
        case .file(let identifier):
            return provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url else { return completion(nil) }
                // The provider deletes this temporary file as soon as this callback returns.
                completion(Result { try Self.copy(url, name: name, type: UTType(identifier), writer: writer) })
            }
        case .fileURL:
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                // Files can return an NSURL or its binary file:// representation.
                let url: URL?
                if let data = item as? Data, data.count <= 16_384, data.starts(with: "file://".utf8) {
                    url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true)
                } else {
                    url = item as? URL
                }
                guard let url else { return completion(nil) }
                completion(Result { try Self.copy(url, name: name, type: nil, writer: writer) })
            }
            return nil
        case .data(let identifier):
            return provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, _ in
                guard let data else { return completion(nil) }
                completion(Result { try writer.append(data: data, suggestedName: name, type: UTType(identifier)) })
            }
        }
    }

    private static func copy(_ url: URL, name: String?, type: UTType?, writer: ShareWriter) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try writer.append(file: url, suggestedName: name, type: type)
    }
}
