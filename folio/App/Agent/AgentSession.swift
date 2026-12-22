import Foundation
import Observation

/// A foreground run owns one immutable read. Superseding a run cancels it and
/// waits for its final checkpoint before opening the next device connection.
@MainActor @Observable
final class AgentSession {
    enum Source: Sendable {
        case ledger(LedgerSnapshot, AgentWorkspace, includingHistory: Bool)
        #if DEBUG
            case demo
        #endif
    }

    enum State {
        case idle
        case running(AgentProgress?)
        case ready(LedgerSnapshot, AgentReport)
        case failed(AgentFailure)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var token = UUID()

    func clear() {
        token = UUID()
        worker?.cancel()
        state = .idle
    }

    func unavailable() {
        clear()
        state = .failed(.invalidCheckpoint)
    }

    func run(_ source: Source, limitFen: Int64, restart: Bool = false) async {
        guard !Task.isCancelled else { return }
        clear()
        let id = token
        let previous = worker
        state = .running(nil)
        let task = Task {
            await previous?.value
            guard !Task.isCancelled, token == id else { return }
            do {
                let snapshot: LedgerSnapshot
                let store: AgentTaskStore
                let excluded: Set<String>
                let publish: Bool
                switch source {
                case .ledger(let data, let workspace, let includingHistory):
                    snapshot = data
                    excluded = includingHistory ? [] : workspace.historical
                    publish = includingHistory
                    if !includingHistory
                        && !data.imports.batches.contains(where: { !$0.undone && !excluded.contains($0.id) })
                    {
                        state = .idle
                        return
                    }
                    store = try await AgentTaskStore.open(workspace)
                #if DEBUG
                    case .demo:
                        snapshot = try await AgentDemo.snapshot()
                        store = try await AgentTaskStore.open(nil)
                        excluded = []
                        publish = true
                #endif
                }
                defer { try? store.close() }
                let report = try await AgentCoordinator(store: store).review(
                    snapshot, limitFen: limitFen, excluding: excluded, restart: restart
                ) { [weak self] stage in
                    try await self?.update(stage, id: id)
                }
                try Task.checkCancellation()
                guard token == id else { return }
                state = publish ? .ready(snapshot, report) : .idle
            } catch {
                guard token == id else { return }
                state =
                    Task.isCancelled || error is CancellationError ? .idle : .failed(error as? AgentFailure ?? .failed)
            }
        }
        worker = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if token == id { worker = nil }
    }

    private func update(_ progress: AgentProgress, id: UUID) throws {
        guard token == id, !Task.isCancelled else { throw CancellationError() }
        state = .running(progress)
    }
}
