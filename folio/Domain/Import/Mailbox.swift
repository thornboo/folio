import Foundation

enum MailboxProvider: String, Codable, CaseIterable, Sendable {
    case qq, netEase, custom

    var name: String {
        switch self {
        case .qq: "QQ 邮箱"
        case .netEase: "163 邮箱"
        case .custom: "自定义 IMAP"
        }
    }

    var server: String? {
        switch self {
        case .qq: "imap.qq.com"
        case .netEase: "imap.163.com"
        case .custom: nil
        }
    }
}

/// An account revision has a new ID after every verified edit. A saved credential
/// cannot follow a host change and an old search can never target a new account.
struct MailboxAccount: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let provider: MailboxProvider
    let login: String
    let host: String
    let port: UInt16
    let keyword: String
    let sender: String

    init(
        id: UUID = UUID(), provider: MailboxProvider, login: String, host: String = "", port: UInt16 = 993,
        keyword: String = "账单", sender: String = ""
    ) throws {
        let user = login.trimmingCharacters(in: .whitespaces)
        let server = provider.server ?? host.trimmingCharacters(in: .whitespaces).lowercased()
        guard (1...254).contains(user.utf8.count), user.utf8.allSatisfy({ (33...126).contains($0) }),
            provider == .custom || Self.address(user) == user.lowercased()
        else { throw MailboxError.account }
        guard Self.validHost(server), port > 0, provider == .custom || port == 993 else { throw MailboxError.server }
        let phrase = keyword.trimmingCharacters(in: .whitespaces)
        let from = sender.trimmingCharacters(in: .whitespaces).lowercased()
        guard (1...96).contains(phrase.utf8.count), Self.safeText(phrase),
            from.isEmpty || Self.address(from) == from
        else { throw MailboxError.filter }
        self.id = id
        self.provider = provider
        self.login = user
        self.host = server
        self.port = port
        self.keyword = phrase
        self.sender = from
    }

    var maskedLogin: String {
        guard let at = login.lastIndex(of: "@") else { return String(login.prefix(1)) + "•••" }
        return String(login.prefix(1)) + "•••" + login[at...]
    }

    func sameLogin(as other: MailboxAccount) -> Bool {
        provider == other.provider && host == other.host && port == other.port && login == other.login
    }

    func validate() throws {
        let checked = try Self(
            id: id, provider: provider, login: login, host: host, port: port, keyword: keyword, sender: sender)
        guard checked == self else { throw MailboxError.storage }
    }

    func matches(subject: String, from: String) -> Bool {
        guard Self.safeText(subject), Self.safeText(from), subject.utf8.count <= 512,
            subject.localizedCaseInsensitiveContains(keyword),
            ![
                "验证码", "动态口令", "提取码", "解压码", "解压密码", "查询密码", "登录提醒", "安全提醒", "校验码", "一次性密码",
                "verification code", "one-time password",
            ].contains(where: subject.localizedCaseInsensitiveContains),
            let address = Self.address(from)
        else { return false }
        return sender.isEmpty || address == sender
    }

    static func address(_ from: String) -> String? {
        let raw = from.trimmingCharacters(in: .whitespaces)
        let value: String
        if let open = raw.firstIndex(of: "<"), raw.last == ">" {
            guard !raw[..<open].contains(">"), !raw[..<open].contains("@") else { return nil }
            value = String(raw[raw.index(after: open)...].dropLast())
        } else {
            value = raw
        }
        let fields = value.split(separator: "@", omittingEmptySubsequences: false)
        guard fields.count == 2, (1...64).contains(fields[0].utf8.count),
            fields[0].utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._+-".utf8.contains($0)
            }),
            Self.validHost(String(fields[1]))
        else { return nil }
        return value.lowercased()
    }

    private static func validHost(_ host: String) -> Bool {
        guard host.utf8.count <= 253, host.contains(".") else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                }
        }
    }

    static func safeText(_ value: String) -> Bool {
        !value.unicodeScalars.contains { $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) }
    }
}

struct MailboxCandidate: Identifiable, Sendable, Equatable {
    let accountID: UUID
    let validity: UInt32
    let id: UInt32
    let size: Int
    let date: Date?
    let subject: String
    let sender: String
    var readable: Bool { size > 0 && size <= MailMIME.maxBytes }
}

struct MailboxSearch: Sendable {
    let messages: [MailboxCandidate]
    let examined: Int
    let total: Int
}

enum MailboxError: LocalizedError, Equatable {
    case account, server, filter, password, storage, connection, timeout, protocolError
    case login, inbox, search, stale, busy, duplicate, limit

    var errorDescription: String? {
        switch self {
        case .account: "请填写完整邮箱地址。自定义服务器也可使用登录名。"
        case .server: "请填写 IMAP 服务器域名和有效的 TLS 端口，地址中不要包含协议或路径。"
        case .filter: "请填写账单主题关键词，指定发件人时请填写完整邮箱地址。"
        case .password: "请填写邮箱客户端授权码或应用专用密码。"
        case .storage: "无法访问本机钥匙串，请解锁后重试。"
        case .connection: "无法建立安全连接，请检查网络、服务器地址和 TLS 设置。"
        case .timeout: "邮箱连接超时，请稍后重试。"
        case .protocolError: "服务器返回了无法核实的邮件数据，已停止读取。"
        case .login: "邮箱登录失败。请检查账号、IMAP 服务和客户端授权码。"
        case .inbox: "无法以只读方式打开收件箱，请检查邮箱权限。"
        case .search: "服务器不支持本次筛选或拒绝了请求。没有扩大搜索范围。"
        case .stale: "邮箱设置或邮件已经变化，请重新查找账单。"
        case .busy: "正在处理另一项邮箱请求，请稍后再试。"
        case .duplicate: "这个邮箱已添加，请在原账号中修改设置。"
        case .limit: "结果过多或邮件过大，请缩小筛选范围或单独导入附件。"
        }
    }

    static func message(_ error: Error) -> String {
        if let problem = error as? MailSyncError { return problem.localizedDescription }
        if let problem = error as? MailboxError { return problem.localizedDescription }
        if let problem = error as? MailBillError { return problem.localizedDescription }
        return "无法读取邮件，请核对原件或单独导入账单文件。"
    }
}
