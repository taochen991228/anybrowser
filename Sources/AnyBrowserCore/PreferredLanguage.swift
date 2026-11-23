import Foundation

/// A selectable preset for the global pinned browser language.
public struct PreferredLanguageOption: Identifiable, Equatable, Sendable {
    public let tag: String
    public let label: String
    public var id: String { tag }

    public init(tag: String, label: String) {
        self.tag = tag
        self.label = label
    }
}

/// Persists the user's global pinned browser language preference (enabled by default as `en-US`).
/// When enabled, new/regenerated profiles, "fill from exit IP", and consistency checks all honor
/// this fixed language instead of forcing the exit IP's local language (e.g. `ja-JP` on Japan IPs).
public enum PreferredLanguagePreference {
    public static let defaultLanguage = "en-US"

    public static let presets: [PreferredLanguageOption] = [
        .init(tag: "en-US", label: "英语（美国）en-US"),
        .init(tag: "en-GB", label: "英语（英国）en-GB"),
        .init(tag: "zh-CN", label: "简体中文 zh-CN"),
        .init(tag: "zh-TW", label: "繁体中文 zh-TW"),
        .init(tag: "ja-JP", label: "日语 ja-JP"),
        .init(tag: "ko-KR", label: "韩语 ko-KR"),
        .init(tag: "de-DE", label: "德语 de-DE"),
        .init(tag: "fr-FR", label: "法语 fr-FR"),
        .init(tag: "es-ES", label: "西班牙语 es-ES"),
    ]

    private static let enabledKey = "anybrowser.preferredLanguage.enabled.v1"
    private static let languageKey = "anybrowser.preferredLanguage.tag.v1"

    public static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    public static var language: String {
        get {
            let stored = UserDefaults.standard.string(forKey: languageKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !stored.isEmpty, FingerprintSettings.isLanguageTag(stored) else {
                return defaultLanguage
            }
            return stored
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, FingerprintSettings.isLanguageTag(trimmed) {
                UserDefaults.standard.set(trimmed, forKey: languageKey)
            }
        }
    }

    /// Non-nil BCP-47 tag when global language pinning is enabled.
    public static var activeLanguage: String? {
        isEnabled ? language : nil
    }

    /// `[primary, base]` pair for `navigator.languages` (e.g. `"en-US"` -> `["en-US", "en"]`).
    public static func languageList(for tag: String) -> [String] {
        let base = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? tag
        return base == tag ? [tag] : [tag, base]
    }

    /// Applies the pinned language to `fingerprint` when enabled; no-op when disabled.
    public static func apply(to fingerprint: inout FingerprintSettings) {
        guard let fixed = activeLanguage else { return }
        fingerprint.language = fixed
        fingerprint.languages = languageList(for: fixed)
    }
}

/// SwiftUI-observable wrapper around `PreferredLanguagePreference`.
@MainActor
public final class PreferredLanguageStore: ObservableObject {
    public static let shared = PreferredLanguageStore()

    @Published public var isEnabled: Bool {
        didSet { PreferredLanguagePreference.isEnabled = isEnabled }
    }

    @Published public var language: String {
        didSet { PreferredLanguagePreference.language = language }
    }

    public init() {
        self.isEnabled = PreferredLanguagePreference.isEnabled
        self.language = PreferredLanguagePreference.language
    }

    public var activeLanguage: String? {
        isEnabled ? language : nil
    }
}
