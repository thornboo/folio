import Foundation

/// Offline, single-session fixture. SEARCH deliberately overmatches so the
/// client must discard UID 43 using only headers. No provider or clock is used.
final class ExampleIMAPStream: IMAPStream, @unchecked Sendable {
    private enum Phase { case fresh, connected, authenticated, examined, closed }

    private let messages: [Int: Data]
    private let validity: UInt32
    private let rejectLogin: Bool
    // All mutable state, including the redacted transcript, is protected by lock.
    private let lock = NSLock()
    private var phase = Phase.fresh
    private var output = Data()
    private var search: (tag: String, bytes: Int, minimum: Int)?
    private var history: [String] = []

    convenience init(message: Data, validity: UInt32 = 73, rejectLogin: Bool = false) {
        let messages = [
            41: message,  // Original 05-bill.eml with attachments, byte for byte.
            42: Self.example("示例信用卡账单", "本期应还款额：人民币 360.00\r\n最低还款额：36.00 元\r\n到期还款日：2025年2月25日"),
            43: Self.example("账单验证码", "这是一封虚构的验证邮件。"),
        ]
        self.init(messages: messages, validity: validity, rejectLogin: rejectLogin)
    }

    init(messages: [Int: Data], validity: UInt32 = 73, rejectLogin: Bool = false) {
        self.messages = messages
        self.validity = validity
        self.rejectLogin = rejectLogin
    }

    func commands() async -> [String] { lock.withLock { history } }

    func connect() async throws {
        try lock.withLock {
            guard phase == .fresh else { throw MailboxError.connection }
            phase = .connected
            line("* OK Folio example ready")
            line("* OK Read-only example mailbox")
        }
    }

    func receive() async throws -> Data {
        try lock.withLock {
            guard !output.isEmpty else { throw MailboxError.connection }
            let chunk = Data(output.prefix(17))
            output.removeFirst(chunk.count)
            return chunk
        }
    }

    func close() {
        lock.withLock {
            phase = .closed
            output = Data()
            search = nil
        }
    }

    func write(_ data: Data) async throws {
        try lock.withLock {
            guard phase != .fresh, phase != .closed else { throw MailboxError.connection }
            if let pending = search {
                // A client may send the literal and its terminating CRLF separately.
                if pending.bytes > 0, data.count == pending.bytes {
                    search = (pending.tag, 0, pending.minimum)
                    return
                }
                guard data.count - 2 == pending.bytes, data.suffix(2).elementsEqual([13, 10])
                else { throw MailboxError.connection }
                search = nil
                // In a reversed n:* range IMAP still returns the highest UID.
                let start = min(pending.minimum, messages.keys.max() ?? 0)
                let ids = messages.keys.filter { $0 >= start }.sorted()
                line("* SEARCH" + ids.map { " \($0)" }.joined())
                line("\(pending.tag) OK SEARCH completed")
                return
            }
            let content = data.dropLast(2)
            guard data.suffix(2).elementsEqual([13, 10]), !content.contains(13), !content.contains(10),
                let request = String(data: content, encoding: .utf8),
                let match = request.wholeMatch(of: /([a-zA-Z0-9]+) (.+)/)
            else { throw MailboxError.connection }
            try respond(tag: String(match.1), command: match.2)
        }
    }

    private func respond(tag: String, command: Substring) throws {
        if command == "CAPABILITY" {
            history.append("CAPABILITY")
            line("* CAPABILITY IMAP4rev1 ID")
        } else if phase == .connected, command.hasPrefix("LOGIN ") {
            history.append("LOGIN")
            if rejectLogin {
                line("\(tag) NO [AUTHENTICATIONFAILED] Login failed")
                return
            }
            phase = .authenticated
        } else if command.hasPrefix("ID ") {
            history.append("ID")
            line("* ID NIL")
        } else if phase == .authenticated, command == "EXAMINE INBOX" || command == "EXAMINE \"INBOX\"" {
            history.append("EXAMINE")
            phase = .examined
            line("* \(messages.count) EXISTS")
            line("* OK [UIDVALIDITY \(validity)] UIDs valid")
            if let last = UInt32(exactly: messages.keys.max() ?? 0), last < UInt32.max {
                line("* OK [UIDNEXT \(last + 1)] Next UID")
            }
            line("\(tag) OK [READ-ONLY] EXAMINE completed")
            return
        } else if phase == .examined, command.hasPrefix("UID SEARCH CHARSET UTF-8 UNDELETED "),
            let query = command.dropFirst("UID SEARCH CHARSET UTF-8 UNDELETED ".count).wholeMatch(
                of: #/(?:SINCE \S+|UID ([0-9]+):\*)(?: FROM "[^"]*")? SUBJECT \{([0-9]+)\}/#),
            let bytes = Int(query.2)
        {
            history.append("UID SEARCH")
            search = (tag, bytes, query.1.flatMap { Int($0) } ?? 1)
            line("+ Send subject")
            return
        } else if phase == .examined, command.hasPrefix("UID FETCH ") {
            try fetch(command.dropFirst("UID FETCH ".count))
        } else if command == "LOGOUT" {
            history.append("LOGOUT")
            phase = .closed
            line("* BYE Example session ended")
        } else {
            throw MailboxError.connection
        }
        line("\(tag) OK completed")
    }

    private func fetch(_ arguments: Substring) throws {
        let fields = arguments.split(separator: " ", maxSplits: 1)
        guard fields.count == 2 else { throw MailboxError.connection }
        let header = "HEADER.FIELDS (FROM SUBJECT DATE)"
        let headersOnly = fields[1] == "(UID RFC822.SIZE BODY.PEEK[\(header)])"
        let ids = fields[0].split(separator: ",", omittingEmptySubsequences: false)
        guard headersOnly || (ids.count == 1 && fields[1] == "(UID RFC822.SIZE BODY.PEEK[])")
        else { throw MailboxError.connection }
        history.append(headersOnly ? "UID FETCH HEADERS" : "UID FETCH BODY")
        for id in ids {
            guard let uid = Int(id) else { throw MailboxError.connection }
            guard let message = messages[uid] else { continue }
            let literal = headersOnly ? Self.headers(message) : message
            let section = headersOnly ? header : ""
            let sequence = messages.keys.filter { $0 <= uid }.count
            line("* \(sequence) FETCH (UID \(uid) RFC822.SIZE \(message.count) BODY[\(section)] {\(literal.count)}")
            output.append(literal)
            line(")")
        }
    }

    private func line(_ text: String) { output.append(contentsOf: (text + "\r\n").utf8) }

    private static func headers(_ message: Data) -> Data {
        // The three fixtures have only single-line From, Subject and Date fields.
        let lines = String(decoding: message.prefix(64 * 1024), as: UTF8.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .prefix { !$0.isEmpty }
            .filter { $0.hasPrefix("From:") || $0.hasPrefix("Subject:") || $0.hasPrefix("Date:") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func example(_ subject: String, _ body: String) -> Data {
        let lines = [
            "From: Folio Demo <bills@example.invalid>",
            "Subject: =?UTF-8?B?\(Data(subject.utf8).base64EncodedString())?=",
            "Date: Sat, 1 Feb 2025 10:00:00 +0800", "MIME-Version: 1.0", "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: 8bit", "", body, "",
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }
}
