import Foundation
import Observation
import UIKit

@MainActor @Observable
final class LedgerSession {
    enum State {
        case loading
        case ready(LedgerSnapshot)
        case locked
        case unavailable(String)
    }

    private(set) var state: State = .loading
    private(set) var saving = false
    private var loading = false
    private var store: LedgerStore?
    private var generation = UUID()
    private let file: URL
    let preferences: UserDefaults

    init() {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            let fixtureID = environment["FOLIO_TEST_LEDGER"].flatMap(UUID.init(uuidString:))
            let testHost = environment["XCTestConfigurationFilePath"] != nil
            if let id = fixtureID ?? (testHost ? UUID() : nil) {
                file = URL.temporaryDirectory.appending(path: "folio-tests/\(id.uuidString)/ledger.sqlite")
                // Relaunches keep a fixture's mask setting without touching the app's standard defaults.
                preferences = UserDefaults(suiteName: "folio.tests.\(id.uuidString)") ?? .standard
                return
            }
        #endif
        preferences = .standard
        file = URL.applicationSupportDirectory.appending(path: "folio/ledger.sqlite")
    }

    func load() async {
        guard !saving, !loading else { return }
        guard UIApplication.shared.isProtectedDataAvailable else {
            lock()
            return
        }
        loading = true
        let token = generation
        defer { if token == generation { loading = false } }
        if store == nil { state = .loading }
        do {
            let db: LedgerStore
            if let store {
                db = store
            } else {
                db = try await LedgerStore.open(at: file)
            }
            let data = try await db.snapshot()
            guard token == generation else { return }
            store = db
            state = .ready(data)
        } catch {
            guard token == generation else { return }
            showFailure(error)
        }
    }

    func previewImport(_ document: StatementDocument, options: ImportOptions) async throws -> ImportPreview {
        guard let store, !saving else { throw ImportError.stale }
        let token = generation
        let preview = try await store.previewImport(document, options: options)
        guard token == generation else { throw ImportError.stale }
        return preview
    }

    func save(_ action: (LedgerStore) async throws -> Void) async throws {
        guard let store, !saving else { throw LedgerError.inconsistentData }
        // Ignore any earlier refresh that finishes after this write.
        generation = UUID()
        let token = generation
        loading = false
        saving = true
        defer { if generation == token { saving = false } }
        try await action(store)
        // The commit succeeded. A read failure must never invite the user to post it again.
        do {
            let data = try await store.snapshot()
            guard generation == token else { return }
            state = .ready(data)
        } catch {
            guard generation == token else { return }
            showFailure(error)
        }
    }

    func lock() {
        generation = UUID()
        loading = false
        saving = false
        state = .locked
        let previous = store
        store = nil
        Task { try? await previous?.close() }
    }

    private func showFailure(_ error: Error) {
        store = nil
        switch error {
        case LedgerStore.OpenError.unsupportedVersion:
            state = .unavailable("账本来自更新版本的 folio。请升级应用后再打开。")
        case LedgerStore.OpenError.unrecognizedDatabase:
            state = .unavailable("无法识别账本结构。已保留原文件，请检查账本版本或备份。")
        default:
            state = .unavailable("请检查设备是否已解锁，以及存储空间是否充足。原账本会保留。")
        }
    }
}
