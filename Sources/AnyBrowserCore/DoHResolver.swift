import Darwin
import Foundation

/// Minimal RFC 8484 DNS-over-HTTPS (wireformat `application/dns-message`) resolver that sends
/// every query through the owning `ProxyRelay`'s own loopback port. Because the DoH endpoint
/// must use a literal IP host (e.g. `https://101.101.101.101/dns-query`), the DoH connection itself
/// never triggers a recursive lookup and never touches the host's or upstream proxy's default DNS.
final class DoHResolver: @unchecked Sendable {
    struct CacheEntry {
        let ip: String
        let expiresAt: Date
    }

    let endpoint: URL
    private let proxyPortProvider: @Sendable () -> Int?
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private var inFlight: [String: [((String?) -> Void)]] = [:]
    private var sharedSession: (port: Int, session: URLSession)?
    private let queue = DispatchQueue(label: "anybrowser.relay.doh", attributes: .concurrent)

    init?(urlString: String, timeout: TimeInterval = 8, proxyPortProvider: @escaping @Sendable () -> Int?) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, Self.isIPLiteral(host) else {
            return nil
        }
        self.endpoint = url
        self.timeout = max(2, min(timeout, 20))
        self.proxyPortProvider = proxyPortProvider
    }

    deinit {
        invalidate()
    }

    func invalidate() {
        lock.lock()
        let current = sharedSession
        sharedSession = nil
        lock.unlock()
        current?.session.invalidateAndCancel()
    }

    private func session(for port: Int) -> URLSession {
        lock.lock()
        if let existing = sharedSession, existing.port == port {
            lock.unlock()
            return existing.session
        }
        let old = sharedSession
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: port,
        ]
        let created = URLSession(configuration: config)
        sharedSession = (port, created)
        lock.unlock()
        old?.session.invalidateAndCancel()
        return created
    }

    static func isIPLiteral(_ host: String) -> Bool {
        let stripped = host.hasPrefix("[") && host.hasSuffix("]")
            ? String(host.dropFirst().dropLast())
            : host
        var v4 = in_addr()
        if inet_pton(AF_INET, stripped, &v4) == 1 { return true }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, stripped, &v6) == 1 { return true }
        return false
    }

    /// Resolves `host` to an IPv4 address through the proxy chain's DoH endpoint.
    /// Returns immediately from cache when fresh; coalesces concurrent lookups for the same host.
    func resolveIPv4(_ host: String, completion: @escaping @Sendable (String?) -> Void) {
        let key = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !key.isEmpty else { return completion(nil) }
        if Self.isIPLiteral(key) { return completion(key) }

        let now = Date()
        var shouldStart = false
        lock.lock()
        if let entry = cache[key], entry.expiresAt > now {
            lock.unlock()
            return completion(entry.ip)
        }
        if var waiters = inFlight[key] {
            waiters.append(completion)
            inFlight[key] = waiters
        } else {
            inFlight[key] = [completion]
            shouldStart = true
        }
        lock.unlock()

        guard shouldStart else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.performQuery(for: key)
        }
    }

    private func performQuery(for host: String) {
        guard let port = proxyPortProvider(), (1...65535).contains(port),
              let wireQuery = Self.encodeAQuery(host: host) else {
            finish(host: host, ip: nil, ttl: 0)
            return
        }

        let session = self.session(for: port)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = wireQuery
        request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request) { [weak self] data, response, _ in
            guard let self,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data, let answer = Self.decodeFirstARecord(from: data) else {
                self?.finish(host: host, ip: nil, ttl: 0)
                return
            }
            self.finish(host: host, ip: answer.ip, ttl: answer.ttl)
        }
        task.resume()
    }

    private func finish(host: String, ip: String?, ttl: Int) {
        lock.lock()
        if let ip {
            let clamped = max(60, min(ttl, 600))
            cache[host] = CacheEntry(ip: ip, expiresAt: Date().addingTimeInterval(TimeInterval(clamped)))
            if cache.count > 1024 {
                let now = Date()
                cache = cache.filter { $0.value.expiresAt > now }
            }
        }
        let waiters = inFlight.removeValue(forKey: host) ?? []
        lock.unlock()
        for waiter in waiters { waiter(ip) }
    }

    // MARK: RFC 1035 wireformat codec (A record)

    static func encodeAQuery(host: String) -> Data? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: true)
        guard !labels.isEmpty else { return nil }
        var data = Data()
        // Header: ID=0 (RFC 8484 recommends 0), Flags=0x0100 (RD=1), QDCOUNT=1, AN/NS/AR=0
        data.append(contentsOf: [0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        for label in labels {
            let bytes = Array(label.utf8)
            guard (1...63).contains(bytes.count) else { return nil }
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        data.append(0x00) // root terminator
        data.append(contentsOf: [0x00, 0x01, 0x00, 0x01]) // QTYPE=A (1), QCLASS=IN (1)
        return data
    }

    static func decodeFirstARecord(from data: Data) -> (ip: String, ttl: Int)? {
        let bytes = Array(data)
        guard bytes.count >= 12 else { return nil }
        let rcode = bytes[3] & 0x0F
        guard rcode == 0 else { return nil }
        let qdCount = (Int(bytes[4]) << 8) | Int(bytes[5])
        let anCount = (Int(bytes[6]) << 8) | Int(bytes[7])
        guard anCount > 0 else { return nil }

        var offset = 12
        for _ in 0..<qdCount {
            guard let next = skipName(in: bytes, from: offset), next + 4 <= bytes.count else { return nil }
            offset = next + 4
        }
        for _ in 0..<anCount {
            guard let next = skipName(in: bytes, from: offset), next + 10 <= bytes.count else { return nil }
            offset = next
            let type = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            let rrClass = (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            let ttl = (Int(bytes[offset + 4]) << 24) | (Int(bytes[offset + 5]) << 16)
                | (Int(bytes[offset + 6]) << 8) | Int(bytes[offset + 7])
            let rdLength = (Int(bytes[offset + 8]) << 8) | Int(bytes[offset + 9])
            offset += 10
            guard offset + rdLength <= bytes.count else { return nil }
            if type == 1, rrClass == 1, rdLength == 4 {
                let ip = "\(bytes[offset]).\(bytes[offset + 1]).\(bytes[offset + 2]).\(bytes[offset + 3])"
                return (ip, ttl)
            }
            offset += rdLength
        }
        return nil
    }

    private static func skipName(in bytes: [UInt8], from start: Int) -> Int? {
        var offset = start
        var steps = 0
        while offset < bytes.count, steps < 128 {
            let len = bytes[offset]
            if len == 0 { return offset + 1 }
            if (len & 0xC0) == 0xC0 {
                guard offset + 1 < bytes.count else { return nil }
                return offset + 2
            }
            offset += 1 + Int(len)
            steps += 1
        }
        return nil
    }
}
