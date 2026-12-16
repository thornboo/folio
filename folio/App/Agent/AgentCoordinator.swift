import Foundation

struct AgentProgress: Sendable {
    let completed: Int
    let total: Int
    let reused: Int
}

struct AgentReport: Sendable {
    let batches: [AgentBatch]
    let findings: [AgentFinding]
    let sharedExpenses: [AgentSharedExpense]
    let small: SmallSpending
    let projection: SpendingPlan.Projection?
    let reused: Int

    var added: Int { batches.reduce(0) { $0 + $1.batch.added } }
    var matched: Int { batches.reduce(0) { $0 + $1.batch.matched } }
    var duplicates: Int { batches.reduce(0) { $0 + $1.batch.duplicate } }
    var skipped: Int { batches.reduce(0) { $0 + $1.batch.skipped } }
}

/// The host owns scope, pagination, math, validation and persistence. A model can
/// only select offered read calls, and cannot supply a value for a result card.
struct AgentCoordinator: Sendable {
    let store: AgentTaskStore
    var model: any AgentModel = SimulatedAgentModel()

    typealias Progress = @Sendable (AgentProgress) async throws -> Void

    func review(
        _ snapshot: LedgerSnapshot, limitFen: Int64 = Int64(SmallSpending.defaultLimit),
        excluding historical: Set<String> = [], restart: Bool = false, progress: Progress = { _ in }
    ) async throws -> AgentReport {
        try Task.checkCancellation()
        let tools = AgentReadTools(snapshot: snapshot)
        let key = try AgentReviewKey(snapshot)
        let batches = tools.batches.filter { !historical.contains($0.batch.id) }
        let total = batches.reduce(0) { $0 + max(1, $1.events.count) }
        var completed = 0
        var reused = 0
        var results = [AgentFinding]()
        for batch in batches.reversed() {
            try Task.checkCancellation()
            let fingerprint = key.fingerprint(batch)
            var job = try await store.claim(
                key: batch.batch.id, fingerprint: fingerprint, total: batch.events.count, restart: restart)
            if job.state == .cancelled { throw AgentFailure.cancelled }
            if job.state == .failed { throw AgentFailure.failed }
            // A checkpoint is only a hint. Resolve every reference against current
            // evidence, including clock-dependent decisions, before displaying it.
            if !zip(job.findings, batch.events).allSatisfy({ $0 == tools.candidates(for: $1) }) {
                job = try await store.claim(
                    key: batch.batch.id, fingerprint: fingerprint, total: batch.events.count, restart: true)
            }
            reused += job.state == .succeeded ? max(1, job.completed) : job.completed
            if job.state == .running {
                do {
                    repeat {
                        try await progress(
                            AgentProgress(completed: completed + job.completed, total: total, reused: reused))
                        try Task.checkCancellation()
                        let events = batch.events.dropFirst(job.completed).prefix(7)
                        let page = try await inspect(batch, page: events, with: tools)
                        try Task.checkCancellation()
                        let done = job.completed + page.count == job.total
                        try await store.checkpoint(job, page: page, state: done ? .succeeded : .running)
                        job.findings.append(contentsOf: page)
                    } while job.completed < job.total
                } catch {
                    let state: AgentJob.State
                    if error as? AgentFailure == .cancelled {
                        state = .cancelled
                    } else if error is CancellationError || Task.isCancelled {
                        state = .paused
                    } else {
                        state = .failed
                    }
                    // GRDB cancels a write on a cancelled task. Give this bounded
                    // bookkeeping write its own task; the lease guards late completions.
                    let last = job
                    await Task { try? await store.checkpoint(last, page: [], state: state) }.value
                    throw error
                }
            }
            results.append(contentsOf: job.findings)
            completed += max(1, batch.events.count)
        }
        try await progress(AgentProgress(completed: completed, total: total, reused: reused))
        var small: SmallSpending?
        var projection: SpendingPlan.Projection?
        try await Self.round([AgentCall(.small), AgentCall(.available)], using: model) { call in
            switch call.tool {
            case .small:
                let summary = try tools.smallSpending(limitFen: limitFen)
                small = summary
                return .small(count: summary.entries.count)
            case .available:
                projection = tools.available
                return .available(projection != nil)
            default: throw AgentFailure.invalidRequest
            }
        }
        guard let small else { throw AgentFailure.invalidRequest }
        return AgentReport(
            batches: batches, findings: results, sharedExpenses: tools.sharedExpenses,
            small: small, projection: projection, reused: reused)
    }

    static func simulate(
        _ scenario: AgentScenario, in snapshot: LedgerSnapshot, using model: any AgentModel = SimulatedAgentModel()
    ) async throws -> CashPlan.Trial {
        var trial: CashPlan.Trial?
        try await round([AgentCall(.simulate)], using: model) { _ in
            trial = try AgentReadTools(snapshot: snapshot).simulate(scenario)
            return .simulated
        }
        guard let trial else { throw AgentFailure.invalidRequest }
        return trial
    }

    private func inspect(_ batch: AgentBatch, page: ArraySlice<ImportEvidence>, with tools: AgentReadTools) async throws
        -> [AgentFinding]
    {
        let offers = page.map { _ in AgentCall(.candidates) }
        let events = Dictionary(uniqueKeysWithValues: zip(offers.map(\.alias), page))
        var findings = [UUID: AgentFinding]()
        try await Self.round([AgentCall(.summary)] + offers, using: model) { call in
            if call.tool == .summary { return .summary(pending: batch.events.count) }
            guard let event = events[call.alias] else { throw AgentFailure.invalidRequest }
            let suggestion = tools.candidates(for: event)
            findings[call.alias] = suggestion
            return .finding(suggestion.kind)
        }
        return try offers.map { offer in
            guard let finding = findings[offer.alias] else { throw AgentFailure.invalidRequest }
            return finding
        }
    }

    private static func round(
        _ calls: [AgentCall], using model: any AgentModel, perform: (AgentCall) throws -> AgentTurn.Observation
    ) async throws {
        guard (1...8).contains(calls.count) else { throw AgentFailure.invalidRequest }
        var available = calls
        var observations = [AgentTurn.Observation]()
        while true {
            try Task.checkCancellation()
            let reply = try await model.next(AgentTurn(offers: available, observations: observations))
            try Task.checkCancellation()
            switch reply {
            case .finish:
                guard available.isEmpty else { throw AgentFailure.invalidRequest }
                return
            case .request(let call):
                guard let index = available.firstIndex(of: call) else { throw AgentFailure.invalidRequest }
                available.remove(at: index)
                observations.append(try perform(call))
            }
        }
    }
}
