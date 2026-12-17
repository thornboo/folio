import Foundation
import Testing

@testable import folio

struct ModelEndpointTests {
    @Test func rootVersionPrefixAndFullPathsRoundTripWithoutMovingTheDestination() throws {
        let cases: [(ModelWire, String, String)] = [
            (.chat, " https://api.deepseek.com/ ", "https://api.deepseek.com/chat/completions"),
            (.chat, "https://api.deepseek.com/v1/", "https://api.deepseek.com/v1/chat/completions"),
            (.chat, "https://api.openai.com", "https://api.openai.com/v1/chat/completions"),
            (.chat, "https://AI.example:8443/router/v1", "https://ai.example:8443/router/v1/chat/completions"),
            (.chat, "https://ai.example/chat/completions/", "https://ai.example/chat/completions"),
            (.responses, "https://api.openai.com/v1/responses", "https://api.openai.com/v1/responses"),
            (.messages, "https://api.anthropic.com", "https://api.anthropic.com/v1/messages"),
            (.messages, "https://api.deepseek.com/anthropic", "https://api.deepseek.com/anthropic/v1/messages"),
            (.messages, "https://gateway.example/prefix/v1/", "https://gateway.example/prefix/v1/messages"),
            (.gemini, "https://ai.example", "https://ai.example/v1beta/models/test:generateContent"),
            (
                .gemini, "https://ai.example/v1/models/test:generateContent",
                "https://ai.example/v1/models/test:generateContent"
            ),
        ]
        for (wire, base, expected) in cases {
            let endpoint = try ModelEndpoint(
                wire: wire, baseURL: base, model: wire == .gemini ? "models/test" : "vendor/model:tiny")
            #expect(endpoint.url.absoluteString == expected)
            #expect(try ModelEndpoint(wire: wire, baseURL: endpoint.baseURL, model: endpoint.model) == endpoint)
        }
    }

    @Test func ambiguousDestinationsAndCrossProtocolEndpointsFailClosed() {
        for base in [
            "", "http://host.test", "https://", "https://user:key@host.test", "https://@host.test/",
            "https://h.test/path?key=value", "https://h.test/?", "https://h.test/#", "https://h.test./",
            "https://h.test:0", "https://h.test:65536", "https://h.test:", "https://h.test/a//v1",
            "https://h.test/a/../v1", "https://h.test/%2Fother", "https://h.test/v1\n/abc",
            "https://h.test\\@bad.test", "https://h.test/v1/messages", "https://h.test/responses",
            "https://h.test/v1beta/models/a:generateContent", "https://foo..com", "https://a.test,foo",
        ] {
            #expect(throws: RemoteModelError.invalidAddress) {
                try ModelEndpoint(wire: .chat, baseURL: base, model: "test")
            }
        }
    }

    @Test func geminiDoesNotTreatTheModelAsAPathAndKeysCannotSplitHeaders() {
        for name in ["", " ", "a/../b", "a?key=1", "models/b/c", "a.b:c", "a%2F", "a b", "a\rb"] {
            #expect(throws: RemoteModelError.invalidModel) {
                try ModelEndpoint(wire: .gemini, baseURL: "https://ai.example", model: name)
            }
        }
        #expect(ModelEndpoint.validKey("dummy.secret_7-6+/="))
        for key in ["", " one", "x\ry", "x\ny", "x\0", String(repeating: "a", count: 4097)] {
            #expect(!ModelEndpoint.validKey(key))
        }
    }
}
