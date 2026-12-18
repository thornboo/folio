import Foundation
import Testing

@testable import folio

/// No URLSession. The fixture deliberately completes a blocked request even after cancellation.
private actor ReceiptRecorder: ModelTransport {
    enum Response: Sendable {
        case success, invalid
        case fail(RemoteModelError)
        case delayed
    }
    let replies: [Response]
    let wire: ModelWire
    private(set) var requests: [URLRequest] = []
    private var resume: CheckedContinuation<Void, Never>?

    init(_ replies: [Response] = [.success], wire: ModelWire = .chat) {
        self.replies = replies
        self.wire = wire
    }

    func send(_ request: URLRequest) async throws -> Data {
        let index = requests.count
        requests.append(request)
        guard replies.indices.contains(index) else {
            Issue.record("Unexpected additional request")
            throw RemoteModelError.offline
        }
        let answer: String
        switch replies[index] {
        case .fail(let error): throw error
        case .invalid: answer = #"{"tool":"charge","amount_fen":2350}"#
        case .success, .delayed:
            if case .delayed = replies[index] { await withCheckedContinuation { resume = $0 } }
            answer = """
                {"event":"expense","status":"success","amount_fen":2350,"currency":"CNY","platform":"alipay",
                 "merchant":"蓝湾咖啡","method":"工资卡","date":"2026-01-16","time":"09:42:15","category":"餐饮"}
                """
        }
        return try ModelWireFixture.reply(answer, wire: wire, usage: ModelUsage(input: 120, output: 48))
    }

    func started() async throws {
        for _ in 0..<300 {
            if resume != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RemoteModelError.timeout
    }

    func release() {
        resume?.resume()
        resume = nil
    }
}

@MainActor
struct ReceiptModelTests {
    private func image(_ index: UInt8, inspected: Bool = true) -> ReceiptImage {
        ReceiptImage(
            id: UUID(), jpeg: Data([0xff, 0xd8, index, 0xff, 0xd9]), fingerprint: "fingerprint-\(index)",
            text: ["local-ocr-\(index)", "00123456789"], redactions: 1, inspected: inspected)
    }

    private func ready(_ fixture: ModelFixture, _ recorder: ReceiptRecorder, images: Bool? = true) async throws
        -> LedgerSession
    {
        _ = try await fixture.add(key: "dummy-credential", wire: recorder.wire)
        let ledger = LedgerSession(file: fixture.file, modelTransport: recorder)
        await ledger.load()
        let models = ledger.models
        try await models.reload()
        let binding = try #require(ledger.modelBinding)
        let profile = try #require(models.settings?.profiles.first)
        try await models.edit(
            .permission(
                .init(
                    profileID: profile.id, binding: binding, fields: .allowed,
                    allowsFinancialTopics: true, allowsQuestionTopics: true, allowsReceiptImages: images)))
        return ledger
    }

    @Test func priorPermissionsNeverEnableUploadsOrAllowAnUnscannedImage() async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder()
        let ledger = try await ready(fixture, recorder, images: nil)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let old = try await fixture.vault.preferences()
        var grant = try #require(old.permission)
        #expect(grant.allowsReceiptImages == nil)
        #expect(throws: RemoteModelError.privacy) { try session.prepareReceipts(in: ledger, images: [image(1)]) }
        grant.allowsReceiptImages = true
        try await session.edit(.permission(grant))
        let same = image(1)
        let tooMany = (0...ReceiptPreview.maximumCount).map { image(UInt8($0)) }
        for images: [ReceiptImage] in [[], [image(2, inspected: false)], [same, same], tooMany] {
            #expect(throws: RemoteModelError.privacy) { try session.prepareReceipts(in: ledger, images: images) }
        }
        #expect(await recorder.requests.isEmpty)
        #expect(!ModelCodec.validReceiptJPEG(Data("https://untrusted.invalid".utf8)))
        #expect(!ModelCodec.validReceiptJPEG(Data(repeating: 0, count: ReceiptImageProcessor.maximumJPEGBytes + 1)))
        #expect(session.settings?.month.attempts == 0)
    }

    @Test(arguments: ModelWire.allCases)
    func eachWireSendsJustTheApprovedJPEGAndReceivesASingleReading(_ wire: ModelWire) async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder(wire: wire)
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let photo = image(7)
        let preview = try ledger.models.prepareReceipts(in: ledger, images: [photo])
        let results = try await ledger.models.sendReceipts(preview.id, in: ledger) { _ in }
        let reading = try #require(results.first).get()
        #expect(results.count == 1 && reading.amountFen == 2350)
        let requests = await recorder.requests
        let request = try #require(requests.first)
        #expect(requests.count == 1 && request.url == preview.profile.endpoint.url)
        let data = try #require(request.httpBody)
        let body = String(decoding: data, as: UTF8.self)
        for local in photo.text + [
            photo.fingerprint, photo.id.uuidString, "dummy-credential", preview.binding.uuidString,
        ] {
            #expect(!body.contains(local))
        }
        #expect(ledger.models.settings?.month.attempts == 1)
    }

    @Test func unsupportedEndpointsCannotReceiveTheGrantOrEncodeAnImage() async throws {
        let fixture = try ModelFixture()
        for (wire, model) in [(ModelWire.chat, "deepseek-v4-pro"), (.messages, "m"), (.responses, "m"), (.gemini, "m")]
        {
            let saved = try await fixture.add("https://api.deepseek.com", model: model, wire: wire)
            let profile = try #require(saved.profiles.last)
            #expect(!profile.endpoint.supportsReceiptImages)
            let permission = ModelPermission(
                profileID: profile.id, binding: UUID(), fields: .counts, allowsReceiptImages: true)
            await #expect(throws: RemoteModelError.privacy) {
                try await fixture.vault.change(.permission(permission), version: saved.version)
            }
            #expect(throws: RemoteModelError.privacy) {
                try ModelCodec.receipt(endpoint: profile.endpoint, key: "dummy", jpeg: image(1).jpeg)
            }
        }
        let flash = try ModelEndpoint(wire: .chat, baseURL: "https://api.deepseek.com", model: "deepseek-flash")
        let post = try ModelCodec.receipt(endpoint: flash, key: "dummy", jpeg: image(1).jpeg)
        let content = try #require(post.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: content) as? [String: Any])
        #expect((body["thinking"] as? [String: String])?["type"] == "disabled")
        #expect((body["response_format"] as? [String: String])?["type"] == "json_object")
    }

    @Test func sendsOnlyTheApprovedBytesOnceInOrderAndCountsEachAttempt() async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder([.success, .invalid, .success])
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let images = [image(1), image(2), image(3)]
        let previous = try session.prepareReceipts(in: ledger, images: [image(4)])
        let item = try session.prepareReceipts(in: ledger, images: images)
        session.discard(previous.id)
        await #expect(throws: RemoteModelError.changed) {
            try await session.sendReceipts(previous.id, in: ledger) { _ in }
        }
        await #expect(throws: RemoteModelError.changed) { try await session.send(item.id, in: ledger) }
        #expect(session.preview == nil && session.result == nil)
        #expect(await recorder.requests.isEmpty)
        var progress = [Int]()
        let readings = try await session.sendReceipts(item.id, in: ledger) { progress.append($0) }
        #expect(progress == [1, 2, 3])
        try #require(readings.count == 3)
        _ = try readings[0].get()
        #expect(throws: RemoteModelError.invalidReply) { try readings[1].get() }
        _ = try readings[2].get()
        #expect(session.owns(item.id, in: ledger))
        await #expect(throws: RemoteModelError.changed) {
            try await session.sendReceipts(item.id, in: ledger) { _ in }
        }
        let captured = await recorder.requests
        try #require(captured.count == images.count)
        for (request, image) in zip(captured, images) {
            #expect(request.url == item.profile.endpoint.url)
            let body = try #require(request.httpBody)
            let string = String(decoding: body, as: UTF8.self)
            for local in image.text + [
                image.fingerprint, image.id.uuidString, "dummy-credential", item.binding.uuidString,
            ] {
                #expect(!string.contains(local))
            }
            let data = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(data["messages"] as? [[String: Any]])
            #expect(messages.count == 2)
            #expect(messages.first?["content"] as? String == ReceiptReading.instruction)
            let parts = try #require(messages.last?["content"] as? [[String: Any]])
            #expect(parts.count == 2)
            #expect(parts.first?["text"] as? String == ReceiptReading.prompt)
            let url = try #require(parts.last?["image_url"] as? [String: String])
            #expect(url == ["url": "data:image/jpeg;base64," + image.jpeg.base64EncodedString()])
        }
        let saved = try await fixture.vault.preferences()
        #expect(saved.month.attempts == 3 && saved.month.measured == 3)
        #expect(saved.month.input == 360 && saved.month.output == 144)
        session.discard(item.id)
        #expect(!session.owns(item.id, in: ledger))
    }

    @Test func theWholeSelectionMustFitInTheRemainingBudget() async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder()
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        try await session.edit(.limit(1))
        #expect(throws: RemoteModelError.limit) {
            try session.prepareReceipts(in: ledger, images: [image(1), image(2)])
        }
        let batch = try session.prepareReceipts(in: ledger, images: [image(2)])
        let readings = try await session.sendReceipts(batch.id, in: ledger) { _ in }
        try #require(readings.count == 1)
        _ = try readings[0].get()
        #expect(throws: RemoteModelError.limit) { try session.prepareReceipts(in: ledger, images: [image(3)]) }
        #expect(await recorder.requests.count == 1)
    }

    @Test(arguments: [RemoteModelError.credentials, .quota, .offline, .timeout, .redirect, .rejectedRequest])
    func stopOnTransportFailureWithoutRetryOrLosingEarlierResults(_ error: RemoteModelError) async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder([.success, .fail(error)])
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let batch = try session.prepareReceipts(in: ledger, images: [image(1), image(2), image(3)])
        var progress = [Int]()
        let rows = try await session.sendReceipts(batch.id, in: ledger) { progress.append($0) }
        try #require(rows.count == 3)
        _ = try rows[0].get()
        #expect(throws: error) { try rows[1].get() }
        #expect(throws: RemoteModelError.cancelled) { try rows[2].get() }
        #expect(progress == [1, 2])
        #expect(await recorder.requests.count == 2)
        #expect(session.settings?.month.attempts == 2 && session.settings?.month.unknown == 1)
    }

    @Test func staleLocalPermissionsCannotSendAfterAnotherWindowRevokesAccess() async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder()
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let batch = try session.prepareReceipts(in: ledger, images: [image(1)])
        _ = try await fixture.vault.change(.permission(nil), version: batch.version)
        await #expect(throws: RemoteModelError.changed) {
            try await session.sendReceipts(batch.id, in: ledger) { _ in }
        }
        #expect(!session.owns(batch.id, in: ledger))
        #expect(await recorder.requests.isEmpty)
        let stored = try await fixture.vault.preferences()
        #expect(stored.month.attempts == 0)
    }

    @Test func closingThePreviewAfterProgressDoesNotStartASecondRequest() async throws {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder()
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let batch = try session.prepareReceipts(in: ledger, images: [image(1), image(2)])
        await #expect(throws: RemoteModelError.changed) {
            try await session.sendReceipts(batch.id, in: ledger) { completed in
                if completed == 1 { session.discard(batch.id) }
            }
        }
        #expect(await recorder.requests.count == 1)
        let stored = try await fixture.vault.preferences()
        #expect(stored.month.attempts == 1 && stored.month.measured == 1)
    }

    enum Invalidate: CaseIterable { case hide, cancel, lock, refresh, revoke, discard }

    @Test(arguments: Invalidate.allCases)
    func cancellationOrRevocationDiscardsALateResponseAndStopsTheRemainingUploads(_ invalidation: Invalidate)
        async throws
    {
        let fixture = try ModelFixture()
        let recorder = ReceiptRecorder([.delayed])
        let ledger = try await ready(fixture, recorder)
        defer { fixture.finish(ledger) }
        let session = ledger.models
        let batch = try session.prepareReceipts(in: ledger, images: [image(1), image(2)])
        let request = Task { try await session.sendReceipts(batch.id, in: ledger) { _ in } }
        try await recorder.started()
        #expect(session.busy)
        #expect(throws: RemoteModelError.busy) { try session.prepareCheck(batch.profile.id, example: false) }
        await #expect(throws: RemoteModelError.changed) {
            try await session.sendReceipts(batch.id, in: ledger) { _ in }
        }
        do {
            switch invalidation {
            case .hide: ledger.preferences.set(true, forKey: "maskAmounts")
            case .cancel: request.cancel()
            case .lock: await ledger.lock().value
            case .refresh: await ledger.load()
            case .revoke: try await session.edit(.permission(nil))
            case .discard: session.discard(batch.id)
            }
        } catch {
            await recorder.release()
            throw error
        }
        await recorder.release()
        if case .success = await request.result { Issue.record("Late receipt data survived invalidation") }
        #expect(!session.owns(batch.id, in: ledger))
        #expect(!session.busy)
        #expect(await recorder.requests.count == 1)
        let stored = try await fixture.vault.preferences()
        #expect(stored.month.attempts == 1)
    }
}
