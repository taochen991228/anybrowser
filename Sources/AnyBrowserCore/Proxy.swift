import Darwin
import Foundation

/// A Profile's proxy, parsed from the address typed in the editor.
public struct ProxyEndpoint: Equatable, Sendable {
    /// http, https or socks5.
    public var scheme: String
    /// Lowercased host name, IPv4 address or bracketed IPv6 address.
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?

    public init(scheme: String, host: String, port: Int, username: String? = nil, password: String? = nil) {
        self.scheme = scheme
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    /// The value of `--proxy-server`: never contains credentials.
    public var server: String { "\(scheme)://\(host):\(port)" }

    /// The normalized address, credentials included and percent-encoded. Parsing it gives back this
    /// endpoint, so different ways of writing one proxy share a single value.
    public var url: String {
        guard let username else { return server }
        let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? text }
        return "\(scheme)://\(encode(username)):\(encode(password ?? ""))@\(host):\(port)"
    }

    public var hasCredentials: Bool { username != nil }

    /// Whether the browser reaches this proxy through `ProxyRelay`. The engine signs in to no
    /// proxy in incognito windows or contexts made over DevTools, and to a SOCKS5 proxy not at all.
    public var needsRelay: Bool { hasCredentials }

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Parses `host:port` (HTTP), `host:port:user:password`, or `scheme://host:port`, optionally with
    /// `user:password@` before the host; the password may be empty. `socks5h://` means the same as
    /// `socks5://`: Chromium already leaves name resolution to a SOCKS5 proxy. An empty address means
    /// no proxy (nil).
    ///
    /// A Profile's browser reaches a proxy with credentials through `ProxyRelay`, since the engine
    /// cannot sign in to SOCKS5 at all; a caller without a relay can refuse SOCKS5 credentials with
    /// `allowingSOCKSCredentials: false`.
    public static func parse(_ text: String, allowingSOCKSCredentials: Bool = true) throws -> ProxyEndpoint? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        guard address.utf8.count <= 512 else { throw invalidAddress }

        let explicitScheme = address.contains("://")
        let uri = explicitScheme ? address : "http://\(address)"
        guard let separator = uri.range(of: "://") else { throw invalidAddress }
        var scheme = uri[..<separator.lowerBound].lowercased()
        switch scheme {
        case "socks5h":
            scheme = "socks5"
        case "socks4", "socks4a":
            throw ProfileError.invalid("不支持 SOCKS4 代理：它不能使用账号密码，域名也可能在本机解析。请改用 SOCKS5 或 HTTP 代理。")
        default:
            break
        }
        let authority = uri[separator.upperBound...]
        // Providers also hand out host:port:user:password, with the credentials as they are rather
        // than percent-encoded. A colon inside them makes the fields ambiguous, so only exactly four
        // qualify; IPv6 hosts are bracketed and never match.
        let fields = authority.split(separator: ":", omittingEmptySubsequences: false)
        let listed = fields.count >= 4 && !fields[0].hasPrefix("[") && !fields[0].contains("@")
            && Int(fields[1]).map { (1...65535).contains($0) } == true
        func asListed() throws -> ProxyEndpoint {
            guard fields.count == 4 else {
                throw ProfileError.invalid(
                    "用户名或密码含有冒号时无法按 主机:端口:用户名:密码 识别，请改写成 http://用户名:密码@主机:端口，并把其中的冒号写成 %3A。")
            }
            return try endpoint(scheme: scheme, authority: authority[..<fields[1].endIndex],
                                credentials: try literalCredentials(fields[2], fields[3]),
                                allowingSOCKSCredentials: allowingSOCKSCredentials)
        }
        func asURL() throws -> ProxyEndpoint {
            // The last @ ends the credentials: an @ inside them has to be written as %40.
            guard let at = authority.lastIndex(of: "@") else {
                return try endpoint(scheme: scheme, authority: authority, credentials: nil,
                                    allowingSOCKSCredentials: allowingSOCKSCredentials)
            }
            return try endpoint(scheme: scheme, authority: authority[authority.index(after: at)...],
                                credentials: try credentials(authority[..<at]),
                                allowingSOCKSCredentials: allowingSOCKSCredentials)
        }
        // A line written with a scheme is a URL, whose password may hold a colon; the provider form
        // only applies when it is not one. Without a scheme the provider form wins: read as
        // user:password@host:port it would need a password with an unencoded colon, so an @ in it
        // belongs to the user name or password.
        if explicitScheme {
            do {
                return try asURL()
            } catch {
                guard listed else { throw error }
                return try asListed()
            }
        }
        return try listed ? asListed() : asURL()
    }

    private static var invalidAddress: ProfileError {
        .invalid("代理须为主机:端口、主机:端口:用户名:密码，或以 http://、https://、socks5:// 开头；HTTP 和 HTTPS 代理可带账号密码，例如 http://用户名:密码@主机:端口。")
    }

    private static func endpoint(scheme: String, authority: Substring, credentials: (username: String, password: String)?,
                                 allowingSOCKSCredentials: Bool) throws -> ProxyEndpoint {
        let invalid = invalidAddress
        if let credentials, scheme == "socks5" {
            guard allowingSOCKSCredentials else {
                throw ProfileError.invalid("内核不支持 SOCKS5 代理的账号密码，请改用 HTTP 代理，或去掉用户名和密码。")
            }
            // RFC 1929 gives each a one-byte length.
            guard credentials.username.utf8.count <= 255, credentials.password.utf8.count <= 255 else {
                throw ProfileError.invalid("SOCKS5 代理的用户名和密码各不能超过 255 字节。")
            }
        }
        let location = "\(scheme)://\(authority)"
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.:/[]")
        guard location.unicodeScalars.allSatisfy(allowed.contains),
              let parts = URLComponents(string: location), parts.scheme == scheme,
              ["http", "https", "socks5"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              let port = parts.port, (1...65535).contains(port),
              parts.path.isEmpty || parts.path == "/" else { throw invalid }
        if host.hasPrefix("[") {
            var ip = in6_addr()
            let literal = String(host.dropFirst().dropLast())
            guard host.hasSuffix("]"), inet_pton(AF_INET6, literal, &ip) == 1 else { throw invalid }
        } else {
            let name = host.hasSuffix(".") ? String(host.dropLast()) : host
            guard name.utf8.count <= 253, name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-"
                    && !$0.contains(":") && !$0.contains("[") && !$0.contains("]")
            }), !name.isEmpty else { throw invalid }
        }
        return ProxyEndpoint(scheme: scheme, host: host, port: port,
                             username: credentials?.username, password: credentials?.password)
    }

    /// The user name and password of a `host:port:user:password` line, taken as they are.
    private static func literalCredentials(_ username: Substring, _ password: Substring) throws -> (username: String, password: String) {
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !username.isEmpty, !(username + password).unicodeScalars.contains(where: forbidden.contains) else {
            throw ProfileError.invalid("代理的用户名不能为空，也不能含有空格。")
        }
        return (String(username), String(password))
    }

    /// `user:password`, each percent-decoded; providers that sign in with a key alone leave the
    /// password empty. Only unreserved characters, sub-delimiters and percent escapes may appear as
    /// typed (RFC 3986 userinfo).
    private static func credentials(_ userInfo: Substring) throws -> (username: String, password: String) {
        let typed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~!$&'()*+,;=:%")
        let parts = userInfo.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, userInfo.unicodeScalars.allSatisfy(typed.contains),
              let username = parts[0].removingPercentEncoding, let password = parts[1].removingPercentEncoding,
              !username.isEmpty,
              // HTTP Basic authentication ends the user name at the first colon.
              !username.contains(":"),
              !(username + password).unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ProfileError.invalid(
                "代理的用户名不能为空，写成 http://用户名:密码@主机:端口；其中的 @、/、# 等特殊字符请用百分号编码，例如 @ 写成 %40。")
        }
        return (username, password)
    }

    /// Result of `smartParse`: the parsed endpoint plus whether the input explicitly specified a
    /// protocol scheme (`http://`, `https://`, `socks5://`, `socks5h://`, or a labeled protocol).
    public struct SmartParseResult: Equatable, Sendable {
        public var endpoint: ProxyEndpoint
        public var hadExplicitScheme: Bool

        public init(endpoint: ProxyEndpoint, hadExplicitScheme: Bool) {
            self.endpoint = endpoint
            self.hadExplicitScheme = hadExplicitScheme
        }
    }

    /// Forgiving parser for user-pasted proxy strings from provider dashboards and lists.
    /// Recognizes `host:port`, `host:port:user:pass` (even when `pass` contains `:`),
    /// `user:pass@host:port`, `scheme://...`, space/tab/comma/pipe-separated columns, and
    /// multi-line key-value snippets (`IP / Host / Port / Username / Password`).
    /// When the input has no explicit scheme, `defaultScheme` (`http`, `https`, or `socks5`) is used.
    public static func smartParse(_ text: String, defaultScheme: String = "http",
                                  allowingSOCKSCredentials: Bool = true) -> SmartParseResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048 else { return nil }
        let fallbackScheme = ["http", "https", "socks5"].contains(defaultScheme.lowercased())
            ? defaultScheme.lowercased() : "http"

        // 1. Multi-line key-value blocks (e.g. copied from provider dashboards).
        if let kv = parseKeyValueBlock(trimmed, fallbackScheme: fallbackScheme,
                                       allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return kv
        }

        // Pick the first non-empty, non-comment line for single-line formats.
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let line = lines.first else { return nil }

        // 2. Standard ProxyEndpoint.parse (handles URLs, host:port, host:port:user:pass, user:pass@host:port).
        let explicitScheme = line.contains("://")
        if var parsed = try? parse(line, allowingSOCKSCredentials: allowingSOCKSCredentials) {
            if !explicitScheme {
                parsed.scheme = fallbackScheme
            }
            return SmartParseResult(endpoint: parsed, hadExplicitScheme: explicitScheme)
        }

        // 3. `host:port:user:password` where the password itself contains colons.
        if let colonSplit = parseColonQuad(line, fallbackScheme: fallbackScheme,
                                           allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return colonSplit
        }

        // 4. Pipe / semicolon / tab / space / comma separated formats:
        //    `host:port|user:pass`, `host:port user:pass`, `host port user pass`, `socks5 host port user pass`.
        if let delimited = parseDelimitedLine(line, fallbackScheme: fallbackScheme,
                                              allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return delimited
        }

        return nil
    }

    private static func normalizeScheme(_ raw: String) -> String? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "http": return "http"
        case "https": return "https"
        case "socks5", "socks5h", "socks": return "socks5"
        default: return nil
        }
    }

    private static func parseColonQuad(_ line: String, fallbackScheme: String,
                                       allowingSOCKSCredentials: Bool) -> SmartParseResult? {
        var scheme = fallbackScheme
        var explicit = false
        var body = Substring(line)
        if let range = body.range(of: "://") {
            guard let normalized = normalizeScheme(String(body[..<range.lowerBound])) else { return nil }
            scheme = normalized
            explicit = true
            body = body[range.upperBound...]
        }
        let parts = body.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 4, !parts[0].hasPrefix("["), !parts[0].contains("@"),
              let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        let user = String(parts[2])
        let pass = parts[3...].joined(separator: ":")
        guard let creds = try? literalCredentials(Substring(user), Substring(pass)),
              let ep = try? endpoint(scheme: scheme, authority: Substring("\(parts[0]):\(port)"),
                                     credentials: creds, allowingSOCKSCredentials: allowingSOCKSCredentials) else {
            return nil
        }
        return SmartParseResult(endpoint: ep, hadExplicitScheme: explicit)
    }

    private static func parseDelimitedLine(_ line: String, fallbackScheme: String,
                                           allowingSOCKSCredentials: Bool) -> SmartParseResult? {
        // Handle `host:port|user:pass` or `host:port;user:pass` or `host:port user:pass`.
        let pairSeparators = CharacterSet(charactersIn: "|; \t,")
        let chunks = line.components(separatedBy: pairSeparators).filter { !$0.isEmpty }
        if chunks.count == 2 {
            // Either `host port` or `host:port user:pass`
            if let port = Int(chunks[1]), (1...65535).contains(port) {
                if let ep = try? endpoint(scheme: fallbackScheme, authority: Substring("\(chunks[0]):\(port)"),
                                          credentials: nil, allowingSOCKSCredentials: allowingSOCKSCredentials) {
                    return SmartParseResult(endpoint: ep, hadExplicitScheme: false)
                }
            }
            let left = chunks[0].split(separator: ":", omittingEmptySubsequences: false)
            let right = chunks[1].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if left.count == 2, right.count == 2,
               let port = Int(left[1]), (1...65535).contains(port),
               let creds = try? literalCredentials(right[0], right[1]),
               let ep = try? endpoint(scheme: fallbackScheme, authority: Substring("\(left[0]):\(port)"),
                                      credentials: creds, allowingSOCKSCredentials: allowingSOCKSCredentials) {
                return SmartParseResult(endpoint: ep, hadExplicitScheme: false)
            }
        }
        if chunks.count == 3, let scheme = normalizeScheme(chunks[0]),
           let port = Int(chunks[2]), (1...65535).contains(port),
           let ep = try? endpoint(scheme: scheme, authority: Substring("\(chunks[1]):\(port)"),
                                  credentials: nil, allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return SmartParseResult(endpoint: ep, hadExplicitScheme: true)
        }
        if chunks.count == 4, let port = Int(chunks[1]), (1...65535).contains(port),
           let creds = try? literalCredentials(Substring(chunks[2]), Substring(chunks[3])),
           let ep = try? endpoint(scheme: fallbackScheme, authority: Substring("\(chunks[0]):\(port)"),
                                  credentials: creds, allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return SmartParseResult(endpoint: ep, hadExplicitScheme: false)
        }
        if chunks.count == 5, let scheme = normalizeScheme(chunks[0]),
           let port = Int(chunks[2]), (1...65535).contains(port),
           let creds = try? literalCredentials(Substring(chunks[3]), Substring(chunks[4])),
           let ep = try? endpoint(scheme: scheme, authority: Substring("\(chunks[1]):\(port)"),
                                  credentials: creds, allowingSOCKSCredentials: allowingSOCKSCredentials) {
            return SmartParseResult(endpoint: ep, hadExplicitScheme: true)
        }
        return nil
    }

    private static func parseKeyValueBlock(_ text: String, fallbackScheme: String,
                                           allowingSOCKSCredentials: Bool) -> SmartParseResult? {
        let rawLines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard rawLines.count >= 2 else { return nil }

        var scheme: String?
        var host: String?
        var port: Int?
        var username: String?
        var password: String?

        for line in rawLines {
            // Split on first `:`, `：`, `=`, or `\t`
            guard let sep = line.firstIndex(where: { $0 == ":" || $0 == "：" || $0 == "=" || $0 == "\t" }) else {
                continue
            }
            let key = line[..<sep].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }

            if ["protocol", "scheme", "type", "代理类型", "协议", "代理协议"].contains(key) {
                if value.lowercased().contains("socks5") || value.lowercased().contains("socks") {
                    scheme = "socks5"
                } else if value.lowercased().contains("https") {
                    scheme = "https"
                } else if value.lowercased().contains("http") {
                    scheme = "http"
                }
            } else if ["host", "hostname", "ip", "server", "address", "proxy", "proxy address", "ip address",
                       "主机", "地址", "服务器", "ip地址", "代理地址", "代理主机"].contains(key) {
                if let parsed = try? parse(value, allowingSOCKSCredentials: allowingSOCKSCredentials) {
                    host = parsed.host
                    port = port ?? parsed.port
                    username = username ?? parsed.username
                    password = password ?? parsed.password
                    if value.contains("://") { scheme = scheme ?? parsed.scheme }
                } else {
                    host = value
                }
            } else if ["port", "端口", "端口号"].contains(key), let p = Int(value), (1...65535).contains(p) {
                port = p
            } else if ["user", "username", "login", "account", "账号", "用户名", "账户"].contains(key) {
                username = value
            } else if ["pass", "password", "pwd", "secret", "密码"].contains(key) {
                password = value
            }
        }

        guard let host, let port else { return nil }
        let chosenScheme = scheme ?? fallbackScheme
        let creds: (String, String)?
        if let username, !username.isEmpty {
            guard let validated = try? literalCredentials(Substring(username), Substring(password ?? "")) else {
                return nil
            }
            creds = validated
        } else {
            creds = nil
        }
        guard let ep = try? endpoint(scheme: chosenScheme, authority: Substring("\(host):\(port)"),
                                     credentials: creds, allowingSOCKSCredentials: allowingSOCKSCredentials) else {
            return nil
        }
        return SmartParseResult(endpoint: ep, hadExplicitScheme: scheme != nil)
    }
}

/// One or more proxies traffic passes through in order: `hops.first` is dialed directly, each
/// subsequent hop is tunnelled through the previous one, and `hops.last` is the exit.
public struct ProxyChain: Equatable, Sendable {
    public static let separator = " -> "

    public var hops: [ProxyEndpoint]

    public init(hops: [ProxyEndpoint]) {
        self.hops = hops
    }

    public var first: ProxyEndpoint { hops[0] }
    public var exit: ProxyEndpoint { hops[hops.count - 1] }
    public var isChained: Bool { hops.count > 1 }

    /// Any multi-hop chain, or a single proxy with credentials, goes through `ProxyRelay`.
    public var needsRelay: Bool { isChained || exit.needsRelay }

    /// Normalized address key for caching and receipts; identical to `exit.url` for a single proxy.
    public var key: String { hops.map(\.url).joined(separator: Self.separator) }

    /// Human-readable route without credentials.
    public var summary: String { hops.map(\.server).joined(separator: " → ") }

    /// Parses an exit proxy with zero or more transit proxies (in traffic order: first hop first).
    public static func parse(proxy: String, transitProxies: [String],
                             allowingSOCKSCredentials: Bool = true) throws -> ProxyChain? {
        let trimmedTransits = transitProxies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let exitEndpoint = try ProxyEndpoint.parse(proxy, allowingSOCKSCredentials: allowingSOCKSCredentials)
        let nonEmptyTransits = trimmedTransits.filter { !$0.isEmpty }
        guard let exitEndpoint else {
            if !nonEmptyTransits.isEmpty {
                throw ProfileError.invalid("填写前置中转代理时，必须同时填写最终出口代理地址。")
            }
            return nil
        }
        if trimmedTransits.contains(where: \.isEmpty) {
            throw ProfileError.invalid("代理链中存在空白的中转节点，请填写地址或移除该跳。")
        }
        var hops: [ProxyEndpoint] = []
        for (index, raw) in nonEmptyTransits.enumerated() {
            guard let hop = try ProxyEndpoint.parse(raw, allowingSOCKSCredentials: allowingSOCKSCredentials) else {
                throw ProfileError.invalid("第 \(index + 1) 跳中转代理地址不能为空。")
            }
            if index > 0, hop.scheme == "https" {
                throw ProfileError.invalid("第 \(index + 1) 跳代理目前支持 HTTP 和 SOCKS5，暂不支持 HTTPS 代理作为后续跳。")
            }
            hops.append(hop)
        }
        if !hops.isEmpty, exitEndpoint.scheme == "https" {
            throw ProfileError.invalid("链式代理的最终出口目前支持 HTTP 和 SOCKS5，暂不支持 HTTPS 代理作为后续跳。")
        }
        hops.append(exitEndpoint)
        guard hops.count <= 5 else {
            throw ProfileError.invalid("代理链最多支持 5 跳（4 个中转 + 1 个最终出口）。")
        }
        var seen: Set<String> = []
        for hop in hops where !seen.insert(hop.url).inserted {
            throw ProfileError.invalid("代理链不能重复使用同一个节点：\(hop.server)")
        }
        return ProxyChain(hops: hops)
    }

    /// Parses an exit proxy with an optional single transit proxy (convenience overload).
    public static func parse(proxy: String, transitProxy: String = "",
                             allowingSOCKSCredentials: Bool = true) throws -> ProxyChain? {
        let trimmed = transitProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        return try parse(proxy: proxy, transitProxies: trimmed.isEmpty ? [] : [trimmed],
                         allowingSOCKSCredentials: allowingSOCKSCredentials)
    }

    /// Combines `proxy` and optional `transitProxies` into one lookup/cache string (`proxy` alone
    /// when unchained, or `hop1 -> hop2 -> exit` when chained).
    public static func spec(proxy: String, transitProxies: [String]) -> String {
        let exitText = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
        let transits = transitProxies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !transits.isEmpty else { return exitText }
        return (transits + [exitText]).joined(separator: separator)
    }

    /// Combines `proxy` and optional single `transitProxy`.
    public static func spec(proxy: String, transitProxy: String = "") -> String {
        let trimmed = transitProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        return spec(proxy: proxy, transitProxies: trimmed.isEmpty ? [] : [trimmed])
    }

    /// Parses either a single proxy address or a `hop1 -> hop2 -> ...` chain specification.
    public static func parse(spec text: String, allowingSOCKSCredentials: Bool = true) throws -> ProxyChain? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.contains(separator) else {
            return try ProxyEndpoint.parse(trimmed, allowingSOCKSCredentials: allowingSOCKSCredentials)
                .map { ProxyChain(hops: [$0]) }
        }
        let parts = trimmed.components(separatedBy: separator)
        guard let last = parts.last else { return nil }
        return try parse(proxy: last, transitProxies: Array(parts.dropLast()),
                         allowingSOCKSCredentials: allowingSOCKSCredentials)
    }
}

/// Measured handshake/tunnel latency for one hop in a proxy chain.
public struct ProxyHopLatency: Codable, Equatable, Sendable {
    public var server: String
    public var milliseconds: Int
    public var isExit: Bool

    public init(server: String, milliseconds: Int, isExit: Bool) {
        self.server = server
        self.milliseconds = milliseconds
        self.isExit = isExit
    }
}

/// Where a Profile's traffic leaves for the internet, as reported by an IP lookup service.
public struct ProxyExit: Codable, Equatable, Sendable {
    public var ip: String
    /// ISO 3166-1 alpha-2, uppercased; empty when unknown.
    public var countryCode: String
    public var region: String
    public var city: String
    /// IANA time zone; empty when unknown.
    public var timeZone: String
    /// BCP 47 language tags, most common first; may be empty.
    public var languages: [String]
    /// Per-hop handshake latencies measured during exit lookup (in traffic order).
    public var hopLatencies: [ProxyHopLatency]?
    /// Total end-to-end exit lookup latency in milliseconds.
    public var totalLatencyMs: Int?

    public init(ip: String, countryCode: String = "", region: String = "", city: String = "",
                timeZone: String = "", languages: [String] = [],
                hopLatencies: [ProxyHopLatency]? = nil, totalLatencyMs: Int? = nil) {
        self.ip = ip
        self.countryCode = countryCode
        self.region = region
        self.city = city
        self.timeZone = timeZone
        self.languages = languages
        self.hopLatencies = hopLatencies
        self.totalLatencyMs = totalLatencyMs
    }

    /// Matches a fingerprint's time zone and language to this exit, keeping what it does not know.
    /// When `fixedLanguage` is supplied, the time zone still follows the exit IP while the browser
    /// language is pinned to `fixedLanguage` (e.g. `en-US`).
    public func apply(to fingerprint: inout FingerprintSettings, fixedLanguage: String? = nil) {
        if !timeZone.isEmpty { fingerprint.timeZone = timeZone }
        if let fixed = fixedLanguage?.trimmingCharacters(in: .whitespacesAndNewlines), !fixed.isEmpty {
            fingerprint.language = fixed
            fingerprint.languages = PreferredLanguagePreference.languageList(for: fixed)
        } else if let language = languages.first {
            fingerprint.language = language
        }
    }
}
