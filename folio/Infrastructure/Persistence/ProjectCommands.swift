import Foundation
import GRDB

extension LedgerStore {
    static func projects(_ db: Database) throws -> [LedgerProject] {
        try Row.fetchAll(
            db, sql: "SELECT id,name FROM projects WHERE archived_at IS NULL ORDER BY name COLLATE NOCASE,id"
        ).map { LedgerProject(id: $0["id"], name: $0["name"]) }
    }

    @discardableResult
    func addProject(name: String, requestID: UUID = UUID()) async throws -> String {
        try await addProject(name: name, assigningTo: nil, requestID: requestID)
    }

    /// A failed assignment from the detail screen must not leave an unused project behind.
    @discardableResult
    func addProject(name: String, assigningTo entryID: String?, requestID: UUID = UUID()) async throws -> String {
        let name = LedgerProject.normalizedName(name)
        let command = try LedgerCommand(requestID, date: Date())
        return try await queue.write { db in
            guard try command.beginPlanChange(db, field: "addProject", values: [name, entryID], action: "edit")
            else { return command.id }
            guard !name.isEmpty, !name.contains("\0") else { throw LedgerProjectError.invalidName }
            let duplicate = try Self.projects(db).contains {
                let existing = LedgerProject.normalizedName($0.name)
                return existing.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            }
            guard !duplicate else { throw LedgerProjectError.duplicateName }
            try db.execute(sql: "INSERT INTO projects(id,name) VALUES (?,?)", arguments: [command.id, name])
            if let entryID {
                try command.assignProject(db, entryID: entryID, projectID: command.id)
            }
            return command.id
        }
    }

    func assignProject(entryID: String, projectID: String?, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            guard try command.beginPlanChange(db, field: "assignProject", values: [entryID, projectID], action: "edit")
            else { return }
            if let projectID {
                guard
                    try String.fetchOne(
                        db, sql: "SELECT id FROM projects WHERE id=? AND archived_at IS NULL", arguments: [projectID]
                    ) != nil
                else { throw LedgerProjectError.unavailable }
            }
            try command.assignProject(db, entryID: entryID, projectID: projectID)
        }
    }
}

extension LedgerCommand {
    fileprivate func assignProject(_ db: Database, entryID: String, projectID: String?) throws {
        guard let entry = try ManualJournal.entries(db, id: entryID).first,
            entry.kind == .expense, !entry.isReversed, entry.splitID == nil, let detail = entry.classification
        else { throw LedgerProjectError.invalidExpense }
        guard detail.projectID != projectID else { return }
        try setProject(db, line: detail.postingID, from: detail, to: projectID)
    }

    /// Category ownership and the manual lock are independent of the project.
    func setProject(_ db: Database, line: String, from old: LedgerClassification?, to new: String?) throws {
        if let new {
            try db.execute(
                sql: """
                    INSERT INTO posting_details(posting_id,project_id,operation_id) VALUES (?,?,?)
                    ON CONFLICT(posting_id) DO UPDATE SET project_id=excluded.project_id
                    """, arguments: [line, new, id])
        } else if try old?.createdForProject(db) == true {
            try db.execute(sql: "DELETE FROM posting_details WHERE posting_id=?", arguments: [line])
        } else {
            try db.execute(sql: "UPDATE posting_details SET project_id=NULL WHERE posting_id=?", arguments: [line])
        }
        guard db.changesCount == 1 else { throw LedgerError.inconsistentData }
        try log(db, entity: "posting_details", key: line, field: "project_id", old: old?.projectID, new: new)
    }
}

extension LedgerClassification {
    // A project-only annotation must disappear when its project is removed, including during category undo.
    fileprivate func createdForProject(_ db: Database) throws -> Bool {
        guard categoryID == nil, !locked, let operationID else { return false }
        return try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(SELECT 1 FROM change_log l JOIN operations o ON o.id=l.operation_id
                    WHERE l.operation_id=? AND l.entity='posting_details' AND l.entity_id=? AND l.field='project_id'
                      AND l.new_value IS NOT NULL AND o.actor='user' AND o.action IN ('edit','record'))
                """, arguments: [operationID, postingID]) == true
    }

    func preservingProject(_ db: Database, current: LedgerClassification, after operation: String) throws
        -> LedgerClassification
    {
        guard projectID != current.projectID else { return self }
        guard
            let edit = try Row.fetchOne(
                db,
                sql: """
                    SELECT l.operation_id,l.new_value FROM change_log l JOIN operations o ON o.id=l.operation_id
                    WHERE l.entity='posting_details' AND l.entity_id=? AND l.field='project_id'
                      AND o.actor='user' AND o.action='edit' AND o.rowid>(SELECT rowid FROM operations WHERE id=?)
                    ORDER BY o.rowid DESC LIMIT 1
                    """, arguments: [postingID, operation]),
            (edit["new_value"] as String?) == current.projectID
        else { throw AgentFailure.stale }
        if current.projectID == nil, try createdForProject(db) {
            return LedgerClassification(
                postingID: postingID, categoryID: nil, operationID: nil, projectID: nil, locked: false, exists: false)
        }
        return LedgerClassification(
            postingID: postingID, categoryID: categoryID, operationID: operationID ?? edit["operation_id"],
            projectID: current.projectID, locked: locked, exists: true)
    }
}
