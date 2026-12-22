import Foundation
import GRDB

/// Lives only inside the migration write transaction. Resolve each label once
/// so a large export does not issue one category lookup per transaction.
final class LegacyClassification {
    private struct Category: Hashable {
        let kind: EntryKind
        let name: String
        let parent: String?
    }

    private let db: Database
    private var categories: [Category: String] = [:]
    private var projects: [String: String] = [:]
    private var tags: [String: String] = [:]

    init(db: Database) throws {
        self.db = db
        for row in try Row.fetchAll(db, sql: "SELECT id,kind,name,parent_id FROM categories WHERE archived_at IS NULL")
        {
            guard let kind = EntryKind(rawValue: row["kind"]) else { throw LedgerError.inconsistentData }
            let key = Category(kind: kind, name: row["name"], parent: row["parent_id"])
            categories[key] = row["id"]
        }
        for project in try LedgerStore.projects(db) {
            projects[LegacyCategoryMap.normalized(project.name)] = project.id
        }
        // An archived tag still owns its name. Preserve that historical
        // identity without changing the user's archive settings.
        for row in try Row.fetchAll(db, sql: "SELECT id,name FROM tags") {
            tags[row["name"]] = row["id"]
        }
    }

    func categoryID(path: String?, kind: EntryKind) throws -> String? {
        guard let path = cleaned(path) else { return nil }
        let parts = path.components(separatedBy: " / ")
        guard kind == .income || kind == .expense, parts.count <= 2, !path.contains("\0") else {
            throw ImportError.invalidChoice
        }
        var parent: String?
        for component in parts {
            guard let name = cleaned(component) else { throw ImportError.invalidChoice }
            let key = Category(kind: kind, name: name, parent: parent)
            if let existing = categories[key] {
                parent = existing
            } else {
                let id = UUID().uuidString
                try db.execute(
                    sql: "INSERT INTO categories(id,name,kind,parent_id) VALUES (?,?,?,?)",
                    arguments: [id, name, kind.rawValue, parent])
                categories[key] = id
                parent = id
            }
        }
        return parent
    }

    func projectID(name: String?) throws -> String? {
        guard let name = cleaned(name) else { return nil }
        guard !name.contains("\0") else { throw LedgerProjectError.invalidName }
        let key = LegacyCategoryMap.normalized(name)
        if let id = projects[key] { return id }
        let id = UUID().uuidString
        try db.execute(
            sql: "INSERT INTO projects(id,name) VALUES (?,?)", arguments: [id, LedgerProject.normalizedName(name)])
        projects[key] = id
        return id
    }

    func attach(tags labels: [String], to transactionID: String, kind: EntryKind) throws {
        guard !labels.isEmpty, kind == .income || kind == .expense else { return }
        guard
            let posting = try String.fetchOne(
                db,
                sql: """
                    SELECT p.id FROM postings p JOIN accounts a ON a.id=p.account_id
                    WHERE p.transaction_id=? AND a.kind=?
                    """, arguments: [transactionID, kind.rawValue])
        else { throw LedgerError.inconsistentData }
        for name in Set(labels.compactMap { cleaned($0) }) {
            guard !name.contains("\0") else { throw ImportError.invalidChoice }
            let id = tags[name] ?? UUID().uuidString
            if tags[name] == nil {
                try db.execute(sql: "INSERT INTO tags(id,name) VALUES (?,?)", arguments: [id, name])
                tags[name] = id
            }
            try db.execute(
                sql: "INSERT INTO posting_tags(posting_id,tag_id) VALUES (?,?) ON CONFLICT DO NOTHING",
                arguments: [posting, id])
        }
    }
}
