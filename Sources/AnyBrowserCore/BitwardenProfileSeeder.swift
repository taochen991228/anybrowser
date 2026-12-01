import Foundation

/// Ensures profiles using Bitwarden get the icon pinned in the toolbar, the locked Bitwarden
/// extension prepared with pure-Swift FIDO2 + managed-config patches, and a one-time
/// `managed-config.json` before first login (automatically removed once Chromium persists state).
public enum BitwardenProfileSeeder {
    /// Runs before Chromium starts. Never throws or blocks normal launches.
    public static func prepareIfNeeded(profile: BrowserProfile, storage: URL, userDataDirectory: URL) async {
        guard profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName) else { return }

        let env = ProcessInfo.processInfo.environment
        if env["ANYBROWSER_DISABLE_BITWARDEN_AUTOSEED"] == "1" {
            let defaultDir = userDataDirectory.appendingPathComponent("Default", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: defaultDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            ensureExtensionPinned(
                in: defaultDir.appendingPathComponent("Preferences"),
                extensionID: SharedExtensions.bitwardenExtensionID
            )
            return
        }

        await BitwardenInstall.prepare(
            for: profile,
            in: storage,
            userDataDirectory: userDataDirectory
        )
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
