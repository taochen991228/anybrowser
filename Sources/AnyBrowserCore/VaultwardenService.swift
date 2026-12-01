import Darwin
import Foundation

/// Health, native Swift sync-gate state, and pure-Swift Bitwarden patch status.
public struct VaultwardenStatus: Equatable, Sendable {
    public enum SyncGate: Equatable, Sendable {
        case closed
        case open(remainingSeconds: Int)

        public var isOpen: Bool {
            if case .open = self { return true }
            return false
        }
    }

    public enum Fido2PatchState: Equatable, Sendable {
        case patched
        case unpatched
        case extensionMissing
    }

    public var isVaultwardenOnline: Bool
    public var syncGate: SyncGate
    public var hasTunnelToken: Bool
    public var fido2PatchState: Fido2PatchState
    public var managedLoginPatched: Bool
    public var webVaultURL: URL

    public static let offline = VaultwardenStatus(
        isVaultwardenOnline: false,
        syncGate: .closed,
        hasTunnelToken: false,
        fido2PatchState: .extensionMissing,
        managedLoginPatched: false,
        webVaultURL: URL(string: VaultwardenConfig.defaultServerURL)!
    )
}

/// Native Swift Cloudflare Tunnel lifecycle manager for temporary mobile sync.
/// Replaces external `gate-open.sh`, `gate-close.sh`, and `.pid` files completely.
actor SyncGateController {
    static let shared = SyncGateController()
    private static let pidLock = NSLock()
    private static var activePID: Int32 = 0

    private var process: Process?
    private var expiresAt: Date?
    private var autoCloseTask: Task<Void, Never>?

    private static func setActivePID(_ pid: Int32) {
        pidLock.lock()
        activePID = pid
        pidLock.unlock()
    }

    /// Called synchronously on app termination so an open tunnel never lingers after quit.
    static func terminateOnAppExit() {
        pidLock.lock()
        let pid = activePID
        activePID = 0
        pidLock.unlock()
        if pid > 0 {
            kill(pid, SIGTERM)
        }
    }

    func state() -> VaultwardenStatus.SyncGate {
        guard let process, process.isRunning, let expiresAt else {
            cleanupDeadProcess()
            return .closed
        }
        let remaining = max(0, Int(expiresAt.timeIntervalSinceNow.rounded(.up)))
        if remaining == 0 {
            closeNow()
            return .closed
        }
        return .open(remainingSeconds: remaining)
    }

    func open(minutes: Int, storage: URL) async throws {
        let clamped = max(1, min(minutes, 60))
        guard let token = VaultwardenAccountStore.tunnelToken(in: storage), !token.isEmpty else {
            throw ProfileError.invalid("尚未配置 Cloudflare Tunnel Token，请先在下方填写并保存。")
        }
        guard let cloudflared = resolveCloudflaredPath() else {
            throw ProfileError.invalid("未找到 cloudflared（请先通过 brew install cloudflared 安装）。")
        }

        closeNow()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cloudflared)
        proc.arguments = [
            "tunnel", "--no-autoupdate", "--protocol", "http2", "--loglevel", "warn", "run",
        ]
        var env = ProcessInfo.processInfo.environment
        env["TUNNEL_TOKEN"] = token
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            throw ProfileError.invalid("启动 cloudflared 失败：\(error.localizedDescription)")
        }

        process = proc
        Self.setActivePID(proc.processIdentifier)
        let deadline = Date().addingTimeInterval(TimeInterval(clamped * 60))
        expiresAt = deadline

        try await Task.sleep(nanoseconds: 1_200_000_000)
        guard proc.isRunning else {
            closeNow()
            throw ProfileError.invalid("Cloudflare Tunnel 启动后立即退出，请检查 Tunnel Token 是否有效。")
        }

        let launchedPID = proc.processIdentifier
        autoCloseTask = Task { [weak self] in
            let remainingNs = UInt64(max(1, clamped * 60 - 1)) * 1_000_000_000
            guard (try? await Task.sleep(nanoseconds: remainingNs)) != nil else { return }
            await self?.closeIfMatches(pid: launchedPID)
        }
    }

    func close() {
        closeNow()
    }

    private func closeIfMatches(pid: Int32) {
        if process?.processIdentifier == pid {
            closeNow()
        }
    }

    private func cleanupDeadProcess() {
        if let proc = process, !proc.isRunning {
            autoCloseTask?.cancel()
            autoCloseTask = nil
            process = nil
            expiresAt = nil
        }
    }

    private func closeNow() {
        autoCloseTask?.cancel()
        autoCloseTask = nil
        if let proc = process {
            let pid = proc.processIdentifier
            if proc.isRunning {
                proc.terminate()
                let deadline = Date().addingTimeInterval(0.4)
                while proc.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        Self.setActivePID(0)
        process = nil
        expiresAt = nil
    }

    private func resolveCloudflaredPath() -> String? {
        for path in ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }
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

    public static func serverURL(in storage: URL?) -> URL {
        guard let storage else { return webVaultURL }
        return VaultwardenConfig.load(in: storage).normalizedServerURL
    }

    /// Probes Vaultwarden HTTP `/alive`, native Swift sync gate state, and Bitwarden patch state.
    public static func checkStatus(storage: URL?) async -> VaultwardenStatus {
        let config = storage.map { VaultwardenConfig.load(in: $0) } ?? VaultwardenConfig()
        let url = config.normalizedServerURL
        let online = await probeAlive(serverURL: url)
        let gate = await SyncGateController.shared.state()
        let hasToken = storage.map { VaultwardenAccountStore.tunnelToken(in: $0) != nil } ?? false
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
            syncGate: gate,
            hasTunnelToken: hasToken,
            fido2PatchState: fido2State,
            managedLoginPatched: patch.managedLoginPatched,
            webVaultURL: url
        )
    }

    /// Opens the built-in Cloudflare Tunnel sync gate for `minutes` minutes (auto-closes on timeout).
    public static func openSyncGate(minutes: Int = 2, storage: URL) async throws -> String {
        try await SyncGateController.shared.open(minutes: minutes, storage: storage)
        return "同步闸门已开启（\(minutes) 分钟后自动关闭）。"
    }

    /// Immediately closes the built-in Cloudflare Tunnel sync gate.
    public static func closeSyncGate() async -> String {
        await SyncGateController.shared.close()
        return "已立即关闭同步闸门。"
    }

    /// Synchronous cleanup hook for `NSApplicationDelegate.applicationWillTerminate`.
    public static func terminateSyncGateOnExit() {
        SyncGateController.terminateOnAppExit()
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
        let cleanPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let unified = VaultwardenAccountStore.unifiedPassword(in: storage)
        let effectivePassword = cleanPassword.isEmpty ? (unified ?? "") : cleanPassword
        guard !effectivePassword.isEmpty else {
            throw ProfileError.invalid("请输入该账号的主密码，或先在 Vaultwarden 设置中配置统一主密码。")
        }
        let record = VaultwardenAccountRecord(
            email: cleanEmail,
            name: profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? cleanEmail.components(separatedBy: "@").first ?? "Profile"
                : profile.name,
            userId: nil,
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
        let perProfileOverride: String? = cleanPassword.isEmpty ? nil : cleanPassword
        if perProfileOverride == nil {
            VaultwardenAccountStore.deletePassword(for: profile.id, in: storage)
        }
        try VaultwardenAccountStore.save(record, password: perProfileOverride, for: profile.id, in: storage)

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
            let unified = VaultwardenAccountStore.unifiedPassword(in: storage)
            let password = (unified?.isEmpty == false) ? unified! : VaultwardenClient.generateRandomPassword()
            let record = try await VaultwardenClient.registerAccount(
                serverURL: serverURL,
                email: identity.email,
                name: identity.displayName,
                password: password
            )
            let perProfilePassword = (unified?.isEmpty == false) ? nil : password
            try VaultwardenAccountStore.save(record, password: perProfilePassword, for: profile.id, in: storage)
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

    /// Losslessly rotates all existing Profile Vaultwarden accounts to the configured unified master password.
    public static func unifyExistingAccountPasswords(storage: URL) async throws -> String {
        guard let unified = VaultwardenAccountStore.unifiedPassword(in: storage), !unified.isEmpty else {
            throw ProfileError.invalid("请先在上方填写并保存「全局统一主密码」。")
        }
        let serverURL = VaultwardenConfig.load(in: storage).normalizedServerURL
        VaultwardenAccountStore.importAllLegacyMappingsIfPresent(in: storage)
        let all = VaultwardenAccountStore.loadAll(in: storage)
        guard !all.isEmpty else {
            return "当前没有需要改密的已有账号。"
        }

        var rotated = 0
        var alreadyUnified = 0
        var failed: [String] = []

        for (rawID, record) in all.sorted(by: { $0.value.email < $1.value.email }) {
            guard let uuid = UUID(uuidString: rawID) else { continue }
            let oldPassword = VaultwardenAccountStore.password(for: uuid, in: storage) ?? ""
            do {
                let didRotate = try await VaultwardenClient.changeMasterPassword(
                    serverURL: serverURL,
                    email: record.email,
                    oldPassword: oldPassword,
                    newPassword: unified
                )
                VaultwardenAccountStore.deletePassword(for: uuid, in: storage)
                if didRotate {
                    rotated += 1
                } else {
                    alreadyUnified += 1
                }
            } catch {
                failed.append("\(record.email)：\(error.localizedDescription)")
            }
        }

        var summary = "批量改密完成：已改为统一密码 \(rotated) 个，原本已是统一密码 \(alreadyUnified) 个"
        if !failed.isEmpty {
            summary += "，失败 \(failed.count) 个（\(failed.prefix(2).joined(separator: "；"))）"
        }
        return summary + "。"
    }

    /// Applies both pure-Swift patches (FIDO2 silent confirm + managed-config auto-login)
    /// to the shared Bitwarden extension. Zero Node.js dependency.
    @discardableResult
    public static func applyFido2SilentPatch(storage: URL) async throws -> String {
        let extDir = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage)
        _ = try BitwardenPatcher.patchIfNeeded(in: extDir)
        return "已为共享 Bitwarden 扩展应用 FIDO2 无感补丁与托管自动登录补丁。"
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
}
