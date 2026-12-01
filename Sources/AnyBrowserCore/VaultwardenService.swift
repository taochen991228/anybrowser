import Darwin
import Foundation

/// Health, sync-gate, and Bitwarden FIDO2 patch status of the local Vaultwarden suite.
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
    public var isCaddyOnline: Bool
    public var syncGate: SyncGate
    public var fido2PatchState: Fido2PatchState
    public var webVaultURL: URL

    public static let offline = VaultwardenStatus(
        isVaultwardenOnline: false,
        isCaddyOnline: false,
        syncGate: .closed,
        fido2PatchState: .extensionMissing,
        webVaultURL: VaultwardenService.webVaultURL
    )
}

/// Bitwarden account mapping and local LevelDB seed status for a single Profile.
public struct ProfileBitwardenInfo: Equatable, Sendable {
    public var isBitwardenEnabled: Bool
    public var hasExtensionStorage: Bool
    public var email: String?
    public var userId: String?
    public var seededAt: String?

    public var isSeeded: Bool {
        hasExtensionStorage && email != nil
    }
}

/// Local Vaultwarden & Bitwarden extension integration service.
/// All operations are best-effort and fail gracefully when the local Vaultwarden suite is absent.
public enum VaultwardenService {
    public static let baseDirectory = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["ANYBROWSER_VAULTWARDEN_DIR"]
            ?? "/Users/tjs/Documents/vault-lab/experiments/vaultwarden",
        isDirectory: true
    )
    public static let webVaultURL = URL(string: "http://127.0.0.1:18222")!
    public static let fido2PatchMarker = "/* ANYBROWSER_FIDO2_SILENT_PATCH_V1 */"

    private static var runDirectory: URL { baseDirectory.appendingPathComponent("run", isDirectory: true) }
    private static var scriptsDirectory: URL { baseDirectory.appendingPathComponent("scripts", isDirectory: true) }
    private static var profilesMapURL: URL {
        baseDirectory
            .appendingPathComponent("vw-data", isDirectory: true)
            .appendingPathComponent("device-accounts", isDirectory: true)
            .appendingPathComponent("profiles-map.json")
    }

    /// Probes local Vaultwarden HTTP health, Caddy PID, CF Tunnel sync gate, and Bitwarden FIDO2 patch status.
    public static func checkStatus(storage: URL?) async -> VaultwardenStatus {
        let online = await probeAlive()
        let caddyOnline = isPidFileAlive(runDirectory.appendingPathComponent("caddy.pid"))
        let gate = readSyncGateState()
        let patchState = checkFido2PatchState(storage: storage)
        return VaultwardenStatus(
            isVaultwardenOnline: online,
            isCaddyOnline: caddyOnline,
            syncGate: gate,
            fido2PatchState: patchState,
            webVaultURL: webVaultURL
        )
    }

    /// Reads the Bitwarden FIDO2 silent patch state from the shared Bitwarden extension's `background.js`.
    public static func checkFido2PatchState(storage: URL?) -> VaultwardenStatus.Fido2PatchState {
        guard let storage else { return .extensionMissing }
        let bgURL = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage)
            .appendingPathComponent("background.js")
        guard let handle = try? FileHandle(forReadingFrom: bgURL) else {
            return .extensionMissing
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 256)) ?? Data()
        let text = String(decoding: head, as: UTF8.self)
        return text.contains(fido2PatchMarker) ? .patched : .unpatched
    }

    /// Returns the Profile's current Bitwarden account binding and local extension LevelDB presence.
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

        let mapping = readProfileMapping(profileID: profile.id.uuidString.lowercased())
        return ProfileBitwardenInfo(
            isBitwardenEnabled: enabled,
            hasExtensionStorage: hasStorage,
            email: mapping?.email,
            userId: mapping?.userId,
            seededAt: mapping?.seededAt
        )
    }

    /// Runs `auto-seed-profile.sh` to provision or repair the Profile's Bitwarden login state.
    /// Caller must ensure the Profile is NOT running before calling with `force: true`.
    public static func reseedProfile(profile: BrowserProfile, storage: URL, force: Bool) async throws -> String {
        let script = scriptsDirectory.appendingPathComponent("auto-seed-profile.sh").path
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw ProfileError.invalid("未找到 Vaultwarden 预置脚本：\(script)")
        }
        let userDataDir = storage
            .appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        let defaultDir = userDataDir.appendingPathComponent("Default", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: defaultDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        BitwardenProfileSeeder.ensureExtensionPinned(
            in: defaultDir.appendingPathComponent("Preferences"),
            extensionID: SharedExtensions.bitwardenExtensionID
        )

        var args = ["bash", script, profile.id.uuidString.lowercased(), profile.name, userDataDir.path]
        if force { args.append("--force") }
        return try await runProcess(arguments: args, timeout: 45)
    }

    /// Opens the Cloudflare Tunnel sync gate for `minutes` minutes (auto-closes on timeout).
    public static func openSyncGate(minutes: Int = 2) async throws -> String {
        let script = scriptsDirectory.appendingPathComponent("gate-open.sh").path
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw ProfileError.invalid("未找到开闸脚本：\(script)")
        }
        return try await runProcess(arguments: ["bash", script, String(max(1, min(minutes, 15)))], timeout: 20)
    }

    /// Immediately closes the Cloudflare Tunnel sync gate.
    public static func closeSyncGate() async throws -> String {
        let script = scriptsDirectory.appendingPathComponent("gate-close.sh").path
        guard FileManager.default.isExecutableFile(atPath: script) else {
            throw ProfileError.invalid("未找到关闸脚本：\(script)")
        }
        return try await runProcess(arguments: ["bash", script], timeout: 20)
    }

    /// Applies the idempotent FIDO2 silent auto-confirm patch to the shared Bitwarden extension.
    public static func applyFido2SilentPatch(storage: URL) async throws -> String {
        let script = scriptsDirectory.appendingPathComponent("patch-bitwarden-fido2.mjs").path
        guard FileManager.default.fileExists(atPath: script) else {
            throw ProfileError.invalid("未找到 FIDO2 补丁脚本：\(script)")
        }
        let extDir = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage).path
        let nodeBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/node")
            ? "/opt/homebrew/bin/node"
            : "/usr/local/bin/node"
        return try await runProcess(arguments: [nodeBin, script, extDir], timeout: 20)
    }

    // MARK: - Private helpers

    private struct MappingEntry: Decodable {
        var email: String?
        var userId: String?
        var seededAt: String?
    }

    private static func readProfileMapping(profileID: String) -> MappingEntry? {
        guard let data = try? Data(contentsOf: profilesMapURL),
              let map = try? JSONDecoder().decode([String: MappingEntry].self, from: data) else {
            return nil
        }
        return map[profileID]
    }

    private static func probeAlive() async -> Bool {
        let url = webVaultURL.appendingPathComponent("alive")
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

    private static func readSyncGateState() -> VaultwardenStatus.SyncGate {
        let tunnelAlive = isPidFileAlive(runDirectory.appendingPathComponent("tunnel.pid"))
            || isPidFileAlive(runDirectory.appendingPathComponent("cloudflared.pid"))
        guard tunnelAlive else { return .closed }
        let expiresFile = runDirectory.appendingPathComponent("gate-expires-at")
        let expires = (try? String(contentsOf: expiresFile, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let remaining = max(0, expires - Int(Date().timeIntervalSince1970))
        return .open(remainingSeconds: remaining)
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
                throw ProfileError.invalid("脚本执行超时。")
            }
            let outText = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let errText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw ProfileError.invalid(errText.isEmpty ? (outText.isEmpty ? "脚本执行失败（退出码 \(process.terminationStatus)）。" : outText) : errText)
            }
            return outText
        }.value
    }
}
