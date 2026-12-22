import CryptoKit
import Foundation

/// Typed, length-prefixed fields keep nil distinct from "" and make IDs, names,
/// counters and ordered lists unambiguous even when text contains separators.
enum AgentDigest {
    private enum Field {
        case string(String?)
        case integer(Int64)
        case flag(Bool)
        case bytes(Data)
        case list([Field])

        var encoded: Data {
            let type: UInt8
            var body = Data()
            switch self {
            case .string(nil): type = 0
            case .string(let text?):
                type = 1
                body = Data(text.utf8)
            case .integer(let number):
                type = 2
                body = Self.binary(number.bigEndian)
            case .flag(let value):
                type = 3
                body = Data([value ? 1 : 0])
            case .bytes(let bytes):
                type = 4
                body = bytes
            case .list(let items):
                type = 5
                body = Self.binary(UInt32(items.count).bigEndian)
                for item in items { body.append(item.encoded) }
            }
            return Data([type]) + Self.binary(UInt32(body.count).bigEndian) + body
        }

        private static func binary<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value) { Data($0) }
        }
    }

    static func group(
        binding: UUID, task: UUID, group: UUID, revision: UUID, expiry: Int64, undo: Bool,
        requests: [UUID], changes: [AgentDifference]
    ) -> Data {
        let items = zip(requests, changes).map { request, item in
            let entry = item.entry
            let detail = entry.classification
            return Field.list([
                .string(request.uuidString), .string(item.kind.rawValue),
                .bytes(item.sourceSnapshot), .string(entry.accountName), .string(entry.category),
                .integer(entry.refundedFen), .string(entry.linkedBill?.id), .string(entry.linkedWish?.id),
                .string(entry.splitID), .string(entry.mergeID), .string(entry.recoveryID),
                .integer(entry.expenseFen), .integer(entry.recoverableRefundFen),
                .list(
                    entry.expenseParts.map { part in
                        .list([
                            .string(part.id), .string(part.closedBy), .integer(part.receivedFen),
                            .integer(part.refundedFen),
                        ])
                    }),
                .string(entry.statementID), .string(detail?.postingID), .string(detail?.categoryID),
                .string(detail?.operationID), .string(detail?.projectID), .flag(detail?.locked == true),
                .flag(detail?.exists == true), .string(item.category?.id), .string(item.category?.path),
                .flag(item.action.pickedCategory),
                .string(item.reversing?.id), .string(item.reversing?.refundID),
                .string(item.reversing?.oldCategoryID), .string(item.reversing?.priorPath),
                .integer(item.amountFen), .list(item.event.map { [source($0)] } ?? []),
            ])
        }
        return hash([
            .string("folio-confirm-2"), .string(binding.uuidString), .string(task.uuidString),
            .string(group.uuidString), .string(revision.uuidString), .string(undo ? "undo" : "apply"),
            .string("user"), .integer(expiry), .list(items),
        ])
    }

    static func evidence(_ entry: LedgerEntry, links: [ImportEvidence]) -> Data {
        hash([
            .string("folio-source-1"), .string(entry.id), .string(entry.draft.accountID),
            .string(entry.kind.rawValue), .string(entry.memo), .string(entry.channel),
            .integer(entry.amountFen), .string(entry.businessDay),
            .integer(Int64(entry.occurredAt.timeIntervalSince1970)),
            .list(links.sorted { $0.id < $1.id }.map(source)),
        ])
    }

    private static func source(_ event: ImportEvidence) -> Field {
        .list([
            .string(event.id), .string(event.batchID), .string(event.linkID), .string(event.transactionID),
            .string(event.accountID), .string(event.source.rawValue), .string(event.scope), .string(event.state),
            .string(event.line.kind.rawValue), .string(event.line.externalID), .integer(event.line.seconds),
            .integer(event.line.amountFen), .string(event.line.direction?.rawValue), .string(event.line.merchant),
            .string(event.line.method), .string(event.line.category), .string(event.reason?.rawValue),
            .string(event.conflictsWith), .flag(event.createdEntry), .flag(event.hasActiveEntry),
            .flag(event.undone), .flag(event.line.dateOnly),
        ])
    }

    private static func hash(_ fields: [Field]) -> Data {
        Data(SHA256.hash(data: Field.list(fields).encoded))
    }
}
