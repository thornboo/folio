import Foundation
import GRDB

struct AgentJob: Sendable {
    enum State: String, Sendable {
        case running, paused, succeeded, cancelled, failed
    }

    let id: String
    let revision: Int64
    let state: State
    let total: Int
    var findings: [AgentFinding]
    var completed: Int { findings.count }
}

/// The only database the coordinator can write. It has no ledger connection.
struct AgentTaskStore: Sendable {
    private let queue: DatabaseQueue
    private let binding: String
    private let process: String
    private static let processID = UUID()
    private static let schema = "agent_001_reviews"
    private static let steps = "agent_002_pending_steps"

    static func open(_ workspace: AgentWorkspace?) async throws -> AgentTaskStore {
        try AgentTaskStore(workspace: workspace)
    }

    init(workspace: AgentWorkspace? = nil, processID: UUID? = nil) throws {
        binding = (workspace?.binding ?? UUID()).uuidString
        process = (processID ?? Self.processID).uuidString
        var config = Configuration()
        config.foreignKeysEnabled = true
        if let workspace {
            queue = try DatabaseQueue(path: workspace.database.path, configuration: config)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete], ofItemAtPath: workspace.database.path)
        } else {
            queue = try DatabaseQueue(configuration: config)
        }

        var migrator = DatabaseMigrator()
        migrator.registerMigration(Self.schema) { db in
            try db.execute(
                sql: """
                    CREATE TABLE agent_tasks (
                        id TEXT PRIMARY KEY,
                        binding TEXT NOT NULL,
                        event_key TEXT NOT NULL,
                        fingerprint TEXT NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('running','paused','succeeded','cancelled','failed')),
                        total INTEGER NOT NULL CHECK (total>=0),
                        revision INTEGER NOT NULL CHECK (revision>0),
                        owner TEXT, lease_until INTEGER,
                        updated_at INTEGER NOT NULL,
                        UNIQUE(binding,event_key),
                        CHECK ((state='running')=(owner IS NOT NULL)),
                        CHECK ((state='running')=(lease_until IS NOT NULL))
                    ) STRICT;
                    CREATE TABLE agent_findings (
                        task_id TEXT NOT NULL REFERENCES agent_tasks(id) ON DELETE CASCADE,
                        ordinal INTEGER NOT NULL CHECK (ordinal>=0),
                        event_id TEXT NOT NULL,
                        kind TEXT NOT NULL CHECK (kind IN ('review','ambiguous','possibleReturn','refund','link')),
                        transaction_id TEXT,
                        PRIMARY KEY (task_id,ordinal),
                        UNIQUE (task_id,event_id),
                        CHECK ((kind IN ('refund','link'))=(transaction_id IS NOT NULL))
                    ) STRICT;
                    CREATE TABLE agent_events (
                        task_id TEXT NOT NULL REFERENCES agent_tasks(id) ON DELETE CASCADE,
                        revision INTEGER NOT NULL,
                        state TEXT NOT NULL CHECK (state IN ('running','paused','succeeded','cancelled','failed')),
                        created_at INTEGER NOT NULL,
                        PRIMARY KEY (task_id,revision,state)
                    ) STRICT;
                    PRAGMA user_version=1;
                    """)
        }
        migrator.registerMigration(Self.steps) { db in
            try db.execute(
                sql: """
                    CREATE TABLE agent_steps (
                        request_id TEXT PRIMARY KEY,
                        binding TEXT NOT NULL,
                        task_id TEXT NOT NULL,
                        group_id TEXT NOT NULL,
                        digest BLOB NOT NULL CHECK (length(digest)=32),
                        ordinal INTEGER NOT NULL CHECK (ordinal>=0 AND ordinal<item_count),
                        item_count INTEGER NOT NULL CHECK (item_count BETWEEN 1 AND 20),
                        is_undo INTEGER NOT NULL CHECK (is_undo IN (0,1)),
                        UNIQUE (binding,group_id,ordinal)
                    ) STRICT;
                    PRAGMA user_version=2;
                    """)
        }
        try queue.read { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version")
            let applied = try migrator.appliedMigrations(db)
            let objects = try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%'")
            guard
                (version == 0 && applied.isEmpty && objects == 0)
                    || (version == 1 && applied == [Self.schema])
                    || (version == 2 && applied == [Self.schema, Self.steps])
            else { throw AgentFailure.invalidCheckpoint }
        }
        try migrator.migrate(queue)
    }

    func close() throws { try queue.close() }

    private static func readJob(_ db: Database, row: Row) throws -> AgentJob {
        // A damaged device cache must fail this review without terminating the host app.
        let id: String = try row.decode(forColumn: "id")
        let total: Int = try row.decode(forColumn: "total")
        let revision: Int64 = try row.decode(forColumn: "revision")
        guard total >= 0, revision > 0, let state = AgentJob.State(rawValue: try row.decode(forColumn: "state"))
        else { throw AgentFailure.invalidCheckpoint }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM agent_findings WHERE task_id=? ORDER BY ordinal
                """, arguments: [id])
        let findings = try rows.enumerated().map { index, item in
            guard let kind = AgentFinding.Kind(rawValue: try item.decode(forColumn: "kind")),
                try item.decode(Int.self, forColumn: "ordinal") == index
            else { throw AgentFailure.invalidCheckpoint }
            return try AgentFinding(
                eventID: item.decode(forColumn: "event_id"), kind: kind,
                transactionID: item.decode(forColumn: "transaction_id"))
        }
        guard findings.count <= total, state != .succeeded || total == findings.count else {
            throw AgentFailure.invalidCheckpoint
        }
        return AgentJob(id: id, revision: revision, state: state, total: total, findings: findings)
    }

    /// A new process can reclaim a lease immediately. Within a process a live claim
    /// is exclusive. Changes to evidence invalidate completed and partial results.
    func claim(key: String, fingerprint: String, total: Int, restart: Bool = false, now: Date = Date()) async throws
        -> AgentJob
    {
        let time = Int64(now.timeIntervalSince1970)
        return try await queue.write { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT * FROM agent_tasks WHERE binding=? AND event_key=?
                    """, arguments: [binding, key])
            if let row {
                let job = try Self.readJob(db, row: row)
                let current = try row.decode(String.self, forColumn: "fingerprint") == fingerprint && job.total == total
                if !restart && (job.state == .cancelled || (current && [.succeeded, .failed].contains(job.state))) {
                    return job
                }
                if !restart && current && job.state == .running,
                    try row.decode(String.self, forColumn: "owner") == process,
                    try row.decode(Int64.self, forColumn: "lease_until") > time
                {
                    throw AgentFailure.busy
                }
                if restart || !current {
                    try db.execute(sql: "DELETE FROM agent_findings WHERE task_id=?", arguments: [job.id])
                }
                try db.execute(
                    sql: """
                        UPDATE agent_tasks SET fingerprint=?,state='running',total=?,revision=revision+1,
                            owner=?,lease_until=?,updated_at=? WHERE id=?
                        """, arguments: [fingerprint, total, process, time + 60, time, job.id])
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO agent_tasks(id,binding,event_key,fingerprint,state,total,revision,owner,lease_until,updated_at)
                        VALUES (?,?,?,?,'running',?,1,?,?,?)
                        """, arguments: [UUID().uuidString, binding, key, fingerprint, total, process, time + 60, time])
            }
            guard
                let active = try Row.fetchOne(
                    db, sql: "SELECT * FROM agent_tasks WHERE binding=? AND event_key=?",
                    arguments: [binding, key])
            else { throw AgentFailure.invalidCheckpoint }
            let job = try Self.readJob(db, row: active)
            try Self.log(db, job, .running, time)
            return job
        }
    }

    /// Save a page and its lifecycle transition in one transaction. A late response
    /// from a previous claim cannot append to a resumed or cancelled task.
    func checkpoint(_ job: AgentJob, page: [AgentFinding], state: AgentJob.State, now: Date = Date()) async throws {
        let time = Int64(now.timeIntervalSince1970)
        guard job.state == .running, job.completed + page.count <= job.total,
            state != .succeeded || job.completed + page.count == job.total
        else { throw AgentFailure.invalidCheckpoint }
        try await queue.write { db in
            try db.execute(
                sql: """
                    UPDATE agent_tasks SET state=?,owner=?,lease_until=?,updated_at=?
                    WHERE id=? AND binding=? AND revision=? AND owner=? AND state='running' AND lease_until>?
                      AND (SELECT count(*) FROM agent_findings WHERE task_id=?)=?
                    """,
                arguments: [
                    state.rawValue, state == .running ? process : nil, state == .running ? time + 60 : nil,
                    time, job.id, binding, job.revision, process, time, job.id, job.completed,
                ])
            guard db.changesCount == 1 else { throw AgentFailure.stale }
            for (offset, finding) in page.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO agent_findings(task_id,ordinal,event_id,kind,transaction_id) VALUES(?,?,?,?,?)
                        """,
                    arguments: [
                        job.id, job.completed + offset, finding.eventID, finding.kind.rawValue, finding.transactionID,
                    ])
            }
            if state != .running { try Self.log(db, job, state, time) }
        }
    }

    private static func log(_ db: Database, _ job: AgentJob, _ state: AgentJob.State, _ time: Int64) throws {
        try db.execute(
            sql: """
                INSERT INTO agent_events(task_id,revision,state,created_at) VALUES(?,?,?,?)
                """, arguments: [job.id, job.revision, state.rawValue, time])
    }
}

/// Enough to look up a result after interruption. A step contains neither writable
/// instruction data nor a confirmation capability.
struct AgentStepGroup: Sendable, Equatable {
    let binding: UUID
    let taskID: UUID
    let id: UUID
    let requests: [UUID]
    let digest: Data
    let isUndo: Bool
}

extension AgentTaskStore {
    func stage(_ group: AgentStepGroup) async throws {
        guard binding == group.binding.uuidString, (1...20).contains(group.requests.count) else {
            throw AgentFailure.stale
        }
        try await queue.write { db in
            for (index, request) in group.requests.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO agent_steps(request_id,binding,task_id,group_id,digest,ordinal,item_count,is_undo)
                        VALUES(?,?,?,?,?,?,?,?)
                        """,
                    arguments: [
                        request.uuidString, binding, group.taskID.uuidString, group.id.uuidString, group.digest,
                        index, group.requests.count, group.isUndo,
                    ])
            }
        }
    }

    func pendingSteps() async throws -> [AgentStepGroup] {
        try await queue.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT * FROM agent_steps WHERE binding=? ORDER BY group_id,ordinal", arguments: [binding])
            let grouped = try Dictionary(grouping: rows) { try $0.decode(String.self, forColumn: "group_id") }
            return try grouped.map { id, steps in
                guard let first = steps.first, let groupID = UUID(uuidString: id),
                    let identity = UUID(uuidString: binding),
                    let task = try UUID(uuidString: first.decode(forColumn: "task_id")),
                    (1...20).contains(steps.count)
                else { throw AgentFailure.invalidCheckpoint }
                let digest: Data = try first.decode(forColumn: "digest")
                let undo: Bool = try first.decode(forColumn: "is_undo")
                let requests = try steps.enumerated().map { index, row in
                    guard try row.decode(Int.self, forColumn: "ordinal") == index,
                        try row.decode(Int.self, forColumn: "item_count") == steps.count,
                        try row.decode(Data.self, forColumn: "digest") == digest, digest.count == 32,
                        try row.decode(Bool.self, forColumn: "is_undo") == undo,
                        try row.decode(String.self, forColumn: "task_id") == task.uuidString,
                        let uuid = try UUID(uuidString: row.decode(forColumn: "request_id"))
                    else { throw AgentFailure.invalidCheckpoint }
                    return uuid
                }
                return AgentStepGroup(
                    binding: identity, taskID: task, id: groupID, requests: requests, digest: digest, isUndo: undo)
            }
        }
    }

    func finish(_ group: AgentStepGroup) async throws {
        guard binding == group.binding.uuidString else { throw AgentFailure.stale }
        try await queue.write { db in
            try db.execute(
                sql: "DELETE FROM agent_steps WHERE binding=? AND group_id=? AND digest=?",
                arguments: [binding, group.id.uuidString, group.digest])
        }
    }
}
