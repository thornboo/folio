import Foundation

/// The caller owns the schema for the model's final text. This boundary only
/// translates single-turn requests and rejects incomplete or non-text results.
enum ModelCodec {
    private typealias Object = [String: Any]

    static func request(endpoint: ModelEndpoint, key: String, query: ModelQuery) throws -> URLRequest {
        try request(endpoint: endpoint, key: key, query: query, jpeg: nil)
    }

    /// Use a fixed single-image prompt. The encoder never receives a filename,
    /// local OCR, ledger data, or a URL supplied by the photo or the user.
    static func receipt(endpoint: ModelEndpoint, key: String, jpeg: Data) throws -> URLRequest {
        guard endpoint.supportsReceiptImages, validReceiptJPEG(jpeg) else { throw RemoteModelError.privacy }
        let query = ModelQuery(
            instruction: ReceiptReading.instruction, payload: ReceiptReading.prompt, maxOutputTokens: 512)
        return try request(endpoint: endpoint, key: key, query: query, jpeg: jpeg)
    }

    static func validReceiptJPEG(_ data: Data) -> Bool {
        data.count <= ReceiptImageProcessor.maximumJPEGBytes && data.starts(with: [0xff, 0xd8])
            && data.suffix(2).elementsEqual([0xff, 0xd9])
    }

    private static func request(endpoint: ModelEndpoint, key: String, query: ModelQuery, jpeg: Data?) throws
        -> URLRequest
    {
        guard ModelEndpoint.validKey(key) else { throw RemoteModelError.invalidKey }
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var user: Object = ["role": "user", "content": query.payload]
        var body: Object = ["model": endpoint.model]
        switch endpoint.wire {
        case .chat:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if let jpeg {
                let blocks: [Object] = [
                    ["type": "text", "text": query.payload],
                    [
                        "type": "image_url",
                        "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
                    ],
                ]
                user["content"] = blocks
            }
            body["messages"] = [["role": "system", "content": query.instruction], user]
            // Many compatible gateways only implement the original Chat fields.
            let host = endpoint.url.host?.lowercased()
            if host == "api.openai.com" {
                body["max_completion_tokens"] = query.maxOutputTokens
                body["store"] = false
            } else {
                body["max_tokens"] = query.maxOutputTokens
            }
            if host == "api.openai.com" || host == "api.deepseek.com" {
                body["response_format"] = ["type": "json_object"]
            }
            if host == "api.deepseek.com" { body["thinking"] = ["type": "disabled"] }
        case .responses:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body["instructions"] = query.instruction
            if let jpeg {
                let parts: [Object] = [
                    ["type": "input_text", "text": query.payload],
                    ["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
                ]
                user["content"] = parts
                body["input"] = [user]
            } else {
                body["input"] = query.payload
            }
            body["max_output_tokens"] = query.maxOutputTokens
            body["text"] = ["format": ["type": "json_object"]]
            body["store"] = false
        case .messages:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["system"] = query.instruction
            if let jpeg {
                let source = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
                let parts: [Object] = [
                    ["type": "image", "source": source],
                    ["type": "text", "text": query.payload],
                ]
                user["content"] = parts
            }
            body["messages"] = [user]
            body["max_tokens"] = query.maxOutputTokens
        case .gemini:
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            var parts: [Object] = []
            if let jpeg {
                parts.append(["inlineData": ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]])
            }
            parts.append(["text": query.payload])
            body = [
                "systemInstruction": ["parts": [["text": query.instruction]]],
                "contents": [["role": "user", "parts": parts]],
                "generationConfig": ["responseMimeType": "application/json", "maxOutputTokens": query.maxOutputTokens],
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func decode(_ data: Data, wire: ModelWire) throws -> ModelAnswer {
        guard data.count <= 128 * 1024 else { throw RemoteModelError.tooLarge }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
            !present(root["error"])
        else { throw RemoteModelError.invalidReply }
        let text: String
        switch wire {
        case .chat: text = try chat(root)
        case .responses: text = try responses(root)
        case .messages: text = try messages(root)
        case .gemini: text = try gemini(root)
        }
        guard text.utf8.count <= 16 * 1024 else { throw RemoteModelError.tooLarge }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RemoteModelError.invalidReply }
        let counts = root[wire == .gemini ? "usageMetadata" : "usage"] as? Object
        return ModelAnswer(text: text, usage: counts.flatMap { usage($0, wire: wire) })
    }

    private static func present(_ value: Any?) -> Bool { value != nil && !(value is NSNull) }

    private static func one(_ value: Any?) throws -> Object {
        guard let list = value as? [Object], list.count == 1, let item = list.first else {
            throw RemoteModelError.invalidReply
        }
        return item
    }

    private static func chat(_ root: Object) throws -> String {
        let choice = try one(root["choices"])
        let reason = choice["finish_reason"] as? String
        if reason == "content_filter" { throw RemoteModelError.refused }
        guard reason == "stop", let message = choice["message"] as? Object else { throw RemoteModelError.invalidReply }
        if present(message["refusal"]) { throw RemoteModelError.refused }
        guard message["role"] == nil || message["role"] as? String == "assistant",
            !present(message["tool_calls"]) || (message["tool_calls"] as? [Any])?.isEmpty == true,
            !present(message["function_call"]), let text = message["content"] as? String
        else { throw RemoteModelError.invalidReply }
        return text
    }

    private static func responses(_ root: Object) throws -> String {
        guard root["status"] as? String == "completed", !present(root["incomplete_details"]),
            let items = root["output"] as? [Object]
        else { throw RemoteModelError.invalidReply }
        let message = try one(items.filter { $0["type"] as? String != "reasoning" })
        guard message["type"] as? String == "message",
            message["role"] == nil || message["role"] as? String == "assistant",
            message["status"] == nil || message["status"] as? String == "completed"
        else { throw RemoteModelError.invalidReply }
        let block = try one(message["content"])
        if block["type"] as? String == "refusal" { throw RemoteModelError.refused }
        guard block["type"] as? String == "output_text", let text = block["text"] as? String else {
            throw RemoteModelError.invalidReply
        }
        return text
    }

    private static func messages(_ root: Object) throws -> String {
        let reason = root["stop_reason"] as? String
        if reason == "refusal" { throw RemoteModelError.refused }
        guard reason == "end_turn", root["role"] == nil || root["role"] as? String == "assistant",
            let blocks = root["content"] as? [Object]
        else { throw RemoteModelError.invalidReply }
        let block = try one(
            blocks.filter {
                let kind = $0["type"] as? String
                return kind != "thinking" && kind != "redacted_thinking"
            })
        guard block["type"] as? String == "text", let text = block["text"] as? String else {
            throw RemoteModelError.invalidReply
        }
        return text
    }

    private static func gemini(_ root: Object) throws -> String {
        if present((root["promptFeedback"] as? Object)?["blockReason"]) { throw RemoteModelError.refused }
        let candidate = try one(root["candidates"])
        let reason = candidate["finishReason"] as? String
        if ["SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII"].contains(reason) {
            throw RemoteModelError.refused
        }
        guard reason == "STOP", let content = candidate["content"] as? Object,
            content["role"] == nil || content["role"] as? String == "model",
            let parts = content["parts"] as? [Object],
            parts.allSatisfy({ part in
                part.keys.allSatisfy { ["text", "thought", "thoughtSignature"].contains($0) }
                    && (part["thought"] == nil
                        || (part["thought"] as? NSNumber).map(CFGetTypeID) == CFBooleanGetTypeID())
            })
        else { throw RemoteModelError.invalidReply }
        let block = try one(parts.filter { $0["thought"] as? Bool != true })
        guard let text = block["text"] as? String else { throw RemoteModelError.invalidReply }
        return text
    }

    // Usage is optional metadata, never a financial amount. Do not invent zeros
    // for missing required fields or trust booleans, floats or oversized counts.
    private static func usage(_ fields: Object, wire: ModelWire) -> ModelUsage? {
        func count(_ key: String, default fallback: Int? = nil) -> Int? {
            guard let value = fields[key] else { return fallback }
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                !CFNumberIsFloatType(number), let n = Int(exactly: number), (0...Int(Int32.max)).contains(n)
            else { return nil }
            return n
        }
        switch wire {
        case .chat, .responses:
            guard let input = count(wire == .chat ? "prompt_tokens" : "input_tokens"),
                let output = count(wire == .chat ? "completion_tokens" : "output_tokens"),
                count("total_tokens", default: input + output) == input + output
            else { return nil }
            return ModelUsage(input: input, output: output)
        case .messages:
            guard let input = count("input_tokens"), let output = count("output_tokens"),
                let created = count("cache_creation_input_tokens", default: 0),
                let read = count("cache_read_input_tokens", default: 0)
            else { return nil }
            return ModelUsage(input: input + created + read, output: output)
        case .gemini:
            guard let input = count("promptTokenCount"), let output = count("candidatesTokenCount"),
                let thoughts = count("thoughtsTokenCount", default: 0),
                count("toolUsePromptTokenCount", default: 0) == 0,
                count("totalTokenCount", default: input + output + thoughts) == input + output + thoughts
            else { return nil }
            return ModelUsage(input: input, output: output + thoughts)
        }
    }
}
