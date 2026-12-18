import Foundation
import Testing
import UIKit

@testable import folio

struct ShareFolderTests {
    @MainActor
    @Test func aSharePublishesOnceAndOnlyCompletedItemsAreRemoved() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try ShareFolder(root: root)
        let csv = Data("日期,金额\n2026-10-12,23.50".utf8)
        let photo = UIGraphicsImageRenderer(size: .init(width: 12, height: 16)).pngData { context in
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
        }
        let writer = try ShareWriter(root: root)
        try writer.append(data: photo, suggestedName: nil, type: .image)
        try writer.append(data: csv, suggestedName: "../private.csv", type: nil)
        try writer.append(data: photo, suggestedName: nil, type: .image)
        #expect(try folder.files().isEmpty)
        try writer.publish()
        let retry = try ShareWriter(root: root)
        try retry.append(data: csv, suggestedName: nil, type: .commaSeparatedText)
        try retry.publish()
        let entries = try folder.files()
        #expect(entries.map(\.kind) == [.image, .csv])
        let first = try #require(entries.first)
        let last = try #require(entries.last)
        #expect(try folder.data(for: first) == photo)
        #expect(first.digest == StatementValues.hash(photo))
        #expect(first.batch == last.batch)
        try folder.remove([first])
        #expect(try folder.data(for: last) == csv)
        #expect(try folder.files() == [last])
        try Data(repeating: 1, count: csv.count).write(
            to: root.appending(path: last.batch.uuidString).appending(path: last.name))
        #expect(throws: ShareFailure.changed) { try folder.data(for: last) }
        try folder.remove([last])
        #expect(try folder.files().isEmpty)
    }

    @Test func cancellationAndInvalidAttachmentsLeaveNothingVisible() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try ShareWriter(root: root)
        try writer.append(data: Data("a\tb".utf8), suggestedName: "items.TSV", type: nil)
        #expect(throws: ShareFailure.unsupported) {
            try writer.append(data: Data("not an image".utf8), suggestedName: "bill.png", type: .png)
        }
        writer.cancel()
        #expect(throws: ShareFailure.self) { try writer.publish() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
