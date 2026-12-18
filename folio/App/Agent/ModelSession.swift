import Foundation
import Observation
import UIKit

struct ModelPreview: Identifiable, Sendable {
    enum Purpose: Equatable, Sendable {
        case connection
        case example
        case ledger(revision: UUID, binding: UUID, report: UUID)
        case analysis(revision: UUID, binding: UUID, analysis: UUID)
        case question(key: FinancialAnalysis.Key, binding: UUID)
    }

    let id = UUID()
    let profile: ModelProfile
    let version: UUID
    let purpose: Purpose
    let prompt: ModelPrompt
    let expires = ContinuousClock.now.advanced(by: .seconds(300))

    fileprivate init(profile: ModelProfile, version: UUID, purpose: Purpose, prompt: ModelPrompt) {
        self.profile = profile
        self.version = version
        self.purpose = purpose
        self.prompt = prompt
    }
}

struct ModelResult: Sendable {
    let choices: [ModelPrompt.Choice]
    let usage: ModelUsage?
}

/// An in-memory ticket can be created only by the foreground confirmation
/// path. It never leaves this process, even if delivery status is uncertain.
actor ModelConsent {
    private var preview: ModelPreview?

    fileprivate init(_ preview: ModelPreview) {
        self.preview = preview
    }

    func consume() throws -> ModelPreview {
        guard let value = preview, .now < value.expires else { throw RemoteModelError.changed }
        preview = nil
        return value
    }
}

extension AgentCoordinator {
    /// Opt-in ranking is a single exchange per preview, independent of the
    /// automatic local tool loop. Never serialize an AgentReport or snapshot.
    static func reviewPrompt(_ report: AgentReport, goal: ModelGoal, fields: ModelFields) throws -> ModelPrompt {
        let counts = Dictionary(grouping: report.findings, by: \.kind.modelTopic).mapValues(\.count)
        let repeated = report.frequentGroups
        return try ModelPrompt(
            goal: goal, fields: fields, refunds: counts[.refund, default: 0],
            duplicates: counts[.duplicate, default: 0],
            review: counts[.review, default: 0], incoming: counts[.incoming, default: 0],
            small: report.small.entries.count,
            repeatCounts: repeated.map(\.entries.count), totalBand: SpendingBand(total: report.small.totalFen))
    }
}

@MainActor @Observable
final class ModelSession {
    private(set) var settings: ModelPreferences?
    private(set) var preview: ModelPreview?
    private(set) var result: ModelResult?
    private(set) var busy = false
    private var owner: UUID?
    private var reportID: UUID?
    private var analysisID: UUID?
    private var question: (key: FinancialAnalysis.Key, binding: UUID, expires: ContinuousClock.Instant)?
    private var focuses: [String: AgentFocus] = [:]
    @ObservationIgnored private let vault: ModelVault
    @ObservationIgnored private let transport: any ModelTransport
    @ObservationIgnored private var worker: Task<ModelResult, Error>?
    @ObservationIgnored private var generation = UUID()

    init(vault: ModelVault, transport: any ModelTransport = SystemModelTransport()) {
        self.vault = vault
        self.transport = transport
    }

    func clear(forgetSettings: Bool = false) {
        owner = nil
        reportID = nil
        analysisID = nil
        question = nil
        focuses.removeAll()
        generation = UUID()
        worker?.cancel()
        worker = nil
        busy = false
        preview = nil
        result = nil
        if forgetSettings { settings = nil }
    }

    /// A window must never borrow another window's preview, result or cancellation.
    func owns(_ id: UUID, in ledger: LedgerSession) -> Bool {
        guard id == owner else { return false }
        if let question {
            return question.key == ledger.analysisKey && question.binding == ledger.modelBinding
                && settings?.permission?.allowsQuestionTopics == true && .now < question.expires
        }
        if let analysisID { return ledger.currentAnalysis?.id == analysisID }
        guard let reportID else { return true }
        guard case .ready(_, let report) = ledger.agent.state else { return false }
        return reportID == report.reviewID
    }

    func discard(_ id: UUID?) {
        if let id, owner == id { clear() }
    }

    func financialSignal(for choice: String, owner: UUID, in ledger: LedgerSession) -> FinancialSignal? {
        guard analysisID != nil, owns(owner, in: ledger) else { return nil }
        return result?.choices.first { $0.id == choice }?.signal
    }

    func questionIntent(owner: UUID, in ledger: LedgerSession) -> QuestionIntent? {
        guard let question, owns(owner, in: ledger), UIApplication.shared.applicationState == .active,
            let result, result.choices.count == 1,
            (try? ledger.verifyActionScope(revision: question.key.revision, binding: question.binding)) != nil
        else { return nil }
        return result.choices.first?.intent
    }

    func focus(for choice: String, owner: UUID, in ledger: LedgerSession) -> AgentFocus? {
        guard owns(owner, in: ledger), result?.choices.contains(where: { $0.id == choice }) == true,
            let focus = focuses[choice], ledger.modelBinding == focus.binding,
            case .ready(let current) = ledger.state, current.revision == focus.revision,
            !ledger.preferences.bool(forKey: "maskAmounts")
        else { return nil }
        return focus
    }

    func recognizes(_ focus: AgentFocus) -> Bool {
        guard let alias = focus.alias else { return true }
        return focuses[alias]?.id == focus.id && result?.choices.contains(where: { $0.id == alias }) == true
    }

    func reload() async throws {
        // Settings are shared across scenes. Reading an unchanged Keychain
        // record must not consume another window's preview or cancel its POST.
        let token = generation
        let loaded = try await vault.preferences()
        try Task.checkCancellation()
        guard token == generation else { throw RemoteModelError.cancelled }
        if owner != nil, settings?.version != loaded.version { clear() }
        settings = loaded
    }

    func edit(_ edit: ModelVault.Edit) async throws {
        guard let settings else { throw RemoteModelError.storage }
        clear()
        let token = generation
        let updated = try await vault.change(edit, version: settings.version)
        guard token == generation else { throw RemoteModelError.cancelled }
        self.settings = updated
    }

    func prepareCheck(_ id: UUID, example: Bool) throws {
        guard !busy else { throw RemoteModelError.busy }
        clear()
        guard let settings, let profile = settings.profiles.first(where: { $0.id == id }) else {
            throw RemoteModelError.changed
        }
        preview = try ModelPreview(
            profile: profile, version: settings.version, purpose: example ? .example : .connection,
            prompt: example ? ModelPrompt.example() : .probe)
        owner = preview?.id
    }

    func prepareReview(in ledger: LedgerSession, goal: ModelGoal, fields: ModelFields) throws {
        guard !busy else { throw RemoteModelError.busy }
        clear()
        guard let settings, case .ready(let snapshot, let report) = ledger.agent.state else {
            throw RemoteModelError.changed
        }
        let scope = try ledger.reviewWorkspace(for: snapshot.revision)
        guard let profile = settings.active(in: scope.binding), let permission = settings.permission,
            fields.valid, fields.isSubset(of: permission.fields)
        else { throw RemoteModelError.privacy }
        let prompt = try AgentCoordinator.reviewPrompt(report, goal: goal, fields: fields)
        focuses = try report.focuses(for: prompt, revision: snapshot.revision, binding: scope.binding)
        preview = ModelPreview(
            profile: profile, version: settings.version,
            purpose: .ledger(revision: snapshot.revision, binding: scope.binding, report: report.reviewID),
            prompt: prompt)
        owner = preview?.id
        reportID = report.reviewID
    }

    func prepareAnalysis(in ledger: LedgerSession, signals: Set<FinancialSignal>) throws {
        guard !busy else { throw RemoteModelError.busy }
        clear()
        guard let settings, let report = ledger.currentAnalysis else { throw RemoteModelError.changed }
        let revision = report.key.revision
        let scope = try ledger.reviewWorkspace(for: revision)
        guard let profile = settings.active(in: scope.binding), settings.permission?.allowsFinancialTopics == true,
            !signals.isEmpty, signals.isSubset(of: report.signals)
        else { throw RemoteModelError.privacy }
        preview = try ModelPreview(
            profile: profile, version: settings.version,
            purpose: .analysis(revision: revision, binding: scope.binding, analysis: report.id),
            prompt: ModelPrompt(signals: Array(signals)))
        owner = preview?.id
        analysisID = report.id
    }

    func prepareQuestion(in ledger: LedgerSession, sketch: QuestionSketch) throws {
        guard !busy else { throw RemoteModelError.busy }
        clear()
        guard let settings, let key = ledger.analysisKey else { throw RemoteModelError.changed }
        let scope = try ledger.reviewWorkspace(for: key.revision)
        guard let profile = settings.active(in: scope.binding), settings.permission?.allowsQuestionTopics == true
        else { throw RemoteModelError.privacy }
        let item = try ModelPreview(
            profile: profile, version: settings.version, purpose: .question(key: key, binding: scope.binding),
            prompt: ModelPrompt(sketch: sketch))
        preview = item
        owner = item.id
        question = (key, scope.binding, item.expires)
    }

    private func validate(_ item: ModelPreview, in ledger: LedgerSession, generation token: UUID) throws {
        guard generation == token, settings?.version == item.version, .now < item.expires,
            !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable,
            UIApplication.shared.applicationState == .active
        else { throw RemoteModelError.changed }
        switch item.purpose {
        case .connection, .example: break
        case .ledger(let revision, let binding, let reportID):
            guard case .ready(let snapshot, let report) = ledger.agent.state, snapshot.revision == revision,
                report.reviewID == reportID
            else {
                throw RemoteModelError.changed
            }
            _ = try ledger.verifyActionScope(revision: revision, binding: binding)
        case .analysis(let revision, let binding, let id):
            guard item.prompt.canRankSignals else { throw RemoteModelError.privacy }
            guard let current = ledger.currentAnalysis, current.id == id, current.key.revision == revision,
                settings?.permission?.allowsFinancialTopics == true
            else { throw RemoteModelError.changed }
            _ = try ledger.verifyActionScope(revision: revision, binding: binding)
        case .question(let key, let binding):
            guard item.prompt.canClassifyQuestion else { throw RemoteModelError.privacy }
            guard question?.key == key, question?.binding == binding, owns(item.id, in: ledger)
            else { throw RemoteModelError.changed }
            _ = try ledger.verifyActionScope(revision: key.revision, binding: binding)
        }
    }

    /// Consume this preview synchronously before suspending. A retry, including
    /// after a timeout, needs a fresh preview and another deliberate tap.
    func send(_ id: UUID, in ledger: LedgerSession) async throws {
        guard !busy, let item = preview, item.id == id else { throw RemoteModelError.changed }
        preview = nil
        let token = generation
        try validate(item, in: ledger, generation: token)
        busy = true
        let worker = Task { [vault, transport] in
            try await vault.exchange(ModelConsent(item), via: transport) { [weak self, weak ledger] in
                guard let self, let ledger else { throw RemoteModelError.cancelled }
                try self.validate(item, in: ledger, generation: token)
            }
        }
        self.worker = worker
        defer {
            if generation == token {
                self.worker = nil
                busy = false
            }
        }
        let outcome = await withTaskCancellationHandler {
            await worker.result
        } onCancel: {
            worker.cancel()
        }
        let latest = try? await vault.preferences()
        try validate(item, in: ledger, generation: token)
        guard let latest, latest.version == item.version else { throw RemoteModelError.changed }
        settings = latest
        result = try outcome.get()
    }
}
