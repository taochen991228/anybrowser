import Darwin
import Foundation

/// Health, optional sync-gate, and pure-Swift Bitwarden patch status.
public struct VaultwardenStatus: Equatable, Sendable {
    public enum SyncGate: Equatable, Sendable {
        case unavailable
        case closed
        case open(remainingSeconds: Int)

        public var isOpen: Bool {
            if case .open = self { return true }
            return false
        }

        public var isAvailable: Bool {
            if case .unavailable = self { return false }
            return true
        }
    }

    public enum Fido2PatchState: Equatable, Sendable {
        case patched
        case unpatched
        case extensionMissing
    }

    public var isVaultwardenOnline: Bool
    public var isCaddyOnline: Bool
    public var syncGate: SyncGate
    public var fido2PatchState: Fido2PatchState
    public var managedLoginPatched: Bool
    public var webVaultURL: URL

    public static let offline = VaultwardenStatus(
        isVaultwardenOnline: false,
        isCaddyOnline: false,
        syncGate: .unavailable,
        fido2PatchState: .extensionMissing,
        managedLoginPatched: false,
        webVaultURL: URL(string: VaultwardenConfig.defaultServerURL)!
    )
}

/// Bitwarden account binding and extension storage status for a single Profile.
public struct ProfileBitwardenInfo: Equatable, Sendable {
    public var isBitwardenEnabled: Bool
    public var hasExtensionStorage: Bool
    public var hasPendingManagedConfig: Bool
    public var hasSavedPassword: Bool
    public var email: String?
    public var userId: String?
    public var seededAt: String?

    public var isSeeded: Bool {
        (hasExtensionStorage || hasPendingManagedConfig) && email != nil
    }
}

/// Decoupled Vaultwarden & Bitwarden integration service.
/// Reads configuration from `<storage>/vaultwarden-config.json`, manages accounts in
/// `<storage>/vaultwarden-accounts.json` + macOS Keychain, and patches Bitwarden in pure Swift.
public enum VaultwardenService {
    public static let webVaultURL = URL(string: VaultwardenConfig.defaultServerURL)!
    public static let fido2PatchMarker = BitwardenPatcher.fido2Marker

    /// Optional legacy directory checked ONLY if user has not configured custom sync-gate commands.
    private static var legacyBaseDirectory: URL? {
        let path = ProcessInfo.processInfo.environment["ANYBROWSER_VAULTWARDEN_DIR"]
            ?? "/Users/tjs/Documents/vault-lab/experiments/vaultwarden"
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public static func serverURL(in storage: URL?) -> URL {
        guard let storage else { return webVaultURL }
        return VaultwardenConfig.load(in: storage).normalizedServerURL
    }

    /// Probes Vaultwarden HTTP `/alive`, Bitwarden patch state, and optional sync gate status.
    public static func checkStatus(storage: URL?) async -> VaultwardenStatus {
        let config = storage.map { VaultwardenConfig.load(in: $0) } ?? VaultwardenConfig()
        let url = config.normalizedServerURL
        let online = await probeAlive(serverURL: url)
        let gate = readSyncGateState(config: config)
        let patch = checkPatchState(storage: storage)
        let fido2State: VaultwardenStatus.Fido2PatchState
        if !patch.extensionPresent {
            fido2State = .extensionMissing
        } else if patch.fido2Patched {
            fido2State = .patched
        } else {
            fido2State = .unpatched
        }
        return VaultwardenStatus(
            isVaultwardenOnline: online,
            isCaddyOnline: online,
            syncGate: gate,
            fido2PatchState: fido2State,
            managedLoginPatched: patch.managedLoginPatched,
            webVaultURL: url
        )
    }

    public static func checkPatchState(storage: URL?) -> BitwardenPatcher.PatchStatus {
        guard let storage else {
            return BitwardenPatcher.PatchStatus(fido2Patched: false, managedLoginPatched: false, extensionPresent: false)
        }
        let extDir = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage)
        return BitwardenPatcher.status(in: extDir)
    }

    /// Returns the Profile's Bitwarden account binding (from AnyBrowser's own store + Keychain).
    public static func profileInfo(profile: BrowserProfile, storage: URL) -> ProfileBitwardenInfo {
        let enabled = profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName)
        let profileDir = storage
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        let extStorage = profileDir
            .appendingPathComponent("Default", isDirectory: true)
            .appendingPathComponent("Local Extension Settings", isDirectory: true)
            .appendingPathComponent(SharedExtensions.bitwardenExtensionID, isDirectory: true)
        let hasStorage = FileManager.default.fileExists(atPath: extStorage.path)

        let managedURL = BitwardenInstall.directory(in: storage, for: profile.id)
            .appendingPathComponent(BitwardenInstall.managedConfigFile)
        let hasPending = FileManager.default.fileExists(atPath: managedURL.path)

        let record = VaultwardenAccountStore.record(for: profile.id, in: storage)
        let hasPw = VaultwardenAccountStore.password(for: profile.id, in: storage) != nil

        return ProfileBitwardenInfo(
            isBitwardenEnabled: enabled,
            hasExtensionStorage: hasStorage,
            hasPendingManagedConfig: hasPending,
            hasSavedPassword: hasPw,
            email: record?.email,
            userId: record?.userId,
            seededAt: record?.createdAt
        )
    }

    /// Binds an existing Vaultwarden email + password to this Profile and prepares `managed-config.json`
    /// so the Bitwarden extension automatically signs in and unlocks on next launch.
    public static func bindAccount(
        email: String,
        password: String,
        for profile: BrowserProfile,
        storage: URL,
        resetStorage: Bool = true
    ) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanEmail.isEmpty, cleanEmail.contains("@") else {
            throw ProfileError.invalid("请输入有效的 Vaultwarden 账号邮箱。")
        }
        guard !password.isEmpty else {
            throw ProfileError.invalid("请输入该账号的主密码。")
        }
        let record = VaultwardenAccountRecord(
            email: cleanEmail,
            name: profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? cleanEmail.components(separatedBy: "@").first ?? "Profile"
                : profile.name,
            userId: nil,
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
        try VaultwardenAccountStore.save(record, password: password, for: profile.id, in: storage)

        let userDataDir = storage
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        await BitwardenInstall.prepare(
            for: profile,
            in: storage,
            userDataDirectory: userDataDir,
            forceResetStorage: resetStorage
        )
    }

    /// Provisions (if needed) and prepares `managed-config.json` for this Profile in pure Swift.
    /// Zero LevelDB writes, zero external Bash/Node scripts.
    public static func reseedProfile(profile: BrowserProfile, storage: URL, force: Bool) async throws -> String {
        let config = VaultwardenConfig.load(in: storage)
        let serverURL = config.normalizedServerURL

        if VaultwardenAccountStore.record(for: profile.id, in: storage) == nil
            || VaultwardenAccountStore.password(for: profile.id, in: storage) == nil {
            let identity = VaultwardenClient.makeAccountIdentity(for: profile)
            let password = VaultwardenClient.generateRandomPassword()
            let record = try await VaultwardenClient.registerAccount(
                serverURL: serverURL,
                email: identity.email,
                name: identity.displayName,
                password: password
            )
            try VaultwardenAccountStore.save(record, password: password, for: profile.id, in: storage)
        }

        let userDataDir = storage
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        await BitwardenInstall.prepare(
            for: profile,
            in: storage,
            userDataDirectory: userDataDir,
            forceResetStorage: force
        )
        return "已准备好自动登录配置，启动此 Profile 后 Bitwarden 将自动登录并解锁。"
    }

    /// Applies both pure-Swift patches (FIDO2 silent confirm + managed-config auto-login)
    /// to the shared Bitwarden extension. Zero Node.js dependency.
    @discardableResult
    public static func applyFido2SilentPatch(storage: URL) async throws -> String {
        let extDir = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage)
        _ = try BitwardenPatcher.patchIfNeeded(in: extDir)
        return "已为共享 Bitwarden 扩展应用 FIDO2 无感补丁与托管自动登录补丁。"
    }

    /// Opens the optional external sync gate (for mobile sync) using configured or detected command.
    public static func openSyncGate(minutes: Int = 2, storage: URL? = nil) async throws -> String {
        let config = storage.map { VaultwardenConfig.load(in: $0) } ?? VaultwardenConfig()
        let custom = config.syncGateOpenCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return try await runShellCommand(custom, timeout: 20)
        }
        guard let legacy = legacyBaseDirectory else {
            throw ProfileError.invalid("未配置外部同步闸门命令。")
        }
        let script = legacy.appendingPathComponent("scripts/gate-open.sh").path
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw ProfileError.invalid("未找到开闸脚本：\(script)")
        }
        return try await runProcess(arguments: ["bash", script, String(max(1, min(minutes, 15)))], timeout: 20)
    }

    /// Closes the optional external sync gate.
    public static func closeSyncGate(storage: URL? = nil) async throws -> String {
        let config = storage.map { VaultwardenConfig.load(in: $0) } ?? VaultwardenConfig()
        let custom = config.syncGateCloseCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return try await runShellCommand(custom, timeout: 20)
        }
        guard let legacy = legacyBaseDirectory else {
            throw ProfileError.invalid("未配置外部同步闸门命令。")
        }
        let script = legacy.appendingPathComponent("scripts/gate-close.sh").path
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw ProfileError.invalid("未找到关闸脚本：\(script)")
        }
        return try await runProcess(arguments: ["bash", script], timeout: 20)
    }

    // MARK: - Private helpers

    private static func probeAlive(serverURL: URL) async -> Bool {
        let url = serverURL.appendingPathComponent("alive")
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    private static func isPidFileAlive(_ pidFile: URL) -> Bool {
        guard let raw = try? String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let pid = pid_t(raw), pid > 0 else {
            return false
        }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private static func readSyncGateState(config: VaultwardenConfig) -> VaultwardenStatus.SyncGate {
        if !config.syncGateOpenCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .closed
        }
        guard let legacy = legacyBaseDirectory else { return .unavailable }
        let runDirectory = legacy.appendingPathComponent("run", isDirectory: true)
        let openScript = legacy.appendingPathComponent("scripts/gate-open.sh")
        guard FileManager.default.isExecutableFile(atPath: openScript.path) else { return .unavailable }
        let tunnelAlive = isPidFileAlive(runDirectory.appendingPathComponent("tunnel.pid"))
            || isPidFileAlive(runDirectory.appendingPathComponent("cloudflared.pid"))
        guard tunnelAlive else { return .closed }
        let expiresFile = runDirectory.appendingPathComponent("gate-expires-at")
        let expires = (try? String(contentsOf: expiresFile, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let remaining = max(0, expires - Int(Date().timeIntervalSince1970))
        return .open(remainingSeconds: remaining)
    }

    private static func runShellCommand(_ command: String, timeout: TimeInterval) async throws -> String {
        try await runProcess(arguments: ["zsh", "-lc", command], timeout: timeout)
    }

    private static func runProcess(arguments: [String], timeout: TimeInterval) async throws -> String {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
            try process.run()
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if process.isRunning {
                process.terminate()
                throw ProfileError.invalid("命令执行超时。")
            }
            let outText = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let errText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw ProfileError.invalid(errText.isEmpty ? (outText.isEmpty ? "命令执行失败（退出码 \(process.terminationStatus)）。" : outText) : errText)
            }
            return outText
        }.value
    }
}
