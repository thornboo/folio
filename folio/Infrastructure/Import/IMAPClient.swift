import Foundation

/// One short, read-only session per user action. Commands are private so a mail
/// subject, server response or downstream model can never supply a command.
actor IMAPClient {
    private struct Reply {
        let line: String
        let literal: Data?
    }

    private let stream: any IMAPStream
    private var buffer = Data()
    private var serial = 0
    private var budget = MailMIME.maxBytes + 3 * 1_024 * 1_024
    private let deadline = ContinuousClock.now.advanced(by: .seconds(90))
    private var validity: UInt32?

    init(stream: any IMAPStream) { self.stream = stream }

    func open(_ account: MailboxAccount, secret: String) async throws {
        try account.validate()
        guard !secret.isEmpty, secret.utf8.count <= 512,
            secret.utf8.allSatisfy({ (32...126).contains($0) })
        else { throw MailboxError.password }
        try await stream.connect()
        let greeting = try await line().uppercased()
        guard greeting.hasPrefix("* OK ") || greeting == "* OK" else { throw MailboxError.connection }
        let capabilities = try await command("CAPABILITY").filter { $0.line.hasPrefix("* CAPABILITY ") }
            .flatMap { $0.line.split(separator: " ") }
        guard !capabilities.contains("LOGINDISABLED") else { throw MailboxError.login }
        _ = try await command("LOGIN \(quoted(account.login)) \(quoted(secret))", failure: .login)
        if capabilities.contains("ID") {
            _ = try await command(#"ID ("name" "folio" "version" "1.0")"#, failure: .login)
        }
        let status = try await command("EXAMINE INBOX", failure: .inbox)
        let versions = status.compactMap { response -> UInt32? in
            guard response.line.hasPrefix("* OK "),
                let match = response.line.firstMatch(of: #/\[UIDVALIDITY ([0-9]+)\]/#)
            else { return nil }
            return UInt32(match.1)
        }
        guard versions.count == 1, let version = versions.first, version > 0 else { throw MailboxError.inbox }
        validity = version
    }

    func search(_ account: MailboxAccount, today: Date = .now) async throws -> MailboxSearch {
        guard let validity else { throw MailboxError.inbox }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "d-MMM-yyyy"
        let since = formatter.string(from: Calendar.current.date(byAdding: .day, value: -29, to: today) ?? today)
        var request = "UID SEARCH CHARSET UTF-8 UNDELETED SINCE \(since)"
        if !account.sender.isEmpty { request += " FROM \(quoted(account.sender))" }
        // UTF-8 subject is a synchronizing literal. Do not fall back to ALL
        // when a provider rejects server-side filtering.
        let value = Data(account.keyword.utf8)
        let response = try await command(
            request + " SUBJECT {\(value.count)}", continuation: value, failure: .search)
        var ids = Set<UInt32>()
        var found = false
        for item in response where item.line == "* SEARCH" || item.line.hasPrefix("* SEARCH ") {
            found = true
            for token in item.line.split(separator: " ").dropFirst(2) {
                guard let uid = UInt32(token), uid > 0 else { throw MailboxError.protocolError }
                ids.insert(uid)
            }
        }
        guard found else { throw MailboxError.search }
        let latest = ids.sorted(by: >).prefix(20)
        guard !latest.isEmpty else { return MailboxSearch(messages: [], examined: 0, total: 0) }
        let list = latest.map(String.init).joined(separator: ",")
        let replies = try await command(
            "UID FETCH \(list) (UID RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])", maxLiteral: 65_536)
        var candidates = [MailboxCandidate]()
        var seen = Set<UInt32>()
        for reply in replies where reply.literal != nil {
            let (uid, size, bytes) = try fetch(reply, header: true)
            guard latest.contains(uid), seen.insert(uid).inserted else { throw MailboxError.protocolError }
            guard let header = try? MailMIME.envelope(bytes),
                account.matches(subject: header.subject, from: header.sender),
                let sender = MailboxAccount.address(header.sender)
            else { continue }
            candidates.append(
                .init(
                    accountID: account.id, validity: validity, id: uid,
                    size: size, date: header.date, subject: header.subject, sender: sender))
        }
        return MailboxSearch(messages: candidates.sorted { $0.id > $1.id }, examined: seen.count, total: ids.count)
    }

    func read(_ candidate: MailboxCandidate, account: MailboxAccount) async throws -> MailBill {
        guard candidate.accountID == account.id, candidate.validity == validity, candidate.id > 0,
            account.matches(subject: candidate.subject, from: candidate.sender)
        else { throw MailboxError.stale }
        guard candidate.readable else { throw MailboxError.limit }
        let replies = try await command(
            "UID FETCH \(candidate.id) (UID RFC822.SIZE BODY.PEEK[])", maxLiteral: candidate.size, failure: .stale)
        let bodies = replies.filter { $0.literal != nil }
        guard bodies.count == 1, let reply = bodies.first else { throw MailboxError.stale }
        let (uid, size, bytes) = try fetch(reply, header: false)
        guard uid == candidate.id, size == candidate.size, bytes.count == size else { throw MailboxError.stale }
        let envelope = try MailMIME.envelope(bytes)
        guard envelope.subject == candidate.subject, MailboxAccount.address(envelope.sender) == candidate.sender,
            envelope.date == candidate.date, account.matches(subject: envelope.subject, from: envelope.sender)
        else { throw MailboxError.stale }
        return try MailBillReader.decode(bytes)
    }

    func logout() async {
        if !Task.isCancelled { _ = try? await command("LOGOUT") }
    }

    private func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func fetch(_ reply: Reply, header: Bool) throws -> (UInt32, Int, Data) {
        guard let data = reply.literal, reply.line.hasSuffix(")"),
            reply.line.contains(header ? "BODY[HEADER.FIELDS " : "BODY[]"),
            let id = reply.line.firstMatch(of: #/\bUID ([0-9]+)\b/#),
            let size = reply.line.firstMatch(of: #/\bRFC822\.SIZE ([0-9]+)\b/#),
            let uid = UInt32(id.1), let count = Int(size.1), count > 0
        else { throw MailboxError.protocolError }
        return (uid, count, data)
    }

    private func command(
        _ text: String, continuation: Data? = nil, maxLiteral: Int = 0, failure: MailboxError = .protocolError
    ) async throws -> [Reply] {
        try Task.checkCancellation()
        serial += 1
        let tag = "F\(serial)"
        try await stream.write(Data("\(tag) \(text)\r\n".utf8))
        var pending = continuation
        var replies = [Reply]()
        while replies.count < 512 {
            let current = try await line().uppercased()
            if current.hasPrefix(tag + " ") {
                guard current.split(separator: " ").dropFirst().first == "OK", pending == nil else { throw failure }
                return replies
            }
            if current == "+" || current.hasPrefix("+ ") {
                guard var bytes = pending else { throw MailboxError.protocolError }
                pending = nil
                bytes.append(contentsOf: [13, 10])
                try await stream.write(bytes)
                continue
            }
            guard current.hasPrefix("* ") else { throw MailboxError.protocolError }
            if current.hasPrefix("* BYE"), text != "LOGOUT" { throw failure }
            if let marker = current.firstMatch(of: #/\{([0-9]+)\}$/#) {
                guard maxLiteral > 0, current.contains(" FETCH ("), let count = Int(marker.1), count > 0,
                    count <= maxLiteral
                else { throw MailboxError.limit }
                // Read the declared bytes, never scan the body for a tag or line ending.
                while buffer.count < count { try await receive() }
                let bytes = Data(buffer.prefix(count))
                buffer.removeFirst(count)
                let suffix = try await line().uppercased()
                replies.append(.init(line: String(current[..<marker.range.lowerBound]) + suffix, literal: bytes))
            } else {
                replies.append(.init(line: current, literal: nil))
            }
        }
        throw MailboxError.limit
    }

    private func line() async throws -> String {
        var offset = 0
        while true {
            try Task.checkCancellation()
            if let end = buffer.range(of: Data([13, 10]), in: (buffer.startIndex + offset)..<buffer.endIndex) {
                guard end.lowerBound - buffer.startIndex <= 65_536 else { throw MailboxError.limit }
                let text = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                buffer.removeFirst(end.upperBound - buffer.startIndex)
                return text
            }
            guard buffer.count <= 65_536 else { throw MailboxError.limit }
            offset = max(0, buffer.count - 1)
            try await receive()
        }
    }

    private func receive() async throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw MailboxError.timeout }
        let bytes = try await stream.receive()
        guard !bytes.isEmpty else { throw MailboxError.connection }
        budget -= bytes.count
        guard budget >= 0 else { throw MailboxError.limit }
        buffer.append(bytes)
    }
}
