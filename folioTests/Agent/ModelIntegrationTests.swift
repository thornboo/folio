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
        let data = try #require(request.httpBody)
        let query = try ModelWireFixture.query(data, wire: endpoint.wire)
        #expect(query == ModelPrompt.probe.query)
        #expect(!String(decoding: data, as: UTF8.self).contains(key))
        switch endpoint.wire {
        case .chat, .responses:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
        case .messages:
            #expect(request.value(forHTTPHeaderField: "x-api-key") == key)
        case .gemini:
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == key)
        }
        return try ModelWireFixture.reply(
            #"{"picks":["ready"]}"#, wire: endpoint.wire, usage: ModelUsage(input: 20, output: 8))
    }
}

/// Read the actual fields a provider would see, independently of the production encoder.
enum ModelWireFixture {
    private typealias Object = [String: Any]

    static func query(_ data: Data, wire: ModelWire) throws -> ModelQuery {
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        let instruction: String?
        let payload: String?
        let limit: Int?
        switch wire {
        case .chat, .messages:
            let messages = try #require(body["messages"] as? [[String: String]])
            instruction = wire == .chat ? messages.first?["content"] : body["system"] as? String
            payload = messages.last?["content"]
            limit = (body["max_tokens"] ?? body["max_completion_tokens"]) as? Int
        case .responses:
            instruction = body["instructions"] as? String
            payload = body["input"] as? String
            limit = body["max_output_tokens"] as? Int
        case .gemini:
            let system = try #require(body["systemInstruction"] as? Object)
            let contents = try #require(body["contents"] as? [Object])
            instruction = (system["parts"] as? [[String: String]])?.first?["text"]
            payload = (contents.first?["parts"] as? [[String: String]])?.first?["text"]
            limit = (body["generationConfig"] as? Object)?["maxOutputTokens"] as? Int
        }
        return ModelQuery(
            instruction: try #require(instruction), payload: try #require(payload), maxOutputTokens: try #require(limit)
        )
    }

    static func reply(_ answer: String, wire: ModelWire, usage: ModelUsage) throws -> Data {
        let reply: Object
        switch wire {
        case .chat:
            reply = [
                "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": answer]]],
                "usage": ["prompt_tokens": usage.input, "completion_tokens": usage.output],
            ]
        case .responses:
            reply = [
                "status": "completed",
                "output": [["type": "message", "content": [["type": "output_text", "text": answer]]]],
                "usage": ["input_tokens": usage.input, "output_tokens": usage.output],
            ]
        case .messages:
            reply = [
                "stop_reason": "end_turn", "content": [["type": "text", "text": answer]],
                "usage": ["input_tokens": usage.input, "output_tokens": usage.output],
            ]
        case .gemini:
            reply = [
                "candidates": [["finishReason": "STOP", "content": ["parts": [["text": answer]]]]],
                "usageMetadata": ["promptTokenCount": usage.input, "candidatesTokenCount": usage.output],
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
