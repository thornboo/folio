import Foundation
import Testing

@testable import folio

/// This transport never creates a URLSession. The four replies are wire envelopes,
/// so the probe still exercises the production encoder, decoder and usage meter.
private struct OfflineProbe: ModelTransport {
    let endpoint: ModelEndpoint
    let key: String

    func send(_ request: URLRequest) async throws -> Data {
        #expect(request.url == endpoint.url)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains(ModelPrompt.probe.query.payload))
        #expect(!body.contains(key))
        let answer = #"{"picks":["ready"]}"#
        let reply: [String: Any]
        switch endpoint.wire {
        case .chat:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
            reply = [
                "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": answer]]],
                "usage": ["prompt_tokens": 20, "completion_tokens": 8],
            ]
        case .responses:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
            reply = [
                "status": "completed",
                "output": [["type": "message", "content": [["type": "output_text", "text": answer]]]],
                "usage": ["input_tokens": 20, "output_tokens": 8],
            ]
        case .messages:
            #expect(request.value(forHTTPHeaderField: "x-api-key") == key)
            reply = [
                "stop_reason": "end_turn", "content": [["type": "text", "text": answer]],
                "usage": ["input_tokens": 20, "output_tokens": 8],
            ]
        case .gemini:
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == key)
            reply = [
                "candidates": [["finishReason": "STOP", "content": ["parts": [["text": answer]]]]],
                "usageMetadata": ["promptTokenCount": 20, "candidatesTokenCount": 8],
            ]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

@MainActor
struct ModelIntegrationTests {
    @Test(arguments: ModelWire.allCases)
    func connectionCheckReopensTheKeychainAndPersistsMeasuredUsage(_ wire: ModelWire) async throws {
        let fixture = try ModelFixture()
        let endpoint = try ModelEndpoint(wire: wire, baseURL: "https://probe.invalid", model: "fixture-model")
        let key = "fixture-only-" + wire.rawValue
        let initial = try await fixture.vault.preferences()
        let saved = try await fixture.vault.change(
            .save(id: nil, endpoint: endpoint, key: key), version: initial.version)
        let profile = try #require(saved.profiles.first)
        let ledger = LedgerSession(file: fixture.file, modelTransport: OfflineProbe(endpoint: endpoint, key: key))
        defer { fixture.finish(ledger) }
        await ledger.load()
        let session = ledger.models
        try await session.reload()
        try session.prepareCheck(profile.id, example: false)
        let preview = try #require(session.preview)
        #expect(preview.prompt.fields.isEmpty)
        try await session.send(preview.id, in: ledger)
        let result = try #require(session.result)
        #expect(result.choices.isEmpty)
        #expect(result.usage == ModelUsage(input: 20, output: 8))
        let reopened = try await fixture.vault.preferences()
        #expect(reopened.permission == nil)
        #expect(reopened.month.attempts == 1 && reopened.month.measured == 1)
        #expect(reopened.month.input == 20 && reopened.month.output == 8)
    }
}
