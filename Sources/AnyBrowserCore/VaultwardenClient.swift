import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Global Vaultwarden connection settings stored in `<storage>/vaultwarden-config.json`.
public struct VaultwardenConfig: Codable, Equatable, Sendable {
    public static let defaultServerURL = "http://127.0.0.1:18222"

    public var serverURL: String
    public var locale: String

    public init(
        serverURL: String = VaultwardenConfig.defaultServerURL,
        locale: String = "zh-CN"
    ) {
        self.serverURL = serverURL
        self.locale = locale
    }

    public var normalizedServerURL: URL {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           url.host != nil {
            return url
        }
        return URL(string: Self.defaultServerURL)!
    }

    public static func load(in storage: URL) -> VaultwardenConfig {
        let url = fileURL(in: storage)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(VaultwardenConfig.self, from: data) {
            return decoded
        }
        return VaultwardenConfig()
    }

    public static func save(_ config: VaultwardenConfig, in storage: URL) throws {
        var clean = config
        clean.serverURL = clean.normalizedServerURL.absoluteString
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(clean)
        try PrivateFile.update(data, at: fileURL(in: storage), stagingIn: storage,
                               failure: "无法保存 Vaultwarden 配置。")
    }

    public static func fileURL(in storage: URL) -> URL {
        storage.appendingPathComponent("vaultwarden-config.json")
    }
}

/// Per-Profile Bitwarden account metadata stored inside AnyBrowser's own storage directory.
/// Master passwords are never written here; they live in macOS Keychain indexed by Profile UUID.
public struct VaultwardenAccountRecord: Codable, Equatable, Sendable {
    public var email: String
    public var name: String
    public var userId: String?
    public var createdAt: String

    public init(email: String, name: String, userId: String? = nil, createdAt: String) {
        self.email = email
        self.name = name
        self.userId = userId
        self.createdAt = createdAt
    }
}

/// Stores Profile UUID → Vaultwarden account metadata in `<storage>/vaultwarden-accounts.json`
/// and master passwords in macOS Keychain (with an isolated in-memory store for unit tests).
public enum VaultwardenAccountStore {
    private static let keychainService = "com.anybrowser.vaultwarden"
    private static let unifiedPasswordAccount = "__unified_master_password__"
    private static let tunnelTokenAccount = "__cf_tunnel_token__"
    private static let testLock = NSLock()
    private static var testPasswords: [String: String] = [:]

    public static func tunnelToken(in storage: URL) -> String? {
        if let existing = readKeychainPassword(account: tunnelTokenAccount, in: storage), !existing.isEmpty {
            return existing
        }
        // One-time read-only migration from legacy .tunnel.env if present
        guard usesRealKeychain(for: storage) else { return nil }
        let legacyBase = ProcessInfo.processInfo.environment["ANYBROWSER_VAULTWARDEN_DIR"]
            ?? "/Users/tjs/Documents/vault-lab/experiments/vaultwarden"
        let envURL = URL(fileURLWithPath: legacyBase, isDirectory: true).appendingPathComponent(".tunnel.env")
        guard let raw = try? String(contentsOf: envURL, encoding: .utf8) else { return nil }
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("VW_CF_TUNNEL_TOKEN=") {
                let value = String(trimmed.dropFirst("VW_CF_TUNNEL_TOKEN=".count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if !value.isEmpty {
                    try? saveTunnelToken(value, in: storage)
                    return value
                }
            }
        }
        return nil
    }

    public static func saveTunnelToken(_ token: String, in storage: URL) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deleteKeychainPassword(account: tunnelTokenAccount, in: storage)
            return
        }
        try writeKeychainPassword(trimmed, account: tunnelTokenAccount, in: storage)
    }

    public static func deleteTunnelToken(in storage: URL) {
        deleteKeychainPassword(account: tunnelTokenAccount, in: storage)
    }

    public static func unifiedPassword(in storage: URL) -> String? {
        readKeychainPassword(account: unifiedPasswordAccount, in: storage)
    }

    public static func saveUnifiedPassword(_ password: String, in storage: URL) throws {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deleteUnifiedPassword(in: storage)
            return
        }
        try writeKeychainPassword(trimmed, account: unifiedPasswordAccount, in: storage)
    }

    public static func deleteUnifiedPassword(in storage: URL) {
        deleteKeychainPassword(account: unifiedPasswordAccount, in: storage)
    }

    public static func fileURL(in storage: URL) -> URL {
        storage.appendingPathComponent("vaultwarden-accounts.json")
    }

    public static func loadAll(in storage: URL) -> [String: VaultwardenAccountRecord] {
        guard let data = try? Data(contentsOf: fileURL(in: storage)),
              let map = try? JSONDecoder().decode([String: VaultwardenAccountRecord].self, from: data) else {
            return [:]
        }
        return map
    }

    public static func record(for profileID: UUID, in storage: URL) -> VaultwardenAccountRecord? {
        let key = profileID.uuidString.lowercased()
        if let existing = loadAll(in: storage)[key] {
            return existing
        }
        return importLegacyMappingIfPresent(for: profileID, in: storage)
    }

    public static func save(_ record: VaultwardenAccountRecord, password: String?,
                            for profileID: UUID, in storage: URL) throws {
        let key = profileID.uuidString.lowercased()
        var all = loadAll(in: storage)
        all[key] = record
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(all)
        try PrivateFile.update(data, at: fileURL(in: storage), stagingIn: storage,
                               failure: "无法保存 Profile 的 Bitwarden 账号映射。")
        if let password, !password.isEmpty {
            try savePassword(password, for: profileID, in: storage)
        }
    }

    public static func remove(for profileID: UUID, in storage: URL) {
        let key = profileID.uuidString.lowercased()
        var all = loadAll(in: storage)
        if all.removeValue(forKey: key) != nil {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(all) {
                try? PrivateFile.update(data, at: fileURL(in: storage), stagingIn: storage, failure: "")
            }
        }
        deletePassword(for: profileID, in: storage)
    }

    public static func password(for profileID: UUID, in storage: URL) -> String? {
        let account = profileID.uuidString.lowercased()
        if let perProfile = readKeychainPassword(account: account, in: storage), !perProfile.isEmpty {
            return perProfile
        }
        return unifiedPassword(in: storage)
    }

    public static func savePassword(_ password: String, for profileID: UUID, in storage: URL) throws {
        try writeKeychainPassword(password, account: profileID.uuidString.lowercased(), in: storage)
    }

    public static func deletePassword(for profileID: UUID, in storage: URL) {
        deleteKeychainPassword(account: profileID.uuidString.lowercased(), in: storage)
    }

    private static func readKeychainPassword(account: String, in storage: URL) -> String? {
        if !usesRealKeychain(for: storage) {
            testLock.lock()
            defer { testLock.unlock() }
            return testPasswords["\(storage.path)::\(account)"]
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychainPassword(_ password: String, account: String, in storage: URL) throws {
        if !usesRealKeychain(for: storage) {
            testLock.lock()
            testPasswords["\(storage.path)::\(account)"] = password
            testLock.unlock()
            return
        }
        let encoded = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = encoded
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw ProfileError.invalid("无法将 Bitwarden 主密码写入 macOS 钥匙串（状态码 \(addStatus)）。")
            }
        } else if updateStatus != errSecSuccess {
            throw ProfileError.invalid("无法更新 macOS 钥匙串中的 Bitwarden 主密码（状态码 \(updateStatus)）。")
        }
    }

    private static func deleteKeychainPassword(account: String, in storage: URL) {
        if !usesRealKeychain(for: storage) {
            testLock.lock()
            testPasswords.removeValue(forKey: "\(storage.path)::\(account)")
            testLock.unlock()
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func usesRealKeychain(for storage: URL) -> Bool {
        storage.path.contains("/Library/Application Support/AnyBrowser")
    }

    // MARK: - One-time read-only migration from legacy vault-lab profiles-map.json

    private struct LegacyEntry: Decodable {
        var email: String?
        var profileName: String?
        var userId: String?
        var credFile: String?
        var seededAt: String?
    }

    /// Imports any remaining entries from legacy `profiles-map.json` into AnyBrowser's own store + Keychain.
    @discardableResult
    public static func importAllLegacyMappingsIfPresent(in storage: URL) -> Int {
        guard usesRealKeychain(for: storage) else { return 0 }
        let legacyBase = ProcessInfo.processInfo.environment["ANYBROWSER_VAULTWARDEN_DIR"]
            ?? "/Users/tjs/Documents/vault-lab/experiments/vaultwarden"
        let legacyMapURL = URL(fileURLWithPath: legacyBase, isDirectory: true)
            .appendingPathComponent("vw-data/device-accounts/profiles-map.json")
        guard let data = try? Data(contentsOf: legacyMapURL),
              let map = try? JSONDecoder().decode([String: LegacyEntry].self, from: data) else {
            return 0
        }
        var imported = 0
        for (rawID, _) in map {
            guard let uuid = UUID(uuidString: rawID) else { continue }
            if loadAll(in: storage)[uuid.uuidString.lowercased()] == nil,
               importLegacyMappingIfPresent(for: uuid, in: storage) != nil {
                imported += 1
            }
        }
        return imported
    }

    private static func importLegacyMappingIfPresent(for profileID: UUID, in storage: URL) -> VaultwardenAccountRecord? {
        guard usesRealKeychain(for: storage) else { return nil }
        let legacyBase = ProcessInfo.processInfo.environment["ANYBROWSER_VAULTWARDEN_DIR"]
            ?? "/Users/tjs/Documents/vault-lab/experiments/vaultwarden"
        let legacyMapURL = URL(fileURLWithPath: legacyBase, isDirectory: true)
            .appendingPathComponent("vw-data/device-accounts/profiles-map.json")
        guard let data = try? Data(contentsOf: legacyMapURL),
              let map = try? JSONDecoder().decode([String: LegacyEntry].self, from: data),
              let entry = map[profileID.uuidString.lowercased()],
              let email = entry.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else {
            return nil
        }

        var importedPassword: String?
        if let credPath = entry.credFile,
           let raw = try? String(contentsOfFile: credPath, encoding: .utf8) {
            for line in raw.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("PASSWORD=") {
                    let value = String(line.dropFirst("PASSWORD=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { importedPassword = value }
                }
            }
        }

        let record = VaultwardenAccountRecord(
            email: email.lowercased(),
            name: entry.profileName ?? email.components(separatedBy: "@").first ?? "Profile",
            userId: entry.userId,
            createdAt: entry.seededAt ?? ISO8601DateFormatter().string(from: Date())
        )
        try? save(record, password: importedPassword, for: profileID, in: storage)
        return record
    }
}

/// Pure Swift Vaultwarden HTTP client supporting standard Bitwarden E2EE account registration.
/// Replaces the external `create-device-account.sh` + `bw-register.mjs` Node.js chain.
public enum VaultwardenClient {
    public struct ServerConfig: Sendable {
        public var disableUserRegistration: Bool
        public var publicVaultURL: String?
    }

    public static func fetchServerConfig(serverURL: URL) async throws -> ServerConfig {
        let url = serverURL.appendingPathComponent("api/config")
        let (data, response) = try await performRequest(URLRequest(url: url, timeoutInterval: 5))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProfileError.invalid("无法读取 Vaultwarden 服务配置（\(serverURL.absoluteString)）。")
        }
        let settings = json["settings"] as? [String: Any]
        let disableReg = settings?["disableUserRegistration"] as? Bool ?? false
        let env = json["environment"] as? [String: Any]
        let vaultURL = env?["vault"] as? String
        return ServerConfig(disableUserRegistration: disableReg, publicVaultURL: vaultURL)
    }

    /// Registers a brand-new isolated Bitwarden account directly over HTTP using standard E2EE crypto
    /// (PBKDF2-SHA256 600,000 rounds + HKDF-SHA256 + AES-256-CBC/HMAC-SHA256 + RSA-2048).
    public static func registerAccount(
        serverURL: URL,
        email: String,
        name: String,
        password: String
    ) async throws -> VaultwardenAccountRecord {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw ProfileError.invalid("邮箱和主密码不能为空。")
        }

        let kdfType = 0
        let kdfIterations = 600_000

        // 1. Derive MasterKey, MasterPasswordHash, and HKDF stretched encryption/MAC keys
        let masterKey = try pbkdf2SHA256(
            password: Data(password.utf8),
            salt: Data(normalizedEmail.utf8),
            iterations: kdfIterations,
            keyLength: 32
        )
        let masterPasswordHash = try pbkdf2SHA256(
            password: masterKey,
            salt: Data(password.utf8),
            iterations: 1,
            keyLength: 32
        ).base64EncodedString()
        let stretchedEncKey = hkdfExpandSHA256(prk: masterKey, info: Data("enc".utf8))
        let stretchedMacKey = hkdfExpandSHA256(prk: masterKey, info: Data("mac".utf8))

        // 2. Generate 64-byte UserKey (32 enc + 32 mac) & RSA-2048 keypair
        let userKey = try randomBytes(count: 64)
        let userSymmetricKey = try encryptType2(
            plaintext: userKey,
            encKey: userKeySlice(stretchedEncKey),
            macKey: userKeySlice(stretchedMacKey)
        )
        let (publicSPKI, privatePKCS8) = try generateRSA2048KeyPairDER()
        let encryptedPrivateKey = try encryptType2(
            plaintext: privatePKCS8,
            encKey: Data(userKey.prefix(32)),
            macKey: Data(userKey.suffix(32))
        )

        // 3. Request verification token (returned directly by Vaultwarden when SMTP verify is disabled)
        let sendURL = serverURL.appendingPathComponent("identity/accounts/register/send-verification-email")
        let sendBody: [String: Any] = [
            "email": normalizedEmail,
            "name": name,
            "receiveMarketingEmails": false,
        ]
        let (sendData, sendResp) = try await postJSON(url: sendURL, body: sendBody)
        let sendStatus = (sendResp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(sendStatus) else {
            let msg = String(decoding: sendData, as: UTF8.self)
            if sendStatus == 400 || sendStatus == 403 || msg.localizedCaseInsensitiveContains("registration") {
                throw ProfileError.invalid("Vaultwarden 当前关闭了新账号注册（SIGNUPS_ALLOWED=false）。请临时开启本地注册，或在此卡片手动绑定已有账号。")
            }
            throw ProfileError.invalid("请求注册令牌失败（HTTP \(sendStatus)）：\(msg.prefix(160))")
        }

        let verificationToken: String
        if let decoded = try? JSONDecoder().decode(String.self, from: sendData), !decoded.isEmpty {
            verificationToken = decoded
        } else {
            let raw = String(decoding: sendData, as: UTF8.self)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            guard !raw.isEmpty else {
                throw ProfileError.invalid("Vaultwarden 未返回注册校验令牌（可能开启了邮件验证）。")
            }
            verificationToken = raw
        }

        // 4. Finish registration
        let finishURL = serverURL.appendingPathComponent("identity/accounts/register/finish")
        let finishBody: [String: Any] = [
            "email": normalizedEmail,
            "name": name,
            "masterPasswordHash": masterPasswordHash,
            "masterPasswordHint": "",
            "emailVerificationToken": verificationToken,
            "kdf": kdfType,
            "kdfIterations": kdfIterations,
            "userSymmetricKey": userSymmetricKey,
            "userAsymmetricKeys": [
                "publicKey": publicSPKI.base64EncodedString(),
                "encryptedPrivateKey": encryptedPrivateKey,
            ],
        ]
        let (finishData, finishResp) = try await postJSON(url: finishURL, body: finishBody)
        let finishStatus = (finishResp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(finishStatus) else {
            let msg = String(decoding: finishData, as: UTF8.self)
            throw ProfileError.invalid("Vaultwarden 创建账号失败（HTTP \(finishStatus)）：\(msg.prefix(160))")
        }

        return VaultwardenAccountRecord(
            email: normalizedEmail,
            name: name,
            userId: nil,
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
    }

    /// Rotates an existing Vaultwarden account's master password losslessly (re-wraps the same
    /// UserKey so all saved passwords, TOTP secrets, and Passkeys remain 100% intact).
    /// Returns `true` if rotated, `false` if the account already uses `newPassword`.
    public static func changeMasterPassword(
        serverURL: URL,
        email: String,
        oldPassword: String,
        newPassword: String
    ) async throws -> Bool {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !newPassword.isEmpty else {
            throw ProfileError.invalid("邮箱或新主密码不能为空。")
        }

        // 1. Fetch KDF params via /identity/accounts/prelogin
        let preloginURL = serverURL.appendingPathComponent("identity/accounts/prelogin")
        let (preData, preResp) = try await postJSON(url: preloginURL, body: ["email": normalizedEmail])
        guard (200...299).contains((preResp as? HTTPURLResponse)?.statusCode ?? 0),
              let preJSON = try? JSONSerialization.jsonObject(with: preData) as? [String: Any] else {
            throw ProfileError.invalid("无法获取账号 \(normalizedEmail) 的 KDF 参数。")
        }
        let kdfType = (preJSON["kdf"] as? Int) ?? (preJSON["Kdf"] as? Int) ?? 0
        let kdfIterations = (preJSON["kdfIterations"] as? Int) ?? (preJSON["KdfIterations"] as? Int) ?? 600_000
        guard kdfType == 0 else {
            throw ProfileError.invalid("暂不支持非 PBKDF2 的 KDF 类型（\(kdfType)）。")
        }

        // 2. Check if account already authenticates with `newPassword`
        let newMasterKey = try pbkdf2SHA256(
            password: Data(newPassword.utf8),
            salt: Data(normalizedEmail.utf8),
            iterations: kdfIterations,
            keyLength: 32
        )
        let newMasterPasswordHash = try pbkdf2SHA256(
            password: newMasterKey,
            salt: Data(newPassword.utf8),
            iterations: 1,
            keyLength: 32
        ).base64EncodedString()

        if (try? await requestToken(serverURL: serverURL, email: normalizedEmail, masterPasswordHash: newMasterPasswordHash)) != nil {
            return false
        }

        guard !oldPassword.isEmpty else {
            throw ProfileError.invalid("账号 \(normalizedEmail) 缺少旧密码，无法自动改密。")
        }

        // 3. Authenticate with `oldPassword` and unwrap existing 64-byte UserKey
        let oldMasterKey = try pbkdf2SHA256(
            password: Data(oldPassword.utf8),
            salt: Data(normalizedEmail.utf8),
            iterations: kdfIterations,
            keyLength: 32
        )
        let oldMasterPasswordHash = try pbkdf2SHA256(
            password: oldMasterKey,
            salt: Data(oldPassword.utf8),
            iterations: 1,
            keyLength: 32
        ).base64EncodedString()

        let token = try await requestToken(serverURL: serverURL, email: normalizedEmail, masterPasswordHash: oldMasterPasswordHash)
        let oldEncKey = hkdfExpandSHA256(prk: oldMasterKey, info: Data("enc".utf8))
        let oldMacKey = hkdfExpandSHA256(prk: oldMasterKey, info: Data("mac".utf8))
        let userKey = try decryptType2(cipherString: token.encUserKey, encKey: oldEncKey, macKey: oldMacKey)

        // 4. Re-wrap the exact same UserKey with `newMasterKey`
        let newEncKey = hkdfExpandSHA256(prk: newMasterKey, info: Data("enc".utf8))
        let newMacKey = hkdfExpandSHA256(prk: newMasterKey, info: Data("mac".utf8))
        let newEncUserKey = try encryptType2(plaintext: userKey, encKey: newEncKey, macKey: newMacKey)

        // 5. Submit POST /api/accounts/password
        let changeURL = serverURL.appendingPathComponent("api/accounts/password")
        var request = URLRequest(url: changeURL, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "masterPasswordHash": oldMasterPasswordHash,
            "newMasterPasswordHash": newMasterPasswordHash,
            "key": newEncUserKey,
        ])
        let (respData, resp) = try await performRequest(request)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let msg = String(decoding: respData, as: UTF8.self)
            throw ProfileError.invalid("修改 \(normalizedEmail) 主密码失败（HTTP \(status)）：\(msg.prefix(120))")
        }
        return true
    }

    private static func requestToken(
        serverURL: URL,
        email: String,
        masterPasswordHash: String
    ) async throws -> (accessToken: String, encUserKey: String) {
        let tokenURL = serverURL.appendingPathComponent("identity/connect/token")
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "scope", value: "api"),
            URLQueryItem(name: "client_id", value: "web"),
            URLQueryItem(name: "deviceType", value: "9"),
            URLQueryItem(name: "deviceIdentifier", value: UUID().uuidString.lowercased()),
            URLQueryItem(name: "deviceName", value: "anybrowser"),
            URLQueryItem(name: "grant_type", value: "password"),
            URLQueryItem(name: "username", value: email),
            URLQueryItem(name: "password", value: masterPasswordHash),
        ]
        var request = URLRequest(url: tokenURL, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((comps.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await performRequest(request)
        guard (200...299).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              let encUserKey = json["Key"] as? String else {
            throw ProfileError.invalid("账号 \(email) 登录认证失败。")
        }
        return (accessToken, encUserKey)
    }

    private static func decryptType2(cipherString: String, encKey: Data, macKey: Data) throws -> Data {
        guard cipherString.hasPrefix("2.") else {
            throw ProfileError.invalid("不支持的 Bitwarden 密文格式。")
        }
        let parts = cipherString.dropFirst(2).split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let iv = Data(base64Encoded: String(parts[0])),
              let ciphertext = Data(base64Encoded: String(parts[1])),
              let mac = Data(base64Encoded: String(parts[2])) else {
            throw ProfileError.invalid("无法解析 Bitwarden 密文结构。")
        }
        var expected = HMAC<SHA256>(key: SymmetricKey(data: macKey))
        expected.update(data: iv)
        expected.update(data: ciphertext)
        guard Data(expected.finalize()) == mac else {
            throw ProfileError.invalid("Bitwarden 密钥 MAC 校验失败（旧密码可能不匹配）。")
        }
        let bufferSize = ciphertext.count + kCCBlockSizeAES128
        var outBuffer = Data(count: bufferSize)
        var outLength = 0
        let status = outBuffer.withUnsafeMutableBytes { outPtr in
            ciphertext.withUnsafeBytes { inPtr in
                encKey.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            encKey.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            ciphertext.count,
                            outPtr.baseAddress,
                            bufferSize,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw ProfileError.invalid("AES-256-CBC 解密 UserKey 失败。")
        }
        return outBuffer.prefix(outLength)
    }

    /// Generates a deterministic-looking, collision-resistant isolated email & display name for a Profile.
    public static func makeAccountIdentity(for profile: BrowserProfile) -> (email: String, displayName: String) {
        let shortID = String(profile.id.uuidString.lowercased().prefix(8))
        let trimmed = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "Profile \(shortID.prefix(4))" : trimmed
        return ("p-\(shortID)@vw.local", display)
    }

    /// Generates a 20-character high-entropy random master password.
    public static func generateRandomPassword(length: Int = 20) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789")
        guard let bytes = try? randomBytes(count: length) else {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    // MARK: - Crypto helpers (Bitwarden Type-2 CipherString + DER wrapping)

    private static func userKeySlice(_ data: Data) -> Data { data }

    private static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, keyLength: Int) throws -> Data {
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { derivedPtr in
            password.withUnsafeBytes { passPtr in
                salt.withUnsafeBytes { saltPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr.bindMemory(to: Int8.self).baseAddress,
                        password.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw ProfileError.invalid("PBKDF2 密钥派生失败。")
        }
        return derived
    }

    private static func hkdfExpandSHA256(prk: Data, info: Data) -> Data {
        let key = SymmetricKey(data: prk)
        var hmac = HMAC<SHA256>(key: key)
        hmac.update(data: info)
        hmac.update(data: Data([0x01]))
        return Data(hmac.finalize())
    }

    private static func encryptType2(plaintext: Data, encKey: Data, macKey: Data) throws -> String {
        let iv = try randomBytes(count: kCCBlockSizeAES128)
        let bufferSize = plaintext.count + kCCBlockSizeAES128
        var outBuffer = Data(count: bufferSize)
        var outLength = 0
        let status = outBuffer.withUnsafeMutableBytes { outPtr in
            plaintext.withUnsafeBytes { inPtr in
                encKey.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            encKey.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            plaintext.count,
                            outPtr.baseAddress,
                            bufferSize,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw ProfileError.invalid("AES-256-CBC 加密失败。")
        }
        let ciphertext = outBuffer.prefix(outLength)
        var mac = HMAC<SHA256>(key: SymmetricKey(data: macKey))
        mac.update(data: iv)
        mac.update(data: ciphertext)
        let macData = Data(mac.finalize())
        return "2.\(iv.base64EncodedString())|\(ciphertext.base64EncodedString())|\(macData.base64EncodedString())"
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw ProfileError.invalid("无法生成安全随机数。")
        }
        return bytes
    }

    /// Generates an RSA-2048 keypair and wraps raw PKCS#1 blobs into standard SPKI & PKCS#8 DER.
    private static func generateRSA2048KeyPairDER() throws -> (spki: Data, pkcs8: Data) {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw ProfileError.invalid("无法生成 RSA-2048 密钥对。")
        }
        guard let rawPub = SecKeyCopyExternalRepresentation(publicKey, &error) as Data?,
              let rawPriv = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            throw ProfileError.invalid("无法导出 RSA-2048 密钥。")
        }
        let rsaAlgID = Data([
            0x30, 0x0D,
            0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01,
            0x05, 0x00,
        ])
        // SPKI = SEQUENCE { rsaAlgID, BIT STRING (0x00 || rawPub) }
        var bitStringPayload = Data([0x00])
        bitStringPayload.append(rawPub)
        let spki = derWrap(tag: 0x30, content: rsaAlgID + derWrap(tag: 0x03, content: bitStringPayload))

        // PKCS#8 = SEQUENCE { INTEGER 0, rsaAlgID, OCTET STRING (rawPriv) }
        let version0 = Data([0x02, 0x01, 0x00])
        let pkcs8 = derWrap(tag: 0x30, content: version0 + rsaAlgID + derWrap(tag: 0x04, content: rawPriv))
        return (spki, pkcs8)
    }

    private static func derWrap(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        let len = content.count
        if len < 0x80 {
            out.append(UInt8(len))
        } else if len <= 0xFF {
            out.append(0x81)
            out.append(UInt8(len))
        } else if len <= 0xFFFF {
            out.append(0x82)
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
        } else {
            out.append(0x83)
            out.append(UInt8((len >> 16) & 0xFF))
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
        }
        out.append(content)
        return out
    }

    // MARK: - HTTP helpers (never uses system proxy for loopback/direct Vaultwarden)

    private static func postJSON(url: URL, body: [String: Any]) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await performRequest(request)
    }

    private static func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }
}
