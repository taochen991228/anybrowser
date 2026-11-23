import Foundation
import Network

/// What a page in one Profile's running browser reads, from the main thread, a Worker and a
/// blob iframe.
public struct SelfCheckObservation: Codable, Equatable, Sendable {
    /// Values one JavaScript realm reports.
    public struct Realm: Codable, Equatable, Sendable {
        public var userAgent: String
        public var platform: String
        public var hardwareConcurrency: Int
        public var deviceMemory: Double?
        public var language: String
        public var languages: [String]
        public var timeZone: String
        public var locale: String
        /// `String(new Date(2026, 0, 15, 12))`, whose zone name is in ICU's language.
        public var dateString: String
        /// Width of an 18pt Arial pangram on an OffscreenCanvas.
        public var measureText: Double?
        public var webGLVendor: String?
        public var webGLRenderer: String?
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var locale: String
        public var dateString: String
        public var measureText: Double?
        public var markers: [String]
    }

    public struct Brand: Codable, Equatable, Sendable {
        public var brand: String
        public var version: String
    }

    public struct ClientHints: Codable, Equatable, Sendable {
        public var brands: [Brand]
        public var fullVersionList: [Brand]
        public var platform: String
        public var platformVersion: String
        public var architecture: String
        public var bitness: String
        public var mobile: Bool
    }

    public struct Screen: Codable, Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var availWidth: Int
        public var availHeight: Int
        public var colorDepth: Int
        public var devicePixelRatio: Double
        /// Distance of the usable area from the screen's top and left edges; nil when the
        /// platform has no screen.
        public var availTop: Int? = nil
        public var availLeft: Int? = nil
    }

    /// Additional runtime signals aligned with Sift `s.js` v122 (used by claude.ai / platform.claude.com).
    public struct SiftSignals: Codable, Equatable, Sendable {
        public var webdriver: Bool
        public var outerWidth: Int
        public var outerHeight: Int
        public var notificationPermission: String
        public var pluginsCount: Int
        public var mimeTypesCount: Int
        public var pdfViewerEnabled: Bool
        public var vendor: String
        public var productSub: String
        public var maxTouchPoints: Int
        public var touchEventSupported: Bool
        /// Float NaN sign byte: 127 = ARM, 255 = x86 (Sift `fa`).
        public var cpuArchByte: Int
        /// OfflineAudioContext triangle-wave sum (Sift `fad`).
        public var audioFingerprint: Double?
        public var audioStable: Bool?
        /// Whether `div.adsbox` decoy is hidden by an ad-blocker (Sift `ab`).
        public var adBlockDetected: Bool
        public var cookieEnabled: Bool
        public var localStorageEnabled: Bool
        public var sessionStorageEnabled: Bool
        public var indexedDBEnabled: Bool
        public var colorGamut: String?
        public var hdrSupported: Bool?
    }

    /// The same four media questions asked twice: once through `matchMedia` and once through a
    /// style sheet and `getComputedStyle`.
    public struct Media: Codable, Equatable, Sendable {
        public struct Answer: Codable, Equatable, Sendable {
            public var js: Bool
            public var css: Bool
        }

        public var maxWidth: Answer
        public var minWidth: Answer
        public var minHeight: Answer
        public var minResolution: Answer
    }

    /// A window's outer and inner sizes; the difference is the browser chrome a real window
    /// carries, and `outer` must not outgrow the screen.
    public struct Window: Codable, Equatable, Sendable {
        public var outerWidth: Int
        public var outerHeight: Int
        public var innerWidth: Int
        public var innerHeight: Int

        public init(outerWidth: Int, outerHeight: Int, innerWidth: Int, innerHeight: Int) {
            self.outerWidth = outerWidth
            self.outerHeight = outerHeight
            self.innerWidth = innerWidth
            self.innerHeight = innerHeight
        }
    }

    /// `navigator.storage.estimate()` on the probe page, with the JS heap limit that bounds the
    /// quota in private mode. `heapLimit` is zero when the page cannot read it.
    public struct Storage: Codable, Equatable, Sendable {
        public var usage: Double
        public var quota: Double
        public var heapLimit: Double

        public init(usage: Double, quota: Double, heapLimit: Double) {
            self.usage = usage
            self.quota = quota
            self.heapLimit = heapLimit
        }
    }

    public var main: Realm
    public var worker: Realm?
    public var frame: Frame?
    public var clientHints: ClientHints?
    public var screen: Screen
    /// The media questions; nil for a page on which the style sheet probe could not run.
    public var media: Media? = nil
    /// The window sizes; nil only for a page that could not read them.
    public var window: Window? = nil
    /// The storage estimate; nil when the page could not read it.
    public var storage: Storage? = nil
    /// The same measurement on a page `<canvas>`.
    public var canvasMeasureText: Double?
    /// Whether drawing the same Canvas twice gives the same pixels.
    public var canvasStable: Bool
    /// Window keys and symbols that mention AnyBrowser.
    public var markers: [String]
    /// The long zone name for the probe date in the Profile's language, as Intl formats it.
    public var expectedZoneName: String?
    /// The name Intl gives the Profile's and the exit's time zones. ICU keeps older names for some
    /// zones the configuration or the exit service spells the current way: Asia/Kolkata reads as
    /// Asia/Calcutta, Europe/Kyiv as Europe/Kiev.
    public var timeZoneNames: [String: String]?
    /// Sift `s.js` v122 risk audit signals (optional for backwards-compatible decoding).
    public var sift: SiftSignals?
}

/// The probe results compared item by item with the Profile's saved configuration.
public struct SelfCheckReport: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pass, fail
        /// Nothing configured to compare with, or a value the engine cannot set yet.
        case info
    }

    public enum Group: String, Codable, Sendable {
        /// Standard configuration-vs-runtime checks.
        case config
        /// Sift `s.js` v122 anti-fraud & risk-surface audit.
        case sift
    }

    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var expected: String?
        public var observed: String
        public var status: Status
        /// What the user can do about a failure, when AnyBrowser knows.
        public var note: String?
        public var group: Group

        public init(id: String, title: String, expected: String?, observed: String, status: Status,
                    note: String? = nil, group: Group = .config) {
            self.id = id
            self.title = title
            self.expected = expected
            self.observed = observed
            self.status = status
            self.note = note
            self.group = group
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, expected, observed, status, note, group
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            expected = try c.decodeIfPresent(String.self, forKey: .expected)
            observed = try c.decode(String.self, forKey: .observed)
            status = try c.decode(Status.self, forKey: .status)
            note = try c.decodeIfPresent(String.self, forKey: .note)
            group = try c.decodeIfPresent(Group.self, forKey: .group) ?? .config
        }
    }

    public var profileID: UUID
    public var checkedAt: Date
    public var passed: Bool
    public var items: [Item]
    public var observation: SelfCheckObservation

    public init(profileID: UUID, checkedAt: Date, items: [Item], observation: SelfCheckObservation) {
        self.profileID = profileID
        self.checkedAt = checkedAt
        self.passed = !items.contains { $0.status == .fail }
        self.items = items
        self.observation = observation
    }

    public func item(_ id: String) -> Item? { items.first { $0.id == id } }
}

/// A runtime self-check: opens a background tab on a page served from this Mac's loopback
/// address, reads what the page sees, closes the tab and compares the values with the Profile.
/// Nothing is sent to an outside service.
public enum SelfCheck {
    public static func run(endpoint: URL, profile: BrowserProfile, exit: ProxyExit?,
                           sharedExitProfiles: [String] = [],
                           fixedLanguage: String? = PreferredLanguagePreference.activeLanguage) async throws -> SelfCheckReport {
        let zones = [timeZone(of: profile.fingerprint), exit?.timeZone ?? ""]
        let value = try await evaluate(probeScript(language: profile.fingerprint.primaryLanguage, timeZones: zones),
                                       endpoint: endpoint)
        guard JSONSerialization.isValidJSONObject(value) else {
            throw ProfileError.invalid("自检脚本没有返回结果。")
        }
        let observation = try JSONDecoder().decode(SelfCheckObservation.self,
                                                   from: JSONSerialization.data(withJSONObject: value))
        return report(for: profile, exit: exit, observation: observation,
                      sharedExitProfiles: sharedExitProfiles, fixedLanguage: fixedLanguage)
    }

    /// Evaluates `expression` (awaiting a promise) in a background tab on the loopback probe page
    /// and returns its JSON value; the tab is closed again either way.
    static func evaluate(_ expression: String, endpoint: URL) async throws -> Any {
        let page = try await ProbePage.start()
        defer { page.stop() }
        let client = try DevToolsClient(endpoint: endpoint, timeout: 20)
        defer { client.close() }
        // Prefer a hidden WebContents target (Chromium 133+) so self-check never flashes a tab in
        // the user's browser window; fall back to a background tab only if the engine rejects it.
        let created: [String: Any]
        if let hidden = try? await client.send("Target.createTarget", [
            "url": page.url.absoluteString, "hidden": true,
        ]), hidden["targetId"] is String {
            created = hidden
        } else {
            created = try await client.send("Target.createTarget", [
                "url": page.url.absoluteString, "background": true,
            ])
        }
        guard let target = created["targetId"] as? String else {
            throw ProfileError.invalid("浏览器没有打开自检标签。")
        }
        do {
            let attached = try await client.send("Target.attachToTarget", ["targetId": target, "flatten": true])
            guard let session = attached["sessionId"] as? String else {
                throw ProfileError.invalid("无法连接自检标签。")
            }
            try await waitForPage(client: client, session: session, url: page.url)
            let result = try await client.send("Runtime.evaluate", [
                "expression": expression, "awaitPromise": true, "returnByValue": true,
            ], sessionId: session)
            guard result["exceptionDetails"] == nil, let value = (result["result"] as? [String: Any])?["value"] else {
                throw ProfileError.invalid("自检脚本没有返回结果。")
            }
            _ = try? await client.send("Target.closeTarget", ["targetId": target])
            return value
        } catch {
            _ = try? await client.send("Target.closeTarget", ["targetId": target])
            throw error
        }
    }

    /// A new tab starts on about:blank, where content scripts do not run; the probe has to wait
    /// for the loopback page itself.
    private static func waitForPage(client: DevToolsClient, session: String, url: URL) async throws {
        for _ in 0..<100 {
            let result = try await client.send("Runtime.evaluate", [
                "expression": "document.readyState === 'complete' && location.href", "returnByValue": true,
            ], sessionId: session)
            if ((result["result"] as? [String: Any])?["value"] as? String) == url.absoluteString { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ProfileError.invalid("自检页面没有加载完成。")
    }

    // MARK: Comparison

    /// `hostLanguages` are this Mac's preferred languages, which a browser that lost
    /// `-AppleLanguages` falls back to.
    static func report(for profile: BrowserProfile, exit: ProxyExit?, observation: SelfCheckObservation,
                       checkedAt: Date = Date(), hostLanguages: [String] = Locale.preferredLanguages,
                       sharedExitProfiles: [String] = [],
                       fixedLanguage: String? = nil) -> SelfCheckReport {
        let fingerprint = profile.fingerprint
        let seen = observation.main
        let hints = observation.clientHints
        let hardware = EngineHardwareTable.bundled
        var items: [SelfCheckReport.Item] = []
        func add(_ id: String, _ title: String, expected: String?, observed: String, _ status: SelfCheckReport.Status,
                 note: String? = nil, group: SelfCheckReport.Group = .config) {
            items.append(.init(id: id, title: title, expected: expected, observed: observed, status: status,
                               note: status == .pass ? nil : note, group: group))
        }
        func judge(_ ok: Bool) -> SelfCheckReport.Status { ok ? .pass : .fail }

        let markers = observation.markers + (observation.frame?.markers ?? [])
        add("markers", "页面上的 AnyBrowser 标记", expected: "无",
            observed: markers.isEmpty ? "无" : markers.joined(separator: ", "), judge(markers.isEmpty))

        // Without a platform the engine reports this Mac.
        let platform = fingerprint.platform ?? .macOS
        let uaPlatform = hints?.platform ?? ""
        let token: (ua: String, navigator: String) = switch platform {
        case .macOS: ("Macintosh; Intel Mac OS X 10_15_7", "MacIntel")
        case .windows: ("Windows NT 10.0; Win64; x64", "Win32")
        case .linux: ("X11; Linux x86_64", "Linux x86_64")
        }
        add("platform", "平台", expected: platform.title,
            observed: "\(uaPlatform) · \(seen.platform)",
            judge(uaPlatform == platform.title && seen.platform == token.navigator && seen.userAgent.contains(token.ua)))

        let platformVersion = hints?.platformVersion ?? ""
        if fingerprint.platformVersion.isEmpty {
            add("platform-version", "平台版本", expected: nil, observed: platformVersion, .info)
        } else {
            add("platform-version", "平台版本", expected: fingerprint.platformVersion, observed: platformVersion,
                judge(platformVersion == fingerprint.platformVersion))
        }

        let brands = hints?.brands.map(\.brand) ?? []
        let fullVersions = hints?.fullVersionList ?? []
        let brandName: String? = switch fingerprint.brand {
        case .chrome: "Google Chrome"
        case .edge: "Microsoft Edge"
        default: nil
        }
        let suffix: String? = switch fingerprint.brand {
        case .edge: "Edg/"
        case .opera: "OPR/"
        case .vivaldi: "Vivaldi/"
        default: nil
        }
        let uaToken = suffix.flatMap { Self.token($0, in: seen.userAgent) }
        // A platform identity always carries a brand, so an unset brand must still read as Chrome
        // rather than the engine's bare Chromium.
        let brandOK = brandName.map(brands.contains)
            ?? (fingerprint.platform == nil || brands.contains("Google Chrome"))
        add("brand", "浏览器品牌",
            expected: fingerprint.brand?.rawValue ?? (fingerprint.platform == nil ? "引擎默认（Chromium）" : "Google Chrome"),
            observed: ([brands.joined(separator: ", ")] + [uaToken].compactMap { $0 }).joined(separator: " · "),
            judge(brandOK && (suffix == nil || uaToken != nil)))

        let observedVersion = brandName.flatMap { name in fullVersions.first { $0.brand == name }?.version }
            ?? uaToken.map { String($0.drop { $0 != "/" }.dropFirst()) }
            ?? fullVersions.first { $0.brand == "Chromium" }?.version ?? ""
        if fingerprint.brandVersion.isEmpty {
            add("brand-version", "品牌版本", expected: nil, observed: observedVersion, .info)
        } else {
            add("brand-version", "品牌版本", expected: fingerprint.brandVersion, observed: observedVersion,
                judge(observedVersion == fingerprint.brandVersion))
        }
        if fingerprint.brand == .edge {
            // Real Edge reduces its UA token the same way Chrome does.
            let major = observedVersion.split(separator: ".").first.map(String.init) ?? ""
            let expected = "Edg/\(major).0.0.0"
            add("edge-user-agent", "Edge 的 UA 版本", expected: expected, observed: uaToken ?? "",
                judge(uaToken == expected))
        }

        let cpus = fingerprint.cpuCount ?? hardware.defaultCPUCount(seed: fingerprint.seed)
        add("hardware-concurrency", "逻辑 CPU", expected: String(cpus),
            observed: Self.pair(String(seen.hardwareConcurrency), observation.worker.map { String($0.hardwareConcurrency) }),
            judge(seen.hardwareConcurrency == cpus && observation.worker.map { $0.hardwareConcurrency == cpus } != false))

        let memory = Double(hardware.deviceMemory(seed: fingerprint.seed))
        add("device-memory", "设备内存", expected: "\(Self.number(memory)) GB",
            observed: Self.pair(seen.deviceMemory.map { "\(Self.number($0)) GB" } ?? "无",
                                observation.worker.map { $0.deviceMemory.map { "\(Self.number($0)) GB" } ?? "无" }),
            judge(seen.deviceMemory == memory && observation.worker.map { $0.deviceMemory == memory } != false))

        let renderer = seen.webGLRenderer ?? ""
        let workerRenderer = observation.worker?.webGLRenderer
        let spoofsGPU = fingerprint.adjustments.contains(.gpu) && fingerprint.platform != .linux
        if spoofsGPU, let gpu = hardware.gpu(for: fingerprint.platform, seed: fingerprint.seed) {
            add("webgl", "WebGL 显卡", expected: gpu.renderer, observed: Self.pair(renderer, workerRenderer),
                judge(renderer == gpu.renderer && (workerRenderer == nil || workerRenderer == renderer)))
        } else {
            add("webgl", "WebGL 显卡（本机）", expected: nil, observed: renderer, .info)
        }
        // What the page reads must be one machine, whatever the configuration says.
        let gpuSet = platform == .macOS ? hardware.macOS : hardware.windows
        if spoofsGPU, fingerprint.platform != nil, let gpu = gpuSet.first(where: { $0.renderer == renderer }) {
            let readMemory = seen.deviceMemory.map { Int($0) } ?? 0
            add("hardware", "硬件组合", expected: "\(gpu.model) · \(Self.list(gpu.cpuCounts)) 个 CPU · \(Self.list(gpu.deviceMemory)) GB",
                observed: "\(gpu.model) · \(seen.hardwareConcurrency) 个 CPU · \(readMemory) GB",
                judge(gpu.cpuCounts.contains(seen.hardwareConcurrency) && gpu.deviceMemory.contains(readMemory)))
        }

        let language = fingerprint.primaryLanguage
        let realms = [observation.worker.map { ("Worker", $0.locale, $0.dateString) },
                      observation.frame.map { ("iframe", $0.locale, $0.dateString) }].compactMap { $0 }
        if language.isEmpty {
            add("languages", "语言列表", expected: nil, observed: seen.languages.joined(separator: ", "), .info)
        } else {
            let expected = fingerprint.acceptLanguages
            let mainOK = seen.language.lowercased() == language.lowercased()
                && seen.languages.first?.lowercased() == language.lowercased()
            let workerOK = observation.worker.map {
                $0.language.lowercased() == language.lowercased()
                    && $0.languages.first?.lowercased() == language.lowercased()
            } != false
            add("languages", "语言列表", expected: expected.joined(separator: ", "),
                observed: seen.languages.joined(separator: ", "),
                judge(mainOK && workerOK))
            let mapped = engineLocale(for: language)
            let localeOK = seen.locale == language || seen.locale == mapped
            // When the Profile's language reads as the same locale as this Mac's, a browser that lost
            // its language parameter looks exactly like one that kept it.
            let indistinguishable = localeOK && mapped != nil && mapped == engineLocale(preferences: hostLanguages)
            let realmsAgree = realms.allSatisfy { $0.1 == seen.locale }
            // A restart from inside the browser (chrome://restart, the settings page) rebuilds argv
            // without `-AppleLanguages`, so ICU falls back to this Mac's languages.
            add("locale", "Intl 默认语言",
                expected: mapped.map { $0 == language ? language : "\(language)（Chromium 读作 \($0)）" } ?? language,
                observed: ([seen.locale] + realms.map { "\($0.0) \($0.1)" }).joined(separator: " · "),
                !(localeOK && realmsAgree) ? .fail : indistinguishable ? .info : .pass,
                note: !localeOK ? "语言与 Profile 不一致：可能是浏览器自行重启过，请从 AnyBrowser 重启此 Profile"
                    : realmsAgree && indistinguishable
                        ? "Profile 语言和本机语言在浏览器里都读作 \(mapped ?? language)，无法据此判断语言参数是否仍然生效" : nil)
            let zoneName = Self.zoneName(seen.dateString)
            add("date-string", "Date 字符串的时区名", expected: observation.expectedZoneName,
                observed: ([zoneName ?? seen.dateString] + realms.map { "\($0.0) \(Self.zoneName($0.2) ?? $0.2)" })
                    .joined(separator: " · "),
                judge(zoneName != nil && zoneName == observation.expectedZoneName
                      && realms.allSatisfy { $0.2 == seen.dateString }))
        }

        // Either spelling of a renamed zone is the same zone; the page says which one ICU uses.
        let zoneNames = observation.timeZoneNames ?? [:]
        func isZone(_ observed: String, _ configured: String) -> Bool {
            observed == configured || observed == zoneNames[configured]
        }
        func zoneTitle(_ zone: String) -> String {
            zoneNames[zone].map { $0 == zone ? zone : "\(zone)（Chromium 读作 \($0)）" } ?? zone
        }
        let zone = Self.timeZone(of: fingerprint)
        add("time-zone", "时区", expected: zoneTitle(zone),
            observed: Self.pair(seen.timeZone, observation.worker?.timeZone),
            judge(isZone(seen.timeZone, zone) && observation.worker.map { isZone($0.timeZone, zone) } != false))
        if let exit, !exit.timeZone.isEmpty {
            add("exit-time-zone", "时区与出口", expected: zoneTitle(exit.timeZone), observed: seen.timeZone,
                judge(isZone(seen.timeZone, exit.timeZone)))
        }
        if let exit, !exit.languages.isEmpty {
            let spoken = Set(exit.languages.compactMap { $0.split(separator: "-").first?.lowercased() })
            let primary = seen.language.split(separator: "-").first?.lowercased() ?? ""
            let fixedPrimary = fixedLanguage?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
            if let fixedLanguage, let fixedPrimary, primary == fixedPrimary {
                add("exit-language", "语言与出口",
                    expected: "\(fixedLanguage)（已固定浏览器语言）",
                    observed: seen.language, .pass)
            } else if primary == "en" {
                add("exit-language", "语言与出口",
                    expected: "\(exit.languages.prefix(3).joined(separator: ", "))（英文全球通用）",
                    observed: seen.language, .pass)
            } else {
                add("exit-language", "语言与出口", expected: exit.languages.prefix(3).joined(separator: ", "),
                    observed: seen.language, judge(spoken.contains(primary)))
            }
        }

        let screen = observation.screen
        let screenText = "\(screen.width)×\(screen.height)（可用 \(screen.availWidth)×\(screen.availHeight)）"
            + " @\(Self.number(screen.devicePixelRatio))x · \(screen.colorDepth)bit"
        if let width = fingerprint.screenWidth, let height = fingerprint.screenHeight {
            add("screen", "屏幕", expected: "\(width)×\(height)", observed: screenText,
                judge(screen.width == width && screen.height == height))
        } else {
            add("screen", "屏幕（跟随本机）", expected: nil, observed: screenText, .info)
        }

        // The usable area is the screen minus menu bar and Dock. `availTop` is measured from this
        // screen's top; `availLeft` is a global coordinate on multi-display setups, so it only
        // counts when negative.
        if let availTop = screen.availTop, let availLeft = screen.availLeft {
            add("screen-avail-consistency", "可用屏幕区域",
                expected: "在屏幕范围内",
                observed: "上 \(availTop) + 高 \(screen.availHeight) = \(availTop + screen.availHeight) ≤ \(screen.height)"
                    + " · 可用宽 \(screen.availWidth) ≤ \(screen.width)（左 \(availLeft)）",
                judge(availTop + screen.availHeight <= screen.height && screen.availWidth <= screen.width
                        && (availLeft >= 0 || availLeft + screen.availWidth <= screen.width)),
                note: "可用屏幕区域伸出了屏幕；伪造的 avail 值互相矛盾。")
        } else {
            add("screen-avail-consistency", "可用屏幕区域", expected: nil,
                observed: "无（平台没有屏幕）", .info)
        }

        // A window bigger than the display, or a viewport bigger than its usable part, is one
        // comparison a server makes without any client-side trick.
        if let window = observation.window {
            add("window-outer-width", "窗口外宽", expected: "≤ \(screen.width)", observed: String(window.outerWidth),
                judge(window.outerWidth <= screen.width),
                note: "窗口比屏幕宽；用 AnyBrowser 启动会按伪屏夹取窗口。")
            add("window-outer-height", "窗口外高", expected: "≤ \(screen.height)", observed: String(window.outerHeight),
                judge(window.outerHeight <= screen.height),
                note: "窗口比屏幕高；用 AnyBrowser 启动会按伪屏夹取窗口。")
            add("window-inner-width", "视口宽度", expected: "≤ \(screen.availWidth)", observed: String(window.innerWidth),
                judge(window.innerWidth <= screen.availWidth),
                note: "视口比可用屏幕宽；用 AnyBrowser 启动会按伪屏夹取窗口。")
            add("window-inner-height", "视口高度", expected: "≤ \(screen.availHeight)", observed: String(window.innerHeight),
                judge(window.innerHeight <= screen.availHeight),
                note: "视口比可用屏幕高；用 AnyBrowser 启动会按伪屏夹取窗口。")
            // The window frame is drawn by this Mac whatever the fingerprint claims, so the
            // expectation is macOS. A headless page has no frame: both sizes read 0, or outer
            // equals inner.
            let headless = window.outerWidth == 0 || (window.outerWidth == window.innerWidth && window.outerHeight == window.innerHeight)
            let chrome: (width: Int, height: Int) = (0, 88)
            let widthChrome = window.outerWidth - window.innerWidth
            let heightChrome = window.outerHeight - window.innerHeight
            if headless {
                add("window-frame", "窗口边框宽高差", expected: nil, observed: "0 / 0（无窗口模式）", .info)
            } else {
                add("window-frame", "窗口边框宽高差", expected: "\(chrome.width) / \(chrome.height) ±8",
                    observed: "\(widthChrome) / \(heightChrome)",
                    judge(abs(widthChrome - chrome.width) <= 8 && abs(heightChrome - chrome.height) <= 8),
                    note: "窗口边框与平台不符；用 AnyBrowser 以有窗口模式启动可得到原生边框。")
            }
        }

        // `matchMedia` and a style sheet answer the same media question in two places; a wrapper
        // that patches only one of them makes the two disagree.
        let yesNo = { (value: Bool) in value ? "是" : "否" }
        if let media = observation.media {
            // Resolution is reported apart: the CSS side still runs on the engine's own scale, so a
            // spoofed DPR legitimately differs there until the engine switch is wired.
            let answers: [(String, SelfCheckObservation.Media.Answer)] = [
                ("max-width", media.maxWidth), ("min-width", media.minWidth),
                ("min-height", media.minHeight),
            ]
            add("media-css-js", "媒体查询：matchMedia 与 CSS",
                expected: "三种问法两侧一致",
                observed: answers.map { "\($0.0) JS \(yesNo($0.1.js)) · CSS \(yesNo($0.1.css))" }
                    .joined(separator: "；"),
                judge(answers.allSatisfy { $0.1.js == $0.1.css }),
                note: "matchMedia 与样式表对同一媒体条件给出不同答案；注入脚本可能只覆盖了其中一侧。")
            add("media-resolution", "媒体查询：分辨率", expected: nil,
                observed: "JS \(yesNo(media.minResolution.js)) · CSS \(yesNo(media.minResolution.css))",
                .info,
                note: "分辨率的一侧仍由内核的真实 DPR 求值；内核开关接线后两侧应一致。")
        } else {
            add("media-css-js", "媒体查询：matchMedia 与 CSS", expected: nil, observed: "无", .info)
        }

        // An incognito window's quota is tied to the JS heap: the identity script caps it below
        // 1.5 × the heap limit. A normal window's quota follows the disk and is only reported.
        if let storage = observation.storage {
            let observed = "配额 \(Self.number(storage.quota)) · 用量 \(Self.number(storage.usage))"
            if profile.launch.incognito {
                // The script falls back to the claimed memory, then to 1 GB, when the heap is unreadable.
                let heap = storage.heapLimit > 0 ? storage.heapLimit
                    : fingerprint.deviceMemory.map { Double($0) * 536_870_912 } ?? 1_073_741_824
                let limit = (heap * 1.5).rounded(.down)
                add("storage-quota", "无痕存储配额", expected: "≤ \(Self.number(limit))",
                    observed: observed, judge(storage.quota > 0 && storage.quota <= limit),
                    note: "配额没有被压到 1.5 × JS 堆上限；无痕标记只在从 AnyBrowser 无痕启动时生效。")
            } else {
                add("storage-quota", "存储配额", expected: nil, observed: observed, .info)
            }
        }

        // Workers are not affected by the engine's text-metrics factor, so they are the reference.
        let measured = [seen.measureText, observation.canvasMeasureText, observation.frame?.measureText]
        let reference = observation.worker?.measureText
        let plausible = measured.allSatisfy { ($0 ?? 0) > 100 }
        add("measure-text", "Canvas 文本宽度", expected: reference.map(Self.number),
            observed: measured.map { $0.map(Self.number) ?? "无" }.joined(separator: " · "),
            judge(plausible && (reference == nil || measured.allSatisfy { $0 == reference })))
        add("canvas-stable", "Canvas 两次读取", expected: "一致", observed: observation.canvasStable ? "一致" : "不一致",
            judge(observation.canvasStable))

        // MARK: Sift (s.js v122) Risk Audit

        if let sift = observation.sift {
            // 1. wd — navigator.webdriver
            add("sift-webdriver", "Sift wd · 自动化标记",
                expected: "false",
                observed: sift.webdriver ? "true" : "false",
                judge(!sift.webdriver),
                note: "navigator.webdriver 为 true，Sift 会直接标记为自动化/爬虫环境。",
                group: .sift)

            // 2. np / nm / fpdf / npe / ow·oh — headless & plugin signals
            let hasPlugins = sift.pluginsCount > 0 && sift.pdfViewerEnabled
            let notifBad = sift.notificationPermission == "denied"
            let headlessOK = hasPlugins && !notifBad
            let windowNote = (sift.outerWidth == 0 || sift.outerHeight == 0)
                ? "（后台自检标签 outerWidth/Height 为 0 属正常）" : ""
            add("sift-headless", "Sift np/fpdf/npe · 无头与插件特征",
                expected: "插件 > 0 · PDF 可用 · 通知权限非 denied",
                observed: "plugins \(sift.pluginsCount) · mimeTypes \(sift.mimeTypesCount) · pdfViewer \(sift.pdfViewerEnabled) · 通知 \(sift.notificationPermission) · 窗口 \(sift.outerWidth)×\(sift.outerHeight)\(windowNote)",
                judge(headlessOK),
                note: !hasPlugins ? "插件数为 0 或 PDF 查看器不可用，容易触发 Sift 无头浏览器特征。"
                    : "Notification.permission 为 denied，旧版无头特征会拉高风控分。",
                group: .sift)

            // 3. tl / tr — language & resolution tamper checks
            let tlOK = seen.languages.first.map { $0.lowercased() == seen.language.lowercased() } ?? true
            let trOK = screen.availWidth <= screen.width && screen.availHeight <= screen.height
                && screen.width > 0 && screen.height > 0
            add("sift-tamper-tl-tr", "Sift tl / tr · 语言与屏幕篡改检测",
                expected: "tl=false · tr=false",
                observed: "tl=\(!tlOK) · tr=\(!trOK)",
                judge(tlOK && trOK),
                note: !tlOK ? "navigator.language 与 navigator.languages[0] 不一致，会触发 Sift tl 语言篡改标志。"
                    : "屏幕可用区域大于屏幕总尺寸，会触发 Sift tr 屏幕篡改标志。",
                group: .sift)

            // 4. ts / tb — OS & browser self-consistency (Sift drops fields on mismatch!)
            var tamperReasons: [String] = []
            if sift.vendor != "Google Inc." {
                tamperReasons.append("vendor=\(sift.vendor.isEmpty ? "空" : sift.vendor)")
            }
            if sift.productSub != "20030107" {
                tamperReasons.append("productSub=\(sift.productSub.isEmpty ? "空" : sift.productSub)")
            }
            if platform == .macOS, !seen.platform.hasPrefix("Mac") {
                tamperReasons.append("UA 为 macOS 但 platform=\(seen.platform)")
            } else if platform == .windows, !seen.platform.hasPrefix("Win") {
                tamperReasons.append("UA 为 Windows 但 platform=\(seen.platform)")
            } else if platform == .linux, !seen.platform.contains("Linux") {
                tamperReasons.append("UA 为 Linux 但 platform=\(seen.platform)")
            }
            if sift.maxTouchPoints > 0 || sift.touchEventSupported {
                tamperReasons.append("桌面身份却暴露触屏能力（maxTouchPoints=\(sift.maxTouchPoints)）")
            }
            add("sift-tamper-ts-tb", "Sift ts / tb · 系统与浏览器自洽",
                expected: "UA / platform / vendor / 触屏能力完全自洽",
                observed: tamperReasons.isEmpty
                    ? "自洽（vendor=\(sift.vendor) · touchPoints=\(sift.maxTouchPoints)）"
                    : tamperReasons.joined(separator: "；"),
                judge(tamperReasons.isEmpty),
                note: "Sift 的 ts/tb 检测到矛盾时字段会直接从请求里消失，服务端可将该缺失视为伪装信号。",
                group: .sift)

            // 5. fa — CPU architecture NaN sign byte (127 = ARM, 255 = x86)
            let archName = sift.cpuArchByte == 127 ? "ARM (127)"
                : sift.cpuArchByte == 255 ? "x86 (255)" : "未知 (\(sift.cpuArchByte))"
            let armMismatch = (platform == .windows || platform == .linux) && sift.cpuArchByte == 127
            add("sift-arch", "Sift fa · CPU 架构位与平台",
                expected: platform == .macOS ? "ARM (127) 或 x86 (255)" : "x86 (255)",
                observed: "\(archName) · 身份 \(platform.title)",
                armMismatch ? .fail : .pass,
                note: "当前在 Apple Silicon (ARM) 上冒充 \(platform.title) x86_64，Sift 的 fa 信号（浮点 NaN 符号位）会直接暴露 ARM 架构；建议身份模板改用 macOS。",
                group: .sift)

            // 6. fad — OfflineAudioContext fingerprint
            let audioSpoofed = fingerprint.adjustments.contains(.audio)
            if let value = sift.audioFingerprint {
                let stable = sift.audioStable ?? true
                let formatted = String(format: "%.6f", value)
                add("sift-audio", "Sift fad · 离线音频指纹",
                    expected: audioSpoofed ? "两次渲染一致（已开启音频改写）" : "两次渲染一致（未开启音频改写，同机各 Profile 相同）",
                    observed: "\(formatted) · \(stable ? "稳定" : "不稳定")",
                    !stable ? .fail : (audioSpoofed ? .pass : .info),
                    note: !stable ? "同一会话内音频指纹不稳定，容易被识别为异常注入。"
                        : "未开启「音频」指纹改写，同一台 Mac 上不同 Profile 的 fad 会完全一致，建议在「指纹改写项」中勾选「音频」。",
                    group: .sift)
            } else {
                add("sift-audio", "Sift fad · 离线音频指纹",
                    expected: "可正常渲染",
                    observed: "未读到（OfflineAudioContext 超时或不可用）",
                    .info,
                    note: "Sift 会用 OfflineAudioContext 计算 fad；若被扩展屏蔽可能导致字段缺失。",
                    group: .sift)
            }

            // 7. ab + storage capabilities (ce / ss / ls / in)
            let storageOK = sift.cookieEnabled && sift.localStorageEnabled
                && sift.sessionStorageEnabled && sift.indexedDBEnabled
            let gamut = sift.colorGamut ?? "unknown"
            let hdr = sift.hdrSupported == true ? "HDR" : "SDR"
            add("sift-adblock-storage", "Sift ab / 存储 · 广告诱饵与存储能力",
                expected: "ab=false · Cookie/LS/SS/IDB 均可用",
                observed: "ab=\(sift.adBlockDetected) · cookie=\(sift.cookieEnabled) · LS/SS/IDB=\(sift.localStorageEnabled)/\(sift.sessionStorageEnabled)/\(sift.indexedDBEnabled) · \(gamut)/\(hdr)",
                !storageOK ? .fail : (sift.adBlockDetected ? .info : .pass),
                note: !storageOK ? "部分存储能力不可用，可能导致 __ssid 无法持久或触发异常特征。"
                    : "检测到 div.adsbox 被隐藏（ab=true）：已安装广告拦截插件；注意不要拦截 s-cdn.anthropic.com。",
                group: .sift)

            // 8. Network & cross-profile graph isolation (IP / Guard / Shared exit)
            let hasProxy = !profile.proxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let guardOn = hasProxy && profile.proxyGuard.enabled
            let pinnedIP = profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
            let privateBlocked = guardOn && profile.proxyGuard.blockPrivateNetworks
            let sharedNames = sharedExitProfiles
            var netRisks: [String] = []
            if !hasProxy {
                netRisks.append("未配置代理（直连本机网络）")
            } else {
                if !guardOn { netRisks.append("静态 IP 熔断保护未开启") }
                else if pinnedIP.isEmpty { netRisks.append("尚未绑定静态出口 IP") }
                if !privateBlocked { netRisks.append("未开启本机/局域网私网拦截") }
            }
            if !sharedNames.isEmpty {
                netRisks.append("与 \(sharedNames.prefix(3).joined(separator: "、")) 共用同一出口 IP")
            }
            let netObserved: String
            if netRisks.isEmpty {
                netObserved = "已锁定静态 IP \(pinnedIP) · 私网拦截开启 · 独享出口"
            } else {
                netObserved = netRisks.joined(separator: "；")
            }
            let netStatus: SelfCheckReport.Status = !sharedNames.isEmpty ? .fail : (netRisks.isEmpty ? .pass : .info)
            add("sift-network-guard", "Sift 图谱防关联 · 出口隔离与熔断",
                expected: "独享非大陆静态 IP · 开启熔断与私网拦截",
                observed: netObserved,
                netStatus,
                note: !sharedNames.isEmpty
                    ? "Sift 服务端会直接按出口 IP 将多个 Profile 关联到同一图谱；请为每个高价值账号分配独立出口 IP。"
                    : "建议开启「严格锁定静态 IP + 禁止中国大陆出口」及私网拦截，防止出口漂移导致跨区关联。",
                group: .sift)
        }

        return SelfCheckReport(profileID: profile.id, checkedAt: checkedAt, items: items, observation: observation)
    }

    /// The zone name in a `Date.prototype.toString` result, e.g. "Eastern Standard Time".
    static func zoneName(_ dateString: String) -> String? {
        guard dateString.hasSuffix(")"), let open = dateString.lastIndex(of: "(") else { return nil }
        return String(dateString[dateString.index(after: open)..<dateString.index(before: dateString.endIndex)])
    }

    /// The zone the browser runs in: the Profile's, or this Mac's when it has none.
    static func timeZone(of fingerprint: FingerprintSettings) -> String {
        fingerprint.timeZone.isEmpty ? TimeZone.current.identifier : fingerprint.timeZone
    }

    /// The Intl locale pages get for `language`. Chromium runs in the UI localization Cocoa picks
    /// for `-AppleLanguages` among the ones the engine ships, and Foundation makes the same pick
    /// here: en-AU and en-IN become en-GB, en-CA en-US, zh-MO zh-HK, pt-AO pt-PT, es-AR es-419,
    /// de-AT de, a language without a localization en. ICU then takes `es` as es-ES and `es-419` as es-MX.
    static func engineLocale(for language: String) -> String? {
        engineLocale(preferences: [language])
    }

    /// The Intl locale for a list of preferred languages, as Cocoa picks among the engine's.
    static func engineLocale(preferences: [String]) -> String? {
        guard !preferences.isEmpty,
              let picked = Bundle.preferredLocalizations(from: engineLocalizations, forPreferences: preferences).first else {
            return nil
        }
        switch picked {
        case "en": return "en-US"
        case "es": return "es-ES"
        case "es_419": return "es-MX"
        default: return picked.replacingOccurrences(of: "_", with: "-")
        }
    }

    /// The `.lproj` folders of the bundled engine's Chromium.app; IsolationProbeTests compares
    /// them with the engine.
    static let engineLocalizations = """
        af am ar as az be bg bn bs ca cs cy da de el en en_GB es es_419 et eu fa fi fil fr fr_CA gl gu he hi \
        hr hu hy id is it ja ka kk km kn ko ky lo lt lv mk ml mn mr ms my nb ne nl or pa pl pt_BR pt_PT ro \
        ru si sk sl sq sr sr_Latn sv sw ta te th tr uk ur uz vi zh_CN zh_HK zh_TW zu
        """.split(separator: " ").map(String.init)

    /// `Edg/148.0.0.0` for prefix `Edg/`.
    private static func token(_ prefix: String, in userAgent: String) -> String? {
        userAgent.split(separator: " ").first { $0.hasPrefix(prefix) }.map(String.init)
    }

    private static func pair(_ main: String, _ worker: String?) -> String {
        guard let worker, worker != main else { return main }
        return "\(main) · Worker \(worker)"
    }

    private static func list(_ values: [Int]) -> String {
        values.map(String.init).joined(separator: "/")
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    // MARK: Probe

    /// The probe as one expression. `language` is only used to format the expected zone name, and
    /// `timeZones` only to ask Intl for their names.
    static func probeScript(language: String, timeZones: [String] = []) -> String {
        let json = { (values: [String]) in
            (try? JSONSerialization.data(withJSONObject: values)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        }
        return probeTemplate.replacingOccurrences(of: "__LANGUAGES__", with: json([language]))
            .replacingOccurrences(of: "__TIME_ZONES__", with: json(timeZones.filter { !$0.isEmpty }))
    }

    private static let probeTemplate = #"""
    (async () => {
      const [profileLanguage] = __LANGUAGES__;
      const timeZones = __TIME_ZONES__;
      const text = 'Cwm fjordbank glyphs vext quiz';
      const read = () => {
        let measureText = null, webGLVendor = null, webGLRenderer = null;
        try {
          const context = new OffscreenCanvas(16, 16).getContext('2d');
          context.font = '18pt Arial';
          measureText = context.measureText('Cwm fjordbank glyphs vext quiz').width;
        } catch (e) {}
        try {
          const gl = new OffscreenCanvas(1, 1).getContext('webgl');
          const info = gl.getExtension('WEBGL_debug_renderer_info');
          webGLVendor = gl.getParameter(info.UNMASKED_VENDOR_WEBGL);
          webGLRenderer = gl.getParameter(info.UNMASKED_RENDERER_WEBGL);
        } catch (e) {}
        const intl = Intl.DateTimeFormat().resolvedOptions();
        return {
          userAgent: navigator.userAgent, platform: navigator.platform,
          hardwareConcurrency: navigator.hardwareConcurrency, deviceMemory: navigator.deviceMemory ?? null,
          language: navigator.language, languages: Array.from(navigator.languages),
          timeZone: intl.timeZone, locale: intl.locale, dateString: String(new Date(2026, 0, 15, 12)),
          measureText, webGLVendor, webGLRenderer,
        };
      };
      const markersOf = (scope) => Object.getOwnPropertyNames(scope).filter((key) => /anybrowser/i.test(key))
        .concat(Object.getOwnPropertySymbols(scope).map(String).filter((name) => /anybrowser/i.test(name)));
      const settle = (start, timeout) => new Promise((resolve) => {
        const timer = setTimeout(() => resolve(null), timeout);
        start((value) => { clearTimeout(timer); resolve(value); });
      });

      const main = read();
      let clientHints = null;
      try {
        const data = navigator.userAgentData;
        const high = await data.getHighEntropyValues(['platformVersion', 'architecture', 'bitness', 'fullVersionList']);
        const brands = (list) => (list || []).map((item) => ({ brand: item.brand, version: item.version }));
        clientHints = {
          brands: brands(data.brands), fullVersionList: brands(high.fullVersionList), platform: data.platform,
          platformVersion: high.platformVersion || '', architecture: high.architecture || '',
          bitness: high.bitness || '', mobile: data.mobile,
        };
      } catch (e) {}

      let storage = null;
      try {
        const estimate = await navigator.storage.estimate();
        storage = {
          usage: Number(estimate.usage) || 0,
          quota: Number(estimate.quota) || 0,
          heapLimit: (globalThis.performance && performance.memory
            && Number(performance.memory.jsHeapSizeLimit)) || 0,
        };
      } catch (e) {}

      const draw = () => {
        const canvas = document.createElement('canvas');
        canvas.width = 240;
        canvas.height = 60;
        const context = canvas.getContext('2d');
        context.textBaseline = 'alphabetic';
        context.fillStyle = '#f60';
        context.fillRect(125, 1, 62, 20);
        context.fillStyle = '#069';
        context.font = '11pt Arial';
        context.fillText(text, 2, 15);
        context.fillStyle = 'rgba(102, 204, 0, 0.7)';
        context.font = '18pt Arial';
        context.fillText(text, 4, 45);
        return canvas.toDataURL();
      };
      const page = document.createElement('canvas').getContext('2d');
      page.font = '18pt Arial';

      const worker = await settle((done) => {
        try {
          const source = `postMessage((${read.toString()})());`;
          const thread = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
          thread.onmessage = (event) => { thread.terminate(); done(event.data); };
          thread.onerror = () => { thread.terminate(); done(null); };
        } catch (e) { done(null); }
      }, 5000);

      const frame = await settle((done) => {
        const token = String(Math.random());
        const html = '<!doctype html><script>(() => { const c = document.createElement("canvas").getContext("2d");'
          + ' c.font = "18pt Arial"; parent.postMessage({ token: ' + JSON.stringify(token) + ','
          + ' locale: Intl.DateTimeFormat().resolvedOptions().locale, dateString: String(new Date(2026, 0, 15, 12)),'
          + ' measureText: c.measureText(' + JSON.stringify(text) + ').width,'
          + ' markers: (' + markersOf.toString() + ')(window) }, "*"); })()<\/script>';
        const element = document.createElement('iframe');
        const listen = (event) => {
          if (!event.data || event.data.token !== token) return;
          window.removeEventListener('message', listen);
          element.remove();
          const { token: _, ...value } = event.data;
          done(value);
        };
        window.addEventListener('message', listen);
        element.src = URL.createObjectURL(new Blob([html], { type: 'text/html' }));
        document.body.appendChild(element);
      }, 5000);

      // The same four questions through matchMedia and through a style sheet: the two evaluators
      // must agree on every one. The margins keep the answers off the exact edges, so a scrollbar
      // or rounding cannot flip them.
      const media = (() => {
        try {
          const probe = document.createElement('div');
          probe.id = 'anybrowser-media-probe';
          const style = document.createElement('style');
          (document.head || document.documentElement).appendChild(style);
          (document.body || document.documentElement).appendChild(probe);
          const cssSays = () =>
            getComputedStyle(probe).getPropertyValue('--anybrowser-media').trim() === '1';
          const ask = (query) => {
            const js = matchMedia(query).matches;
            style.textContent = `@media ${query} { #anybrowser-media-probe { --anybrowser-media: 1 } }`;
            const css = cssSays();
            return { js, css };
          };
          const width = window.innerWidth, height = window.innerHeight;
          const value = {
            maxWidth: ask(`(max-width: ${width - 100}px)`),
            minWidth: ask(`(min-width: ${width + 100}px)`),
            minHeight: ask(`(min-height: ${height - 100}px)`),
            minResolution: ask(`(min-resolution: ${devicePixelRatio || 1}dppx)`),
          };
          probe.remove();
          style.remove();
          return value;
        } catch (e) { return null; }
      })();

      let expectedZoneName = null;
      try {
        expectedZoneName = new Intl.DateTimeFormat(profileLanguage || undefined, { timeZoneName: 'long' })
          .formatToParts(new Date(2026, 0, 15, 12)).find((part) => part.type === 'timeZoneName').value;
      } catch (e) {}
      const timeZoneNames = {};
      for (const zone of timeZones) {
        try {
          timeZoneNames[zone] = new Intl.DateTimeFormat('en', { timeZone: zone }).resolvedOptions().timeZone;
        } catch (e) {}
      }

      const sampleAudio = () => settle((done) => {
        try {
          const Ctx = window.OfflineAudioContext || window.webkitOfflineAudioContext;
          if (!Ctx) return done(null);
          const ctx = new Ctx(1, 5000, 44100);
          const osc = ctx.createOscillator();
          osc.type = 'triangle';
          osc.frequency.value = 10000;
          const comp = ctx.createDynamicsCompressor();
          comp.threshold.value = -50;
          comp.knee.value = 40;
          comp.ratio.value = 12;
          comp.attack.value = 0;
          comp.release.value = 0.25;
          osc.connect(comp);
          comp.connect(ctx.destination);
          osc.start(0);
          ctx.oncomplete = (ev) => {
            try {
              const ch = ev.renderedBuffer.getChannelData(0);
              let sum = 0;
              for (let i = 4500; i < 5000; i++) sum += Math.abs(ch[i]);
              done(sum);
            } catch (e) { done(null); }
          };
          ctx.startRendering();
        } catch (e) { done(null); }
      }, 1500);

      const audio1 = await sampleAudio();
      const audio2 = audio1 !== null ? await sampleAudio() : null;

      let adBlockDetected = false;
      try {
        const decoy = document.createElement('div');
        decoy.className = 'adsbox';
        decoy.innerHTML = '&nbsp;';
        decoy.style.position = 'absolute';
        decoy.style.left = '-9999px';
        document.body.appendChild(decoy);
        adBlockDetected = decoy.offsetHeight === 0 || getComputedStyle(decoy).display === 'none';
        decoy.remove();
      } catch (e) {}

      let cpuArchByte = 0;
      try {
        const f = new Float32Array(1);
        const u = new Uint8Array(f.buffer);
        f[0] = Infinity;
        f[0] = f[0] - f[0];
        cpuArchByte = u[3];
      } catch (e) {}

      const canStore = (fn) => { try { return Boolean(fn()); } catch (e) { return false; } };
      let colorGamut = null;
      try {
        for (const g of ['rec2020', 'p3', 'srgb']) {
          if (matchMedia(`(color-gamut: ${g})`).matches) { colorGamut = g; break; }
        }
      } catch (e) {}
      let hdrSupported = null;
      try { hdrSupported = matchMedia('(dynamic-range: high)').matches; } catch (e) {}

      const sift = {
        webdriver: Boolean(navigator.webdriver),
        outerWidth: window.outerWidth || 0,
        outerHeight: window.outerHeight || 0,
        notificationPermission: (typeof Notification !== 'undefined' && Notification.permission) || 'unknown',
        pluginsCount: navigator.plugins ? navigator.plugins.length : 0,
        mimeTypesCount: navigator.mimeTypes ? navigator.mimeTypes.length : 0,
        pdfViewerEnabled: Boolean(navigator.pdfViewerEnabled),
        vendor: navigator.vendor || '',
        productSub: navigator.productSub || '',
        maxTouchPoints: navigator.maxTouchPoints || 0,
        touchEventSupported: (() => { try { document.createEvent('TouchEvent'); return true; } catch (e) { return false; } })(),
        cpuArchByte,
        audioFingerprint: audio1,
        audioStable: audio1 !== null && audio2 !== null ? audio1 === audio2 : null,
        adBlockDetected,
        cookieEnabled: Boolean(navigator.cookieEnabled),
        localStorageEnabled: canStore(() => window.localStorage),
        sessionStorageEnabled: canStore(() => window.sessionStorage),
        indexedDBEnabled: canStore(() => window.indexedDB),
        colorGamut,
        hdrSupported,
      };

      return {
        main, worker, frame, clientHints, media,
        screen: { width: screen.width, height: screen.height, availWidth: screen.availWidth,
          availHeight: screen.availHeight, colorDepth: screen.colorDepth, devicePixelRatio,
          availTop: screen.availTop ?? null, availLeft: screen.availLeft ?? null },
        window: { outerWidth: window.outerWidth, outerHeight: window.outerHeight,
          innerWidth: window.innerWidth, innerHeight: window.innerHeight },
        storage,
        canvasMeasureText: page.measureText(text).width,
        canvasStable: draw() === draw(),
        markers: markersOf(window),
        expectedZoneName, timeZoneNames, sift,
      };
    })()
    """#
}

/// A one-page HTTP server on a random loopback port for the self-check tab.
private final class ProbePage: @unchecked Sendable {
    let url: URL
    private let listener: NWListener

    private init(listener: NWListener, url: URL) {
        self.listener = listener
        self.url = url
    }

    static func start() async throws -> ProbePage {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "anybrowser.selfcheck.page")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { _, _, _, _ in
                let body = "<!doctype html><meta charset=utf-8><title>Self check</title><body></body>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Cache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    if let port = listener.port?.rawValue {
                        continuation.resume(returning: port)
                    } else {
                        listener.cancel()
                        continuation.resume(throwing: ProfileError.invalid("自检页面没有可用端口。"))
                    }
                case .failed(let error), .waiting(let error):
                    guard once.claim() else { return }
                    listener.cancel()
                    continuation.resume(throwing: ProfileError.invalid("无法启动自检页面：\(error.localizedDescription)"))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return ProbePage(listener: listener, url: URL(string: "http://127.0.0.1:\(port)/")!)
    }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.cancel()
    }
}
