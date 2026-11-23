import Darwin
import Foundation

/// Fail-closed exit protection for a Profile's proxy route: locks a single static non-CN exit IP
/// and optionally blocks private/loopback destinations through the relay.
public struct ProxyGuardSettings: Codable, Equatable, Sendable {
    /// Default lease granted to the relay on each passing check; if the app stops renewing it, the
    /// relay closes the gate automatically.
    public static let defaultLeaseSeconds: TimeInterval = 90
    /// Background recheck cadence while running and open.
    public static let checkIntervalSeconds: TimeInterval = 45

    /// When true, external traffic stays blocked until the exit IP matches `pinnedIP` and is not CN.
    public var enabled: Bool
    /// The single static exit IP allowed for this Profile; empty until the first non-CN check binds it.
    public var pinnedIP: String
    /// Unconditionally blocks mainland China or unresolved-country exits while `enabled` is true.
    public var blockMainlandChina: Bool
    /// Blocks connections to loopback, private, link-local and reserved addresses through the relay.
    public var blockPrivateNetworks: Bool

    public init(enabled: Bool = true, pinnedIP: String = "",
                blockMainlandChina: Bool = true, blockPrivateNetworks: Bool = true) {
        self.enabled = enabled
        self.pinnedIP = pinnedIP
        self.blockMainlandChina = blockMainlandChina
        self.blockPrivateNetworks = blockPrivateNetworks
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try data.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        pinnedIP = try data.decodeIfPresent(String.self, forKey: .pinnedIP) ?? ""
        blockMainlandChina = try data.decodeIfPresent(Bool.self, forKey: .blockMainlandChina) ?? true
        blockPrivateNetworks = try data.decodeIfPresent(Bool.self, forKey: .blockPrivateNetworks) ?? true
    }

    public func validated() throws -> ProxyGuardSettings {
        var result = self
        result.pinnedIP = pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.pinnedIP.isEmpty {
            guard Self.isValidPublicIP(result.pinnedIP) else {
                throw ProfileError.invalid("锁定的静态出口 IP 无效，须为公网 IPv4 或 IPv6 地址：\(result.pinnedIP)")
            }
        }
        return result
    }

    public static func isValidPublicIP(_ ip: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        let parsed = inet_pton(AF_INET, ip, &v4) == 1 || inet_pton(AF_INET6, ip, &v6) == 1
        return parsed && !PrivateAddressGuard.isBlocked(host: ip)
    }
}

/// Result of evaluating a live exit observation against a Profile's `ProxyGuardSettings`.
public enum ExitGuardDecision: Equatable, Sendable {
    /// Matches the pinned static IP (and non-CN) or guard is disabled.
    case allowed
    /// Guard is enabled, no IP is pinned yet, and this non-CN IP can be bound as the permanent anchor.
    case bindInitial(ProxyExit)
    /// Policy violated; gate must stay closed or trip immediately.
    case blocked(reason: String, isPolicyViolation: Bool)
}

/// Evaluates whether an observed exit IP is allowed to open or keep open the egress gate.
public enum ExitGuard {
    private static let mainlandTimeZones: Set<String> = [
        "Asia/Shanghai", "Asia/Chongqing", "Asia/Harbin", "Asia/Urumqi", "PRC",
    ]

    public static func isMainlandChina(_ exit: ProxyExit) -> Bool {
        let country = exit.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if country == "CN" { return true }
        if country.isEmpty, mainlandTimeZones.contains(exit.timeZone) { return true }
        return false
    }

    public static func evaluate(_ exit: ProxyExit, against settings: ProxyGuardSettings) -> ExitGuardDecision {
        guard settings.enabled else { return .allowed }
        let ip = exit.ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty else {
            return .blocked(reason: "未获取到有效出口 IP，已熔断。", isPolicyViolation: false)
        }
        if PrivateAddressGuard.isBlocked(host: ip) {
            return .blocked(reason: "检测到私网或保留出口地址（\(ip)），已熔断。", isPolicyViolation: true)
        }
        let country = exit.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if settings.blockMainlandChina {
            if isMainlandChina(exit) {
                return .blocked(reason: "检测到中国大陆出口（\(ip)），已强制熔断。", isPolicyViolation: true)
            }
            if country.isEmpty {
                return .blocked(reason: "无法确认出口国家/地区（\(ip)），为防大陆出口泄露已熔断。", isPolicyViolation: true)
            }
        }
        let pinned = settings.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if pinned.isEmpty {
            return .bindInitial(exit)
        }
        if ip != pinned {
            let place = country.isEmpty ? "" : "（\(country)）"
            return .blocked(reason: "出口 IP 已变化：锁定 \(pinned)，当前 \(ip)\(place)，已自动熔断。", isPolicyViolation: true)
        }
        return .allowed
    }
}

/// Runtime network gate status shown in the Profile editor and sidebar.
public enum ProfileGateStatus: Equatable, Sendable {
    /// Profile has no proxy or guard is disabled.
    case unprotected
    /// Waiting for initial or manual exit verification while gate is closed.
    case checking(String)
    /// Gate is open with an active lease.
    case open(ip: String, country: String, checkedAt: Date, leaseUntil: Date)
    /// User explicitly paused outbound traffic; never auto-resumes.
    case paused(reason: String)
    /// Gate tripped closed due to IP drift, CN exit, or proxy failure.
    case tripped(reason: String, observedIP: String?, nextRetryAt: Date?, policyViolation: Bool)

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    public var isClosed: Bool {
        switch self {
        case .paused, .tripped, .checking: return true
        case .unprotected, .open: return false
        }
    }
}

/// Blocks connections to loopback, private LAN, link-local, metadata, CGNAT and reserved IP ranges
/// (inspired by Claude-Cage's netguard) so web pages cannot probe host or local-network services.
public enum PrivateAddressGuard {
    public static func isBlocked(host rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        if host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return isBlockedIPv4(UInt32(bigEndian: v4.s_addr))
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            return isBlockedIPv6(bytes)
        }
        return false
    }

    private static func isBlockedIPv4(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xff
        let b = (ip >> 16) & 0xff
        let c = (ip >> 8) & 0xff
        switch a {
        case 0: return true                                // 0.0.0.0/8 unspecified
        case 10: return true                               // 10.0.0.0/8 private
        case 100 where (64...127).contains(b): return true // 100.64.0.0/10 CGNAT / Tailscale
        case 127: return true                              // 127.0.0.0/8 loopback
        case 169 where b == 254: return true               // 169.254.0.0/16 link-local & cloud metadata
        case 172 where (16...31).contains(b): return true  // 172.16.0.0/12 private
        case 192 where b == 0 && (c == 0 || c == 2): return true // 192.0.0.0/24, 192.0.2.0/24
        case 192 where b == 168: return true               // 192.168.0.0/16 private
        case 198 where b == 18 || b == 19: return true     // 198.18.0.0/15 benchmark / fake-ip
        case 198 where b == 51 && c == 100: return true    // 198.51.100.0/24 TEST-NET-2
        case 203 where b == 0 && c == 113: return true     // 203.0.113.0/24 TEST-NET-3
        case 224...255: return true                        // multicast & reserved
        default: return false
        }
    }

    private static func isBlockedIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        // :: (unspecified) and ::1 (loopback)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) { return true }
        // ::ffff:0:0/96 IPv4-mapped
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedIPv4(v4)
        }
        // ::/96 deprecated IPv4-compatible
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }
        // 64:ff9b::/96 NAT64 well-known prefix
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
            && bytes[4..<12].allSatisfy({ $0 == 0 }) {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isBlockedIPv4(v4)
        }
        // 64:ff9b:1::/48 local-use NAT64
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
            && bytes[4] == 0x00 && bytes[5] == 0x01 { return true }
        // 2002::/16 6to4
        if bytes[0] == 0x20 && bytes[1] == 0x02 {
            let v4 = (UInt32(bytes[2]) << 24) | (UInt32(bytes[3]) << 16) | (UInt32(bytes[4]) << 8) | UInt32(bytes[5])
            return isBlockedIPv4(v4)
        }
        // 2001:db8::/32 documentation, 2001::/32 Teredo
        if bytes[0] == 0x20 && bytes[1] == 0x01 {
            if bytes[2] == 0x0d && bytes[3] == 0xb8 { return true }
            if bytes[2] == 0x00 && bytes[3] == 0x00 { return true }
        }
        // 100::/64 discard
        if bytes[0] == 0x01 && bytes[1] == 0x00 && bytes[2..<8].allSatisfy({ $0 == 0 }) { return true }
        // fc00::/7 unique local, fe80::/10 link-local, fec0::/10 site-local, ff00::/8 multicast
        if (bytes[0] & 0xfe) == 0xfc { return true }
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0 { return true }
        if bytes[0] == 0xff { return true }
        return false
    }
}
