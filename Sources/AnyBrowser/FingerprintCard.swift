import AnyBrowserCore
import SwiftUI

/// Fingerprint fields, random generation and spoofing adjustments.
struct FingerprintCard: View {
    @Binding var draft: ProfileDraft
    @ObservedObject var workbench: Workbench
    @ObservedObject private var languageStore = PreferredLanguageStore.shared

    @State private var showRandomizer = false
    @State private var showPresets = false
    @State private var randomFields: Set<FingerprintField> = [.seed]
    @State private var confirmingRegeneration = false
    @State private var confirmingResetAndRandomize = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkbenchCard {
                HStack(alignment: .center, spacing: 12) {
                    CardHeading(title: "浏览器指纹", icon: "switch.2")
                    Spacer(minLength: 1)
                    Button {
                        confirmingResetAndRandomize = true
                    } label: {
                        Label("重置且随机指纹", systemImage: "arrow.counterclockwise.circle")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.primary))
                    .disabled(workbench.isBusy(draft.profile.id) || workbench.saved == nil)
                    .help(workbench.saved == nil ? "先保存这个新 Profile。" : "停止并清空此 Profile 的全部网站登录与数据，再换新身份启动。")
                    .accessibilityIdentifier("reset-and-randomize")
                    .alert("重置且随机指纹？", isPresented: $confirmingResetAndRandomize) {
                        Button("重置并启动", role: .destructive) {
                            Task { await workbench.resetAndRandomize() }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text(resetAndRandomizeWarning)
                    }
                    Button {
                        showPresets.toggle()
                    } label: {
                        Label("身份模板", systemImage: "person.crop.rectangle")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .accessibilityIdentifier("identity-presets")
                    .popover(isPresented: $showPresets, arrowEdge: .bottom) {
                        presetMenu
                    }
                    Button {
                        showRandomizer.toggle()
                    } label: {
                        Label("随机生成", systemImage: "shuffle")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .accessibilityIdentifier("randomize-profile")
                    .popover(isPresented: $showRandomizer, arrowEdge: .bottom) {
                        randomizer
                    }
                    Button {
                        // A Profile that was never saved has no site data to lose.
                        if workbench.saved == nil {
                            Task { await workbench.regenerateIdentity() }
                        } else {
                            confirmingRegeneration = true
                        }
                    } label: {
                        Label(workbench.isRegenerating(draft.profile.id) ? "生成中…" : "整套重新生成",
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(workbench.isBusy(draft.profile.id))
                    .accessibilityIdentifier("regenerate-identity")
                    .alert("整套重新生成身份？", isPresented: $confirmingRegeneration) {
                        Button("生成新身份", role: .destructive) {
                            Task { await workbench.regenerateIdentity() }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text(regenerationWarning)
                    }
                }
                HStack(spacing: 8) {
                    Text("「重置且随机指纹」停止浏览器、清空此 Profile 的全部网站登录与数据，再以全新身份启动；「整套重新生成」只换身份，数据在保存时才清除。")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let phase = workbench.resetPhase(draft.profile.id) {
                        ProgressView()
                            .controlSize(.small)
                        Text(phase.progress)
                            .accessibilityIdentifier("reset-and-randomize-phase")
                    }
                }
                .font(.system(size: 12))
                .foregroundColor(WorkbenchPalette.muted)
                fingerprintFields
                deviceIdentityRow
                identitySummary
                consistencyWarnings
            }

            WorkbenchCard {
                CardHeading(title: "指纹改写项", icon: "slider.horizontal.3")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 180), spacing: 12)],
                          alignment: .leading, spacing: 10) {
                    ForEach(FingerprintAdjustment.allCases, id: \.self) { adjustment in
                        Toggle(adjustment.title, isOn: adjustmentBinding(adjustment))
                            .toggleStyle(.checkbox)
                            .disabled(adjustment == .gpu && draft.profile.fingerprint.platform == .linux)
                            .accessibilityIdentifier("adjustment-\(adjustment.rawValue)")
                    }
                }
                Text("新建 Profile 会自动生成一套身份；「整套重新生成」会换设备标识、种子、语言/时区、CPU 与字体表，保存时清除此 Profile 的网站数据。设备内存和 WebGL 显卡由内核按种子决定。")
                    .font(.system(size: 12))
                    .foregroundColor(WorkbenchPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Label("屏幕分辨率、色深和字体由页面层注入，语音列表和 WebGPU 显卡仍由宿主决定；未配置时所有 Profile 都报本机值，网站可以据此把它们关联起来。",
                      systemImage: "desktopcomputer")
                    .font(.system(size: 12))
                    .foregroundColor(WorkbenchPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("host-shared-traits")
            }
        }
        .onChange(of: draft.profile.fingerprint.platform) { _ in
            draft.profile.fingerprint.adaptToPlatform()
        }
        .onChange(of: draft.profile.fingerprint.brand) { brand in
            if brand == nil { draft.profile.fingerprint.brandVersion = "" }
        }
    }

    /// What "重置且随机指纹" deletes, and what replaces the identity: everything, at once.
    private var resetAndRandomizeWarning: String {
        let when = workbench.state(for: draft.profile.id).isRunning ? "先停止它的浏览器，" : ""
        return "将\(when)删除此 Profile 的全部网站数据：Cookie、Local Storage 与 Session Storage、"
            + "IndexedDB、Service Worker、HTTP 缓存和 Code Cache，以及会话，所有网站都要重新登录；"
            + "随后换一个新的设备标识、种子、内存、屏幕与字体组合、语言/时区和隐私姿态，立即以新身份启动。"
            + "偏好设置，以及扩展存放在 chrome.storage、IndexedDB 和 Cache Storage 里的数据保留。"
    }

    /// What saving a new identity deletes, and when: a running browser is cleared only once it has quit.
    private var regenerationWarning: String {
        let when = workbench.state(for: draft.profile.id).isRunning
            ? "点击「保存并重启」后，浏览器先退出，再清除"
            : "保存后立即清除"
        return "将换掉设备标识、种子、语言/时区、CPU 与字体表。\(when)此 Profile 的全部网站数据：Cookie、Local Storage 与 Session Storage、"
            + "IndexedDB、Service Worker、HTTP 缓存和 Code Cache，所有网站都要重新登录；偏好设置，以及扩展存放在 chrome.storage、"
            + "IndexedDB 和 Cache Storage 里的数据保留，扩展的 Local Storage 和文件系统（OPFS）数据会一并清除。"
            + "放弃修改则不删除任何数据。"
    }

    private var fingerprintFields: some View {
        LazyVGrid(columns: EditorInput.columns, alignment: .leading, spacing: 12) {
            EditorPicker(title: "平台", identifier: "fingerprint-platform",
                         selection: $draft.profile.fingerprint.platform,
                         choices: [(nil, "引擎默认")] + BrowserPlatform.allCases.map { (Optional($0), $0.title) })
            EditorInput("平台版本",
                        placeholder: draft.profile.fingerprint.platform == nil ? "先选择平台" : "引擎默认",
                        value: $draft.profile.fingerprint.platformVersion, identifier: "platform-version")
                .disabled(draft.profile.fingerprint.platform == nil)
            EditorPicker(title: "浏览器品牌", identifier: "fingerprint-brand",
                         selection: $draft.profile.fingerprint.brand,
                         choices: [(nil, "引擎默认")] + BrowserBrand.allCases.map { (Optional($0), Self.title($0)) })
            EditorInput("品牌版本", placeholder: brandVersionPlaceholder,
                        value: $draft.profile.fingerprint.brandVersion, identifier: "brand-version")
                .disabled(draft.profile.fingerprint.brand == nil)
            EditorInput("指纹种子", placeholder: "输入整数",
                        value: $draft.seedText, identifier: "fingerprint-seed", numeric: true)
            EditorInput("逻辑 CPU", placeholder: "由种子计算",
                        value: $draft.cpuText, identifier: "cpu-count", numeric: true)
            EditorInput("语言", placeholder: languageStore.activeLanguage ?? "如 en-US",
                        value: $draft.profile.fingerprint.language, identifier: "fingerprint-language")
            EditorInput("时区", placeholder: "如 Asia/Shanghai",
                        value: $draft.profile.fingerprint.timeZone, identifier: "fingerprint-time-zone")
        }
    }

    /// Read-only: the Stripe device id pages see, shortened; hovering reveals the whole value.
    private var deviceIdentityRow: some View {
        let identity = DeviceIdentity.effective(draft.preview)
        return VStack(alignment: .leading, spacing: 4) {
            Text("设备标识")
                .font(.system(size: 12, weight: .medium))
            Text(verbatim: "\(identity.prefix(8))…")
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(WorkbenchPalette.ink)
                .textSelection(.enabled)
                .help(identity)
            Text("「整套重新生成」会换一个新的。")
                .font(.system(size: 11))
                .foregroundColor(WorkbenchPalette.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("设备标识")
        .accessibilityValue(identity)
        .accessibilityIdentifier("device-identity")
    }

    /// Opera and Vivaldi identities only change the UA string; the engine gives UA-CH no brand for them.
    private static func title(_ brand: BrowserBrand) -> String {
        switch brand {
        case .opera, .vivaldi: return "\(brand.rawValue)（实验性）"
        case .chrome, .edge: return brand.rawValue
        }
    }

    /// What the engine reports for the draft as typed: memory and an unset CPU count come from the seed.
    private var identitySummary: some View {
        let fingerprint = draft.preview.fingerprint
        let hardware = workbench.engineVersion.flatMap(EngineHardwareTable.forEngine) ?? .bundled
        let platform = fingerprint.platform.map {
            $0.title + (fingerprint.platformVersion.isEmpty ? "" : " \(fingerprint.platformVersion)")
        } ?? "引擎默认"
        let brand = fingerprint.brand.map {
            $0.rawValue + (fingerprint.brandVersion.isEmpty ? "" : " \(fingerprint.brandVersion)")
        } ?? "引擎默认"
        let screen = fingerprint.screenWidth.flatMap { width in
            fingerprint.screenHeight.map { height in
                let scale = fingerprint.deviceScaleFactor.map { String(format: "%g", $0) } ?? "?"
                return "\(width)×\(height) @\(scale)x · \(fingerprint.colorDepth ?? 24)bit"
            }
        } ?? "跟随本机"
        let hasScreen = fingerprint.screenWidth != nil && fingerprint.screenHeight != nil
        let languages = fingerprint.languages?.joined(separator: ", ")
            ?? (fingerprint.language.isEmpty ? "跟随本机" : fingerprint.language)
        let locale = "\(languages) · \(fingerprint.timeZone.isEmpty ? "本机时区" : fingerprint.timeZone)"
        let fonts = fingerprint.fontProfile.map {
            $0.platform == .macOS ? "macOS 字体（宿主）" : "\($0.title)（待引擎）"
        } ?? "宿主字体"
        let fontSpoofed = fingerprint.adjustments.contains(.font)
        let memory = "\(hardware.deviceMemory(seed: fingerprint.seed)) GB"
        let cpu = fingerprint.cpuCount.map { "\($0) 个逻辑 CPU" }
            ?? "\(hardware.defaultCPUCount(seed: fingerprint.seed)) 个逻辑 CPU（由种子决定）"
        return VStack(alignment: .leading, spacing: 4) {
            Text("身份摘要")
                .font(.system(size: 12, weight: .semibold))
            Text("\(platform) · \(brand) · \(cpu)")
            Text(locale)
            Text("屏幕 \(screen)")
            Text(hasScreen ? "由页面层注入，当前内核参数不生效。"
                 : "没有屏幕值：所有 Profile 会报同一块本机屏幕。")
                .font(.system(size: 11))
            Text("字体 \(fonts)")
                .foregroundColor(fontSpoofed ? WorkbenchPalette.muted : WorkbenchPalette.amber)
            if fingerprint.fontProfile != nil {
                Text(fontSpoofed
                     ? "由当前内核按平台增删本机字体，不是真实平台字体表。"
                     : "「字体」改写未开，网页仍会读到本机字体；打开后也只是按平台增删本机字体，不是真实平台字体表。")
                    .font(.system(size: 11))
                    .foregroundColor(fontSpoofed ? WorkbenchPalette.muted : WorkbenchPalette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !fontSpoofed {
                Text("「字体」改写未开，网页会读到本机字体表。")
                    .font(.system(size: 11))
                    .foregroundColor(WorkbenchPalette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("设备内存 \(memory) · 种子 \(fingerprint.seed)")
        }
        .font(.system(size: 12))
        .foregroundColor(WorkbenchPalette.muted)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("identity-summary")
    }

    private var brandVersionPlaceholder: String {
        switch draft.profile.fingerprint.brand {
        case nil: return "先选择品牌"
        case .opera, .vivaldi: return "请输入版本"
        case .chrome, .edge: return "引擎默认"
        }
    }

    /// Hints only: a mismatch never blocks saving or launching.
    @ViewBuilder private var consistencyWarnings: some View {
        let issues = draft.preview.consistencyIssues(engineVersion: workbench.engineVersion,
                                                     exit: workbench.knownExit(for: draft),
                                                     context: workbench.consistencyContext(for: draft.profile.id))
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(issues) { issue in
                    Label(issue.message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("consistency-\(issue.id)")
                    // Only the CPU count changes; the seed, and with it every other value, stays.
                    if issue.id == "hardware-impossible",
                       let cpus = draft.preview.fingerprint.suggestedCPUCount(engineVersion: workbench.engineVersion) {
                        Button("改为 \(cpus) 个逻辑 CPU") { draft.cpuText = String(cpus) }
                            .font(.system(size: 12))
                            .accessibilityIdentifier("consistency-fix-cpu")
                    }
                }
            }
        }
    }

    private var presetMenu: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("套用身份模板")
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("调整平台、版本、品牌、CPU 和改写项，保留种子、语言和时区。标为实验性的模板在这版内核上无法完全自洽：字体、语音列表和 WebGPU 显卡仍是本机 macOS 的。")
                .font(.system(size: 12))
                .foregroundColor(WorkbenchPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
            ForEach(IdentityPreset.all) { preset in
                Button {
                    apply(preset)
                } label: {
                    Text(preset.title)
                        .foregroundColor(preset.isExperimental ? WorkbenchPalette.amber : WorkbenchPalette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                .accessibilityIdentifier("identity-preset-\(preset.id)")
            }
        }
        .padding(20)
        .frame(width: 280)
    }

    private func apply(_ preset: IdentityPreset) {
        showPresets = false
        preset.apply(to: &draft.profile.fingerprint)
        // The preset's own display may already be another Profile's; move off it.
        if let store = workbench.store, let combination = ScreenFontCombination(draft.profile.fingerprint),
           store.takenScreenFontCombinations.contains(combination) {
            ProfileLibrary.freshCombination(in: &draft.profile.fingerprint,
                                            excluding: store.takenScreenFontCombinations)
        }
        draft.cpuText = draft.profile.fingerprint.cpuCount.map(String.init) ?? ""
        workbench.notice = Workbench.Notice(text: "已套用「\(preset.title)」，保存后应用。")
    }

    private var randomizer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择随机生成的字段")
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: EditorInput.columns, alignment: .leading, spacing: 10) {
                ForEach(FingerprintField.allCases, id: \.self) { field in
                    Toggle(field.title, isOn: randomBinding(field))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("randomize-field-\(field.rawValue)")
                }
            }
            Text("语言与时区成对生成；Canvas 与元素坐标始终开启，GPU 按平台开启，非 macOS 不启用字体伪装。")
                .font(.system(size: 11))
                .foregroundColor(WorkbenchPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button(randomFields == Set(FingerprintField.allCases) ? "取消全选" : "全选") {
                    let all = Set(FingerprintField.allCases)
                    randomFields = randomFields == all ? [] : all
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                Spacer()
                Button("生成预览") {
                    showRandomizer = false
                    _ = workbench.randomize(randomFields)
                }
                .buttonStyle(WorkbenchButtonStyle(.primary))
                .disabled(randomFields.isEmpty)
                .accessibilityIdentifier("apply-randomization")
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func adjustmentBinding(_ value: FingerprintAdjustment) -> Binding<Bool> {
        Binding(
            get: { draft.profile.fingerprint.adjustments.contains(value) },
            set: { isOn in
                if isOn {
                    draft.profile.fingerprint.adjustments.insert(value)
                } else {
                    draft.profile.fingerprint.adjustments.remove(value)
                }
            }
        )
    }

    private func randomBinding(_ field: FingerprintField) -> Binding<Bool> {
        Binding(
            get: { randomFields.contains(field) },
            set: { isOn in
                if isOn {
                    randomFields.insert(field)
                } else {
                    randomFields.remove(field)
                }
            }
        )
    }
}
