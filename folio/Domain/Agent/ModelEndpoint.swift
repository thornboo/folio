import Foundation

enum ModelWire: String, CaseIterable, Codable, Sendable {
    case chat, responses, messages, gemini

    var name: String {
        switch self {
        case .chat: "OpenAI 兼容 · Chat Completions"
        case .responses: "OpenAI · Responses"
        case .messages: "Anthropic · Messages"
        case .gemini: "Gemini · generateContent"
        }
    }
}

enum RemoteModelError: Error, Equatable, Sendable {
    case duplicate, profileLimit
    case invalidAddress, invalidModel, invalidKey, credentials, notFound, quota, unavailable, timeout
    case redirect, tooLarge, rejectedRequest, invalidReply, refused, cancelled, privacy, offline, limit, busy, changed,
        storage
}

/// Persist only the three inputs. Always rebuild the actual destination with
/// the same rules when loading a saved profile or changing a protocol.
struct ModelEndpoint: Equatable, Sendable {
    let wire: ModelWire
    let baseURL: String
    let model: String
    let url: URL

    init(wire: ModelWire, baseURL: String, model: String) throws {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet(charactersIn: "\\%?#@")
        guard (1...1024).contains(base.utf8.count), Self.printable(base),
            base.rangeOfCharacter(from: separators) == nil,
            var parts = URLComponents(string: base, encodingInvalidCharacters: false),
            parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
            Self.validHost(host), parts.user == nil, parts.password == nil,
            (1...65535).contains(parts.port ?? 443),
            let authority = base.split(separator: "/", omittingEmptySubsequences: true).dropFirst().first,
            !authority.hasSuffix(":")
        else { throw RemoteModelError.invalidAddress }

        var name = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if wire == .gemini && name.hasPrefix("models/") { name.removeFirst("models/".count) }
        guard (1...200).contains(name.utf8.count), Self.printable(name),
            !name.contains(where: { "\\%?#".contains($0) }),
            !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                $0.isEmpty || $0 == "." || $0 == ".."
            }),
            wire != .gemini || name.utf8.allSatisfy({ Self.isLabel($0) })
        else { throw RemoteModelError.invalidModel }

        parts.scheme = "https"
        parts.host = host.lowercased()
        var path = parts.path
        if path.hasSuffix("/") { path.removeLast() }
        guard !path.contains("//"), !path.hasSuffix("/"),
            !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
            path.utf8.allSatisfy({ Self.isLabel($0) || $0 == 47 || $0 == 58 || $0 == 126 })
        else { throw RemoteModelError.invalidAddress }

        let suffix: String
        switch wire {
        case .chat: suffix = "/chat/completions"
        case .responses: suffix = "/responses"
        case .messages: suffix = "/messages"
        case .gemini: suffix = "/models/\(name):generateContent"
        }
        let complete = path.hasSuffix(suffix)
        if !complete
            && ["/chat/completions", "/responses", "/messages", ":generateContent"].contains(where: path.hasSuffix)
        {
            throw RemoteModelError.invalidAddress
        }
        // A supplied gateway prefix is significant. Only infer a version for a bare origin.
        if path.isEmpty {
            if wire == .gemini {
                path = "/v1beta"
            } else if host.lowercased() != "api.deepseek.com" || wire != .chat {
                path = "/v1"
            }
        } else if wire == .messages, host.lowercased() == "api.deepseek.com", path == "/anthropic" {
            path += "/v1"
        }
        parts.path = path
        guard let normalized = parts.string else { throw RemoteModelError.invalidAddress }
        if !complete { parts.path += suffix }
        guard let url = parts.url, url.host?.lowercased() == host.lowercased() else {
            throw RemoteModelError.invalidAddress
        }
        self.wire = wire
        self.model = name
        self.url = url
        self.baseURL = normalized
    }

    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("[") && host.hasSuffix("]") { return true }
        return host.utf8.count <= 253
            && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
                    && label.utf8.allSatisfy { isLabel($0) && $0 != 95 }
            }
    }

    static func validKey(_ key: String) -> Bool {
        (1...4096).contains(key.utf8.count) && printable(key)
    }

    private static func printable(_ value: String) -> Bool {
        value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func isLabel(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
            || byte == 45 || byte == 46 || byte == 95
    }
}

struct ModelQuery: Sendable, Equatable {
    let instruction: String
    let payload: String
    let maxOutputTokens: Int
}

struct ModelUsage: Sendable, Equatable {
    let input: Int
    let output: Int
}

struct ModelAnswer: Sendable, Equatable {
    let text: String
    let usage: ModelUsage?
}
