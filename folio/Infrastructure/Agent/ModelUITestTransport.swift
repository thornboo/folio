#if DEBUG
    import Foundation

    /// Test-ledger launches are never allowed to reach a provider. Exercise the
    /// production codec with synthetic responses, including a hostile one.
    struct ModelUITestTransport: ModelTransport {
        func send(_ request: URLRequest) async throws -> Data {
            guard let body = request.httpBody,
                let envelope = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                let messages = envelope["messages"] as? [[String: String]], let text = messages.last?["content"]
            else { throw RemoteModelError.invalidReply }

            var picks = ["ready"]
            if text.hasPrefix("{") {
                let payload = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                guard let rows = payload?["choices"] as? [[String: Any]] else { throw RemoteModelError.invalidReply }
                if let words = payload?["words"] as? [String] {
                    let topic = words.contains("收入") ? "income" : "expenses"
                    picks = rows.filter { $0["intent"] as? String == topic }.compactMap { $0["id"] as? String }
                } else {
                    picks = rows.prefix(3).compactMap { $0["id"] as? String }
                }
            }
            let selection = try JSONEncoder().encode(["picks": picks])
            let answer =
                envelope["model"] as? String == "invalid-reply"
                ? "Untrusted response. Should not be displayed." : String(decoding: selection, as: UTF8.self)
            try await Task.sleep(for: .milliseconds(200))
            return try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": answer]]],
                "usage": ["prompt_tokens": 182, "completion_tokens": 31, "total_tokens": 213],
            ])
        }
    }
#endif
