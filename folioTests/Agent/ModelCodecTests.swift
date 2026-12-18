import Foundation
import Testing

@testable import folio

struct ModelCodecTests {
    private let key = "fixture-only-do-not-send"
    private let query = ModelQuery(instruction: "仅返回 JSON", payload: #"{"count":2}"#, maxOutputTokens: 256)
    private typealias Object = [String: Any]

    private func body(_ request: URLRequest) throws -> Object {
        let data = try #require(request.httpBody)
        let result = try JSONSerialization.jsonObject(with: data)
        return try #require(result as? Object)
    }

    @Test(arguments: ModelWire.allCases)
    func receiptImagesUseInlineJPEGOnlyAndPreserveTheFixedPrompt(_ wire: ModelWire) throws {
        let endpoint = try ModelEndpoint(wire: wire, baseURL: "https://gateway.example/prefix", model: "example-model")
        let jpeg = Data([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9])
        let data = jpeg.base64EncodedString()
        let uri = "data:image/jpeg;base64," + data
        let post = try ModelCodec.receipt(endpoint: endpoint, key: key, jpeg: jpeg)
        let json = try body(post)
        #expect(json["tools"] == nil)
        let container =
            switch wire {
            case .chat, .messages: "messages"
            case .gemini: "contents"
            case .responses: "input"
            }
        let turns = try #require(json[container] as? [Object])
        #expect(turns.count == (wire == .chat ? 2 : 1))
        #expect(turns.last?["role"] as? String == "user")
        let parts = try #require(turns.last?[wire == .gemini ? "parts" : "content"] as? [Object])
        try #require(parts.count == 2)
        switch wire {
        case .chat:
            #expect(turns.first?["content"] as? String == ReceiptReading.instruction)
            #expect(parts[0] as? [String: String] == ["type": "text", "text": ReceiptReading.prompt])
            #expect(parts[1]["type"] as? String == "image_url")
            #expect(parts[1]["image_url"] as? [String: String] == ["url": uri])
        case .responses:
            #expect(json["instructions"] as? String == ReceiptReading.instruction)
            #expect(json["store"] as? Bool == false)
            #expect(parts[0] as? [String: String] == ["type": "input_text", "text": ReceiptReading.prompt])
            #expect(parts[1] as? [String: String] == ["type": "input_image", "image_url": uri])
        case .messages:
            #expect(json["system"] as? String == ReceiptReading.instruction)
            #expect(parts[0]["type"] as? String == "image")
            #expect(
                parts[0]["source"] as? [String: String] == ["type": "base64", "media_type": "image/jpeg", "data": data])
            #expect(parts[1] as? [String: String] == ["type": "text", "text": ReceiptReading.prompt])
        case .gemini:
            #expect(
                (json["systemInstruction"] as? Object)?["parts"] as? [[String: String]] == [
                    ["text": ReceiptReading.instruction]
                ])
            #expect(parts[0]["inlineData"] as? [String: String] == ["mimeType": "image/jpeg", "data": data])
            #expect(parts[1] as? [String: String] == ["text": ReceiptReading.prompt])
        }
    }

    @Test(arguments: ModelWire.allCases)
    func onlyTheProtocolCredentialHeaderReceivesTheKey(_ wire: ModelWire) throws {
        let endpoint = try ModelEndpoint(wire: wire, baseURL: "https://gateway.example/prefix", model: "example-model")
        let request = try ModelCodec.request(endpoint: endpoint, key: key, query: query)
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let anthropic = request.value(forHTTPHeaderField: "x-api-key")
        let gemini = request.value(forHTTPHeaderField: "x-goog-api-key")
        #expect(request.url == endpoint.url)
        #expect(request.url?.query == nil)
        #expect(request.httpMethod == "POST")
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(auth == (wire == .chat || wire == .responses ? "Bearer " + key : nil))
        #expect(anthropic == (wire == .messages ? key : nil))
        #expect(gemini == (wire == .gemini ? key : nil))
        let json = try body(request)
        #expect(!String(decoding: try #require(request.httpBody), as: UTF8.self).contains(key))
        #expect(json["model"] as? String == (wire == .gemini ? nil : endpoint.model))
        #expect(json["tools"] == nil)
        switch wire {
        case .chat:
            let messages = try #require(json["messages"] as? [[String: String]])
            #expect(
                messages == [
                    ["role": "system", "content": query.instruction],
                    ["role": "user", "content": query.payload],
                ])
            #expect(json["max_tokens"] as? Int == 256)
            #expect(json["response_format"] == nil)
        case .responses:
            #expect(json["store"] as? Bool == false)
            #expect(json["instructions"] as? String == query.instruction)
            #expect(json["input"] as? String == query.payload)
            #expect(json["max_output_tokens"] as? Int == 256)
            let text = try #require(json["text"] as? [String: [String: String]])
            #expect(text["format"]?["type"] == "json_object")
        case .messages:
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(json["system"] as? String == query.instruction)
            #expect(json["max_tokens"] as? Int == 256)
            #expect(json["messages"] as? [[String: String]] == [["role": "user", "content": query.payload]])
        case .gemini:
            #expect(endpoint.url.path.hasSuffix("/models/example-model:generateContent"))
            let system = try #require(json["systemInstruction"] as? Object)
            let contents = try #require(json["contents"] as? [Object])
            let config = try #require(json["generationConfig"] as? Object)
            #expect(system["parts"] as? [[String: String]] == [["text": query.instruction]])
            #expect(contents.count == 1)
            #expect(contents.first?["role"] as? String == "user")
            #expect(contents.first?["parts"] as? [[String: String]] == [["text": query.payload]])
            #expect(config["maxOutputTokens"] as? Int == 256)
            #expect(config["responseMimeType"] as? String == "application/json")
        }
    }

    @Test func onlyExactOfficialHostsReceiveVendorSpecificChatOptions() throws {
        for host in ["api.deepseek.com", "api.openai.com", "api.deepseek.com.example", "xapi.openai.com"] {
            let endpoint = try ModelEndpoint(wire: .chat, baseURL: "https://" + host, model: "sample")
            let json = try body(ModelCodec.request(endpoint: endpoint, key: key, query: query))
            let thinking = json["thinking"] as? [String: String]
            let format = json["response_format"] as? [String: String]
            let openAI = host == "api.openai.com"
            let deepSeek = host == "api.deepseek.com"
            #expect(json["max_tokens"] as? Int == (openAI ? nil : 256))
            #expect(json["max_completion_tokens"] as? Int == (openAI ? 256 : nil))
            #expect(json["store"] as? Bool == (openAI ? false : nil))
            #expect(thinking?["type"] == (deepSeek ? "disabled" : nil))
            #expect(format?["type"] == (deepSeek || openAI ? "json_object" : nil))
        }
    }

    @Test func rejectsHeaderInjectionBeforeConstructingARequest() throws {
        for wire in ModelWire.allCases {
            let endpoint = try ModelEndpoint(wire: wire, baseURL: "https://gateway.example", model: "sample")
            for badKey in [
                "", "key\r\nX-Other: bad", "a b", "a\tb", "a\u{7F}", "密钥", String(repeating: "k", count: 4097),
            ] {
                #expect(throws: RemoteModelError.invalidKey) {
                    try ModelCodec.request(endpoint: endpoint, key: badKey, query: query)
                }
            }
        }
    }

    private func decode(_ wire: ModelWire, _ raw: String) throws -> ModelAnswer {
        try ModelCodec.decode(Data(raw.utf8), wire: wire)
    }

    @Test func extractsOnlyFinalTextAndAccountsForReasoningAndCaches() throws {
        let fixtures: [(ModelWire, String)] = [
            (
                .chat,
                """
                {"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{}",
                "refusal":null,"reasoning_content":"discard"}}],"usage":{"prompt_tokens":21,
                "completion_tokens":9,"completion_tokens_details":{"reasoning_tokens":6},"total_tokens":30}}
                """
            ),
            (
                .responses,
                """
                {"status":"completed","error":null,"output":[{"type":"reasoning","summary":[]},
                {"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"{}"}]}],
                "usage":{"input_tokens":21,"output_tokens":9,"total_tokens":30}}
                """
            ),
            (
                .messages,
                """
                {"type":"message","role":"assistant","stop_reason":"end_turn","content":[
                {"type":"thinking","thinking":"discard"},{"type":"redacted_thinking","data":"discard"},
                {"type":"text","text":"{}"}],"usage":{"input_tokens":12,"cache_read_input_tokens":6,
                "cache_creation_input_tokens":3,"output_tokens":9}}
                """
            ),
            (
                .gemini,
                """
                {"candidates":[{"finishReason":"STOP","content":{"role":"model","parts":[
                {"thought":true,"text":"discard"},{"text":"{}","thoughtSignature":"discard"}]}}],
                "usageMetadata":{"promptTokenCount":21,"cachedContentTokenCount":5,
                "candidatesTokenCount":4,"thoughtsTokenCount":5,"totalTokenCount":30}}
                """
            ),
        ]
        for (wire, raw) in fixtures {
            let answer = try decode(wire, raw)
            #expect(answer.text == "{}")
            #expect(answer.usage == ModelUsage(input: 21, output: 9))
        }
    }

    @Test func neverFallsBackToThoughtsToolsOrTruncatedAnswers() throws {
        let fixtures: [(ModelWire, String)] = [
            (.chat, #"{"choices":[{"message":{"content":"{}"},"finish_reason":"length"}]}"#),
            (.chat, #"{"choices":[{"message":{"reasoning_content":"{}"},"finish_reason":"stop"}]}"#),
            (.chat, #"{"choices":[{"message":{"content":"{}","tool_calls":[{}]},"finish_reason":"stop"}]}"#),
            (.chat, #"{"choices":[{"message":{"content":"  "},"finish_reason":"stop"}]}"#),
            (.chat, #"{"choices":[{"message":{"content":"{}"},"finish_reason":"stop"},{}]}"#),
            (.responses, #"{"status":"incomplete","output_text":"{}"}"#),
            (.responses, #"{"status":"completed","output":[{"type":"function_call","arguments":"{}"}]}"#),
            (.messages, #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{}"}]}"#),
            (.messages, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{}"},{"type":"tool_use"}]}"#),
            (.gemini, #"{"candidates":[{"finishReason":"MAX_TOKENS","content":{"parts":[{"text":"{}"}]}}]}"#),
            (
                .gemini,
                #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"functionCall":{},"text":"{}"}]}}]}"#
            ),
            (.gemini, #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{}","thought":true}]}}]}"#),
            (.gemini, #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{}","thought":0}]}}]}"#),
        ]
        for (wire, raw) in fixtures {
            #expect(throws: RemoteModelError.invalidReply) { try decode(wire, raw) }
        }
    }

    @Test func refusesBlockedResultsWithoutReturningProviderMessages() throws {
        let fixtures: [(ModelWire, String)] = [
            (.chat, #"{"choices":[{"finish_reason":"stop","message":{"content":"{}","refusal":"discard"}}]}"#),
            (
                .responses,
                """
                {"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"discard"}]}]}
                """
            ),
            (.messages, #"{"stop_reason":"refusal","content":[{"type":"text","text":"discard"}]}"#),
            (.gemini, #"{"promptFeedback":{"blockReason":"SAFETY"}}"#),
        ]
        for (wire, raw) in fixtures {
            #expect(throws: RemoteModelError.refused) { try decode(wire, raw) }
            #expect(throws: RemoteModelError.invalidReply) { try decode(wire, #"{"error":{"message":"discard"}}"#) }
            #expect(throws: RemoteModelError.invalidReply) { try decode(wire, "not JSON") }
        }
    }

    @Test func missingOrInvalidUsageIsUnknown() throws {
        let values = ["true", #""42""#, "42.5", "-1", "null", "9223372036854775807"]
        for value in values {
            let raw = """
                {"choices":[{"finish_reason":"stop","message":{"content":"{}"}}],
                "usage":{"prompt_tokens":\(value),"completion_tokens":2}}
                """
            #expect(try decode(.chat, raw).usage == nil)
        }
        let incomplete = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{}"}]}"#
        #expect(try decode(.messages, incomplete).usage == nil)
        let mismatch = """
            {"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"{}"}]}],
            "usage":{"input_tokens":4,"output_tokens":6,"total_tokens":500}}
            """
        #expect(try decode(.responses, mismatch).usage == nil)
    }

    @Test func enforcesByteLimitsOnBothEnvelopeAndVisibleText() throws {
        let text = String(repeating: "测", count: 5500)
        let output = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"\#(text)"}]}"#
        #expect(throws: RemoteModelError.tooLarge) { try decode(.messages, output) }
        #expect(throws: RemoteModelError.tooLarge) { try decode(.chat, String(repeating: " ", count: 131_073)) }
    }
}
