import Foundation

/// Seeds helpful diagnostic bookmarks into each Profile's Chromium Bookmarks Bar (`Default/Bookmarks`)
/// before launch, and ensures the Bookmarks Bar is visible (`Default/Preferences`) unless the user
/// explicitly hid it. Never overwrites existing user bookmarks or duplicates URLs already present.
public enum DefaultBookmarksSeeder {
    public struct BookmarkEntry: Sendable {
        public let name: String
        public let url: String

        public init(name: String, url: String) {
            self.name = name
            self.url = url
        }
    }

    public static let diagnosticBookmarks: [BookmarkEntry] = [
        .init(name: "IP 质量 (ip.net.coffee)", url: "https://ip.net.coffee/claude/"),
        .init(name: "浏览器特征 (FuckClaude)", url: "https://fuck-claude.vercel.app/"),
    ]

    /// Best-effort seeding into `<userDataDirectory>/Default/Bookmarks` and `Default/Preferences`.
    public static func seedIfNeeded(userDataDirectory: URL, entries: [BookmarkEntry] = diagnosticBookmarks) {
        guard !entries.isEmpty else { return }
        let fm = FileManager.default
        let defaultDir = userDataDirectory.appendingPathComponent("Default", isDirectory: true)
        do {
            try fm.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        } catch {
            return
        }
        seedBookmarksFile(at: defaultDir.appendingPathComponent("Bookmarks"), entries: entries)
        ensureBookmarkBarVisible(at: defaultDir.appendingPathComponent("Preferences"))
    }

    private static func seedBookmarksFile(at url: URL, entries: [BookmarkEntry]) {
        let nowMicros = chromeTimestamp(Date())
        var root: [String: Any]
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        } else {
            root = [
                "version": 1,
                "roots": [
                    "bookmark_bar": folder(id: "1", name: "Bookmarks Bar", now: nowMicros),
                    "other": folder(id: "2", name: "Other Bookmarks", now: nowMicros),
                    "synced": folder(id: "3", name: "Mobile Bookmarks", now: nowMicros),
                ],
            ]
        }

        var roots = root["roots"] as? [String: Any] ?? [:]
        var bar = roots["bookmark_bar"] as? [String: Any] ?? folder(id: "1", name: "Bookmarks Bar", now: nowMicros)
        var children = bar["children"] as? [[String: Any]] ?? []

        let existingURLs = collectURLs(in: bar)
        var nextID = maxNodeID(in: roots) + 1
        var changed = false

        for entry in entries {
            let normalized = normalizeURL(entry.url)
            if existingURLs.contains(normalized) { continue }
            children.append([
                "date_added": nowMicros,
                "date_last_used": "0",
                "guid": UUID().uuidString.lowercased(),
                "id": String(nextID),
                "name": entry.name,
                "type": "url",
                "url": entry.url,
            ])
            nextID += 1
            changed = true
        }

        guard changed || !FileManager.default.fileExists(atPath: url.path) else { return }
        bar["children"] = children
        bar["date_modified"] = nowMicros
        roots["bookmark_bar"] = bar
        root["roots"] = roots
        root["version"] = root["version"] ?? 1
        // Drop stale checksum so Chromium accepts our appended nodes cleanly and recomputes it.
        root.removeValue(forKey: "checksum")

        if let output = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? output.write(to: url, options: .atomic)
        }
    }

    private static func ensureBookmarkBarVisible(at url: URL) {
        var prefs: [String: Any]
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            prefs = parsed
        } else {
            prefs = [:]
        }
        var bar = prefs["bookmark_bar"] as? [String: Any] ?? [:]
        // Only set when not already configured, so a user who explicitly hides the bar keeps their choice.
        guard bar["show_on_all_tabs"] == nil else { return }
        bar["show_on_all_tabs"] = true
        prefs["bookmark_bar"] = bar
        if let output = try? JSONSerialization.data(withJSONObject: prefs, options: [.sortedKeys]) {
            try? output.write(to: url, options: .atomic)
        }
    }

    private static func folder(id: String, name: String, now: String) -> [String: Any] {
        [
            "children": [[String: Any]](),
            "date_added": now,
            "date_last_used": "0",
            "date_modified": now,
            "guid": UUID().uuidString.lowercased(),
            "id": id,
            "name": name,
            "type": "folder",
        ]
    }

    private static func collectURLs(in node: [String: Any]) -> Set<String> {
        var urls: Set<String> = []
        if let raw = node["url"] as? String {
            urls.insert(normalizeURL(raw))
        }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                urls.formUnion(collectURLs(in: child))
            }
        }
        return urls
    }

    private static func maxNodeID(in dict: [String: Any]) -> Int {
        var best = 3
        for value in dict.values {
            if let str = value as? String, let n = Int(str) {
                best = max(best, n)
            } else if let child = value as? [String: Any] {
                best = max(best, maxNodeID(in: child))
            } else if let list = value as? [[String: Any]] {
                for item in list {
                    best = max(best, maxNodeID(in: item))
                }
            }
        }
        return best
    }

    private static func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Chromium stores bookmark timestamps as microseconds since 1601-01-01 00:00:00 UTC.
    private static func chromeTimestamp(_ date: Date) -> String {
        let unixSeconds = date.timeIntervalSince1970
        let windowsEpochOffset: Double = 11_644_473_600
        let micros = Int64((unixSeconds + windowsEpochOffset) * 1_000_000)
        return String(micros)
    }
}
