import Foundation
import GRDB

extension LedgerStore {
    /// Preferences and the delta to the emergency fund are one local operation.
    func savePlanning(_ settings: PlanningSettings, requestID: UUID = UUID()) async throws {
        let command = try LedgerCommand(requestID, date: Date())
        try await queue.write { db in
            let payday: String?
            let day: Int?
            switch settings.cadence {
            case .monthly(let value): (payday, day) = (nil, value)
            case .once(let value): (payday, day) = (value, nil)
            case .rolling: (payday, day) = (nil, nil)
            }
            let payload = [
                payday, day.map(String.init), String(settings.emergencyFen),
                settings.dailyFloorFen.map(String.init), settings.monthlyFloorFen.map(String.init),
                String(settings.reserveFutureCredit),
            ]
            guard try command.beginPlanChange(db, field: "preferences", values: payload) else { return }
            guard let window = PlanningWindow(today: command.day, cadence: settings.cadence), !window.expiredPayday
            else { throw PlanningError.invalidDate }
            guard settings.emergencyFen >= 0 else { throw PlanningError.invalidAmount }
            _ = try settings.remainingLivingCost(in: window, spentToday: 0)

            try db.execute(
                sql: """
                    INSERT INTO planning_preferences
                        (id, next_payday, payday_day, daily_floor_minor, monthly_floor_minor, reserve_future_credit)
                    VALUES (1,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET
                        next_payday=excluded.next_payday, payday_day=excluded.payday_day,
                        daily_floor_minor=excluded.daily_floor_minor, monthly_floor_minor=excluded.monthly_floor_minor,
                        reserve_future_credit=excluded.reserve_future_credit
                    """,
                arguments: [
                    payday, day, settings.dailyFloorFen, settings.monthlyFloorFen, settings.reserveFutureCredit,
                ])
            let delta = settings.emergencyFen - (try PlanningQueries.emergency(db))
            if delta != 0 {
                try db.execute(
                    sql: """
                        INSERT INTO reserve_events(id, operation_id, purpose, amount_minor)
                        VALUES (?,?,'emergency',?)
                        """, arguments: [command.id, command.id, delta])
            }
        }
    }
}

extension LedgerCommand {
    /// Compare the original input, even if a later edit has already changed the live row.
    func beginPlanChange(
        _ db: Database, field: String, values: [String?], action: String = "plan", undoOf: String? = nil
    ) throws -> Bool {
        let payload = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
        if try alreadyApplied(db) {
            let previous = try String.fetchOne(
                db,
                sql: """
                    SELECT new_value FROM change_log WHERE operation_id=? AND entity='planning' AND field=?
                    """, arguments: [id, field])
            guard previous == payload else { throw LedgerError.mismatchedRetry }
            return false
        }
        try start(db, action: action, undoOf: undoOf)
        try log(db, entity: "planning", key: id, field: field, new: payload)
        return true
    }
}

enum PlanningQueries {
    static func emergency(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT reserved_minor FROM v_reserves WHERE purpose='emergency'") ?? 0
    }

    static func settings(_ db: Database) throws -> PlanningSettings {
        let amount = try emergency(db)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM planning_preferences WHERE id=1") else {
            return PlanningSettings(emergencyFen: amount)
        }
        let cadence: PlanningCadence
        if let value: Int = row["payday_day"] {
            cadence = .monthly(value)
        } else if let value: String = row["next_payday"] {
            cadence = .once(value)
        } else {
            cadence = .rolling
        }
        return PlanningSettings(
            cadence: cadence, emergencyFen: amount, dailyFloorFen: row["daily_floor_minor"],
            reserveFutureCredit: row["reserve_future_credit"], monthlyFloorFen: row["monthly_floor_minor"])
    }
}
