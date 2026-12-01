import Foundation

/// Ensures profiles using the shared Bitwarden extension get the Bitwarden icon pinned in the
/// toolbar and, on first launch when no extension state exists yet, invokes the local offline
/// Vaultwarden auto-seeder so the extension opens already logged in and unlocked.
public enum BitwardenProfileSeeder {
    private static let defaultSeederScript =
        "/Users/tjs/Documents/vault-lab/experiments/vaultwarden/scripts/auto-seed-profile.sh"

    /// Runs before Chromium starts. Never throws or blocks normal launches if Vaultwarden is absent.
    public static func prepareIfNeeded(profile: BrowserProfile, storage: URL, userDataDirectory: URL) async {
        guard profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName) else { return }

        let defaultDir = userDataDirectory.appendingPathComponent("Default", isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        ensureExtensionPinned(in: defaultDir.appendingPathComponent("Preferences"),
                              extensionID: SharedExtensions.bitwardenExtensionID)

        let extStorage = defaultDir
            .appendingPathComponent("Local Extension Settings", isDirectory: true)
            .appendingPathComponent(SharedExtensions.bitwardenExtensionID, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: extStorage.path) else { return }

        guard shouldRunAutoSeeder(storage: storage),
              let scriptPath = resolvedSeederScript() else { return }

        await Task.detached(priority: .utility) {
            runSeeder(scriptPath: scriptPath, profileID: profile.id.uuidString.lowercased(),
                      profileName: profile.name, userDataDirectory: userDataDirectory.path)
        }.value
    }

    /// Only auto-seeds real Application Support profiles (or when explicitly enabled via env),
    /// keeping temporary unit-test storage directories completely isolated and fast.
    private static func shouldRunAutoSeeder(storage: URL) -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env["ANYBROWSER_DISABLE_BITWARDEN_AUTOSEED"] == "1" { return false }
        if env["ANYBROWSER_ENABLE_BITWARDEN_AUTOSEED"] == "1" { return true }
        return storage.path.contains("/Library/Application Support/AnyBrowser")
    }

    private static func resolvedSeederScript() -> String? {
        let candidate = ProcessInfo.processInfo.environment["ANYBROWSER_BITWARDEN_SEEDER"] ?? defaultSeederScript
        guard FileManager.default.isExecutableFile(atPath: candidate) else { return nil }
        return candidate
    }

    private static func runSeeder(scriptPath: String, profileID: String, profileName: String,
                                  userDataDirectory: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["bash", scriptPath, profileID, profileName, userDataDirectory]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(45)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if process.isRunning {
                process.terminate()
            }
        } catch {
            // Best-effort seeder: never abort browser startup.
        }
    }

    /// Appends `extensionID` to `Default/Preferences -> extensions.pinned_extensions` if missing.
    static func ensureExtensionPinned(in preferencesURL: URL, extensionID: String) {
        var prefs: [String: Any]
        if let data = try? Data(contentsOf: preferencesURL),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            prefs = parsed
        } else {
            prefs = [:]
        }
        var extensions = prefs["extensions"] as? [String: Any] ?? [:]
        var pinned = extensions["pinned_extensions"] as? [String] ?? []
        guard !pinned.contains(extensionID) else { return }
        pinned.append(extensionID)
        extensions["pinned_extensions"] = pinned
        prefs["extensions"] = extensions
        if let output = try? JSONSerialization.data(withJSONObject: prefs, options: [.sortedKeys]) {
            try? output.write(to: preferencesURL, options: .atomic)
        }
    }
}
