import AnyBrowserCore
import SwiftUI
import UniformTypeIdentifiers

/// Minimalist, high-signal network & proxy card:
/// 1. Compact status summary (route + gate badge + pause/recheck)
/// 2. Streamlined route editor (collapsed 1-line transit hops + smart-paste exit editor)
/// 3. Single action & policy bar (check exit, align timezone, compact Policy popover for guard & language)
/// 4. Inline probe result
struct ProxyCard: View {
    @Binding var draft: ProfileDraft
    @ObservedObject var workbench: Workbench
    @ObservedObject private var templateStore = TransitTemplateStore.shared
    @ObservedObject private var languageStore = PreferredLanguageStore.shared

    @State private var showingTemplatesSheet = false
    @State private var showingPolicyPopover = false
    @State private var templateSeedURL = ""
    @State private var expandedTransits: Set<Int> = []
    @State private var dropTargetedHop: Int?

    private var center: ProxyCenter { workbench.proxyCenter }
    private var check: ProxyCenter.Check? { center.check(for: draft.profile.id, proxy: draft.profile.proxySpec) }
    private var proxyLibrary: ProxyLibrary? { workbench.coordinator?.proxyLibrary }
    private var runState: BrowserRunState { workbench.state(for: draft.profile.id) }
    private var activeSharedPort: Int? { workbench.sharedRelayPort(for: draft.profile.id) }
    private var isRelayActive: Bool { runState.isRunning || activeSharedPort != nil }
    private var gateStatus: ProfileGateStatus { workbench.gateStatus(for: draft.profile.id) }
    private var isChainedMode: Bool { !draft.profile.transitProxies.isEmpty }
    private var hasProxyAddress: Bool { !draft.profile.proxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var parsedChain: ProxyChain? {
        try? draft.profile.proxyChain()
    }

    private var chainValidationError: String? {
        let hasAny = hasProxyAddress || draft.profile.transitProxies.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard hasAny else { return nil }
        do {
            _ = try draft.profile.proxyChain()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var body: some View {
        WorkbenchCard {
            headerRow
            summaryPanel
            routeEditor
            if let validationError = chainValidationError {
                ErrorLabel(validationError)
            }
            actionRow
            result
            sharedExit
        }
        .onChange(of: draft.profile.proxySpec) { center.proxyChanged(draft.profile.id, to: $0) }
        .onChange(of: draft.profile.id) { _ in expandedTransits = [] }
        .sheet(isPresented: $showingTemplatesSheet) {
            TransitTemplatesSheet(store: templateStore, initialURL: templateSeedURL)
        }
    }

    // MARK: 1. Header & Mode Switch

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            CardHeading(title: "网络与代理", icon: "network")
            Spacer(minLength: 8)
            Picker("连接方式", selection: chainModeBinding) {
                Text("单节点").tag(false)
                Text("链式代理").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 164)
            .accessibilityIdentifier("proxy-route-mode")
        }
    }

    private var chainModeBinding: Binding<Bool> {
        Binding {
            isChainedMode
        } set: { chained in
            if chained {
                if draft.profile.transitProxies.isEmpty {
                    let defaultURL = templateStore.defaultHopURL
                    draft.profile.transitProxies = [defaultURL]
                    expandedTransits = defaultURL.isEmpty ? [0] : []
                }
            } else {
                draft.profile.transitProxies = []
                expandedTransits = []
            }
        }
    }

    // MARK: 2. Compact Status Summary

    private var summaryPanel: some View {
        let badge = statusBadge
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(badge.tint.opacity(0.14))
                        .frame(width: 34, height: 34)
                    if case .checking = gateStatus, isRelayActive {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: badge.icon)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(badge.tint)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(summaryTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(summarySubtitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(WorkbenchPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if isRelayActive && draft.profile.proxyGuard.enabled && hasProxyAddress {
                        gateActionButtons
                    }
                    Text(badge.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(badge.tint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(badge.tint.opacity(0.12), in: Capsule())
                        .overlay(Capsule().strokeBorder(badge.tint.opacity(0.28), lineWidth: 1))
                        .accessibilityIdentifier("proxy-gate-badge")
                }
            }

            if isRelayActive, case let .tripped(reason, _, nextRetryAt, policyViolation) = gateStatus {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "bolt.slash.fill")
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.danger)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reason)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(WorkbenchPalette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let nextRetryAt, !policyViolation {
                            Text("将于 \(Self.when(nextRetryAt)) 自动复检；仅恢复原锁定 IP 时放行。")
                                .font(.system(size: 11))
                                .foregroundColor(WorkbenchPalette.muted)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkbenchPalette.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(WorkbenchPalette.danger.opacity(0.25), lineWidth: 1)
                }
                .accessibilityIdentifier("proxy-gate-tripped-banner")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(WorkbenchPalette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(badge.borderColor, lineWidth: 1)
        }
    }

    @ViewBuilder private var gateActionButtons: some View {
        switch gateStatus {
        case .open:
            Button {
                workbench.pauseNetwork(draft.profile.id)
            } label: {
                Label("暂停外网", systemImage: "pause.fill")
            }
            .buttonStyle(WorkbenchButtonStyle(.quiet))
            .help("立即切断当前 Profile 的所有外部网络连接")
            .accessibilityIdentifier("proxy-gate-pause")
        case .paused, .tripped:
            Button {
                Task { await workbench.recheckNetwork(draft.profile.id) }
            } label: {
                Label("复检并恢复", systemImage: "arrow.clockwise")
            }
            .buttonStyle(WorkbenchButtonStyle(.primary))
            .help("重新验证出口 IP；仅当与锁定 IP 完全一致且非大陆时放行")
            .accessibilityIdentifier("proxy-gate-resume")
        case .checking, .unprotected:
            EmptyView()
        }
    }

    private var statusBadge: (label: String, icon: String, tint: Color, borderColor: Color) {
        if !hasProxyAddress {
            return ("直连", "network", WorkbenchPalette.muted, WorkbenchPalette.rule)
        }
        if !draft.profile.proxyGuard.enabled {
            return ("未开熔断", "shield.slash", WorkbenchPalette.amber, WorkbenchPalette.amber.opacity(0.35))
        }
        if isRelayActive {
            switch gateStatus {
            case .open:
                return ("已放行", "checkmark.shield.fill", WorkbenchPalette.green, WorkbenchPalette.green.opacity(0.35))
            case .checking:
                return ("验证中", "arrow.triangle.2.circlepath", WorkbenchPalette.amber, WorkbenchPalette.amber.opacity(0.35))
            case .paused:
                return ("已暂停", "pause.circle.fill", WorkbenchPalette.amber, WorkbenchPalette.amber.opacity(0.4))
            case .tripped:
                return ("已熔断", "bolt.slash.fill", WorkbenchPalette.danger, WorkbenchPalette.danger.opacity(0.45))
            case .unprotected:
                return ("待重启生效", "exclamationmark.shield", WorkbenchPalette.amber, WorkbenchPalette.amber.opacity(0.35))
            }
        }
        let pinned = draft.profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        return pinned.isEmpty
            ? ("待绑定 IP", "lock.open", WorkbenchPalette.amber, WorkbenchPalette.rule)
            : ("已锁定 IP", "lock.shield.fill", WorkbenchPalette.green, WorkbenchPalette.rule)
    }

    private var summaryTitle: String {
        if !hasProxyAddress { return "直连系统网络" }
        let pinned = draft.profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRelayActive, case .open(let ip, _, _, _) = gateStatus {
            return "出口已锁定 · \(ip)"
        }
        if !pinned.isEmpty {
            return "锁定静态出口 · \(pinned)"
        }
        if let chain = parsedChain {
            return chain.isChained ? "链式代理（\(chain.hops.count) 跳）" : "单节点代理"
        }
        return "代理地址待修正"
    }

    private var summarySubtitle: String {
        if !hasProxyAddress { return "留空使用 macOS 系统网络" }
        let sharedTag = activeSharedPort.map { "共享 127.0.0.1:\($0) · " } ?? ""
        if isRelayActive, case .open(_, let country, let checkedAt, _) = gateStatus {
            let region = country.isEmpty ? "" : "\(Locale(identifier: "zh_CN").localizedString(forRegionCode: country) ?? country) · "
            return "\(sharedTag)\(region)巡检于 \(Self.when(checkedAt))"
        }
        if let chain = parsedChain {
            return "\(sharedTag)\(chain.summary)"
        }
        return "支持直接粘贴 IP:端口:账号:密码"
    }

    // MARK: 3. Streamlined Route Editor

    @ViewBuilder private var routeEditor: some View {
        if !isChainedMode {
            ProxyNodeEditor(
                text: $draft.profile.proxy,
                allowHTTPS: true,
                hostPlaceholder: "主机 / IP（留空直连，支持粘贴 IP:端口:账号:密码）",
                portPlaceholder: "端口",
                identifierPrefix: "profile-proxy",
                libraryEntries: proxyLibrary?.entries ?? []
            )
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(draft.profile.transitProxies.indices, id: \.self) { index in
                    transitHopRow(at: index)
                }

                // Exit hop (always last in traffic order)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        hopIndexBadge(draft.profile.transitProxies.count + 1, isExit: true)
                        Text("最终出口")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer(minLength: 4)
                        if draft.profile.transitProxies.count < 4 {
                            Button {
                                let newIndex = draft.profile.transitProxies.count
                                draft.profile.transitProxies.append("")
                                expandedTransits.insert(newIndex)
                            } label: {
                                Label("加一跳中转", systemImage: "plus")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(WorkbenchPalette.muted)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("proxy-add-transit")
                        }
                    }
                    ProxyNodeEditor(
                        text: $draft.profile.proxy,
                        allowHTTPS: false,
                        hostPlaceholder: "落地主机 / IP（支持粘贴 IP:端口:账号:密码）",
                        portPlaceholder: "端口",
                        identifierPrefix: "profile-proxy",
                        libraryEntries: proxyLibrary?.entries ?? []
                    )
                }
                .padding(12)
                .background(WorkbenchPalette.green.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WorkbenchPalette.green.opacity(0.28), lineWidth: 1)
                }
            }
        }
    }

    /// Transit hop: collapsed to a crisp 1-line summary when already configured (e.g. `1 Clash · http://127.0.0.1:7890`),
    /// expanding into `ProxyNodeEditor` only when empty or when the user clicks "编辑".
    private func transitHopRow(at index: Int) -> some View {
        let raw = draft.profile.transitProxies.indices.contains(index) ? draft.profile.transitProxies[index] : ""
        let parsed = try? ProxyEndpoint.parse(raw)
        let isExpanded = expandedTransits.contains(index) || parsed == nil
        let isDropTarget = dropTargetedHop == index
        let matchedTemplate = parsed.flatMap { ep in
            templateStore.templates.first { $0.url == ep.url }
        }
        let hopTitle = draft.profile.transitProxies.count > 1 ? "中转 \(index + 1)" : "中转"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                hopIndexBadge(index + 1, isExit: false)
                Text(matchedTemplate?.name ?? hopTitle)
                    .font(.system(size: 12, weight: .semibold))
                if !isExpanded, let ep = parsed {
                    Text(verbatim: ep.server)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(WorkbenchPalette.muted)
                        .lineLimit(1)
                    if ep.hasCredentials {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10))
                            .foregroundColor(WorkbenchPalette.muted)
                    }
                }
                Spacer(minLength: 4)
                transitTemplateMenu(for: index, currentRaw: raw)
                if parsed != nil {
                    Button(isExpanded ? "收起" : "编辑") {
                        if isExpanded {
                            expandedTransits.remove(index)
                        } else {
                            expandedTransits.insert(index)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(WorkbenchPalette.muted)
                }
                Button {
                    removeTransit(at: index)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(WorkbenchPalette.muted)
                }
                .buttonStyle(.plain)
                .help("移除此中转节点")
                .accessibilityLabel("移除\(hopTitle)")
            }

            if isExpanded {
                ProxyNodeEditor(
                    text: transitBinding(at: index),
                    allowHTTPS: index == 0,
                    hostPlaceholder: index == 0 ? "例如 127.0.0.1（或粘贴 127.0.0.1:7890）" : "中转主机 / IP",
                    portPlaceholder: index == 0 ? "7890" : "端口",
                    identifierPrefix: "profile-transit-\(index)",
                    libraryEntries: proxyLibrary?.entries ?? []
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, isExpanded ? 12 : 9)
        .background(WorkbenchPalette.field.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isDropTarget ? Color.accentColor : WorkbenchPalette.rule, lineWidth: isDropTarget ? 2 : 1)
        }
        .onDrop(of: [UTType.plainText], isTargeted: Binding(
            get: { isDropTarget },
            set: { targeted in
                if targeted { dropTargetedHop = index }
                else if dropTargetedHop == index { dropTargetedHop = nil }
            }
        )) { providers in
            guard let provider = providers.first else { return false }
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let dropped = object as? String,
                      let smart = ProxyEndpoint.smartParse(dropped) else { return }
                DispatchQueue.main.async {
                    if draft.profile.transitProxies.indices.contains(index) {
                        draft.profile.transitProxies[index] = smart.endpoint.url
                        expandedTransits.remove(index)
                    }
                }
            }
            return true
        }
    }

    private func hopIndexBadge(_ number: Int, isExit: Bool) -> some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(isExit ? .white : WorkbenchPalette.ink)
            .frame(width: 20, height: 20)
            .background(isExit ? WorkbenchPalette.green : WorkbenchPalette.iconSurface, in: Circle())
    }

    private func transitTemplateMenu(for index: Int, currentRaw: String) -> some View {
        Menu {
            ForEach(templateStore.templates) { template in
                Button {
                    if draft.profile.transitProxies.indices.contains(index) {
                        draft.profile.transitProxies[index] = template.url
                        expandedTransits.remove(index)
                    }
                } label: {
                    if templateStore.isDefault(template) {
                        Label(template.displayBadge, systemImage: "star.fill")
                    } else {
                        Text(template.displayBadge)
                    }
                }
            }
            if !currentRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                Button("将当前节点存为模板…") {
                    templateSeedURL = currentRaw
                    showingTemplatesSheet = true
                }
            }
            Divider()
            Button("管理中转模板…") {
                templateSeedURL = ""
                showingTemplatesSheet = true
            }
        } label: {
            Label("模板", systemImage: "bookmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(WorkbenchPalette.muted)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换中转模板或固定默认第 1 跳")
        .accessibilityIdentifier("transit-templates-manage")
    }

    // MARK: 4. Action Row + Compact Policy Popover

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                Task { await checkAndRecord(draft.profile) }
            } label: {
                Label("检测出口", systemImage: "antenna.radiowaves.left.and.right")
            }
            .buttonStyle(WorkbenchButtonStyle(.neutral))
            .accessibilityIdentifier("check-proxy")
            .help("查询真实出口 IP，并在未绑定时自动锁定非大陆静态出口")
            .disabled(check == .checking || chainValidationError != nil)

            Button {
                Task { await fillFromExit() }
            } label: {
                Label(languageStore.isEnabled ? "对齐时区" : "对齐时区和语言", systemImage: "globe")
            }
            .buttonStyle(WorkbenchButtonStyle(.quiet))
            .accessibilityIdentifier("fill-from-exit")
            .help(languageStore.activeLanguage.map { "按出口 IP 填写时区，浏览器语言保持固定为 \($0)" }
                  ?? "按出口 IP 自动填写时区和当地语言")
            .disabled(check == .checking || chainValidationError != nil)

            Spacer(minLength: 4)

            Button {
                showingPolicyPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: policySummaryIcon)
                        .font(.system(size: 11))
                        .foregroundColor(policySummaryTint)
                    Text(policySummaryText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(WorkbenchPalette.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(WorkbenchPalette.muted)
                }
            }
            .buttonStyle(WorkbenchButtonStyle(.quiet))
            .popover(isPresented: $showingPolicyPopover, arrowEdge: .bottom) {
                policyPopover
            }
            .help("调整静态 IP 熔断、私网拦截与固定浏览器语言策略")
            .accessibilityIdentifier("proxy-policy-button")
        }
    }

    private var policySummaryIcon: String {
        if hasProxyAddress && draft.profile.proxyGuard.enabled { return "lock.shield" }
        return "slider.horizontal.3"
    }

    private var policySummaryTint: Color {
        if hasProxyAddress && draft.profile.proxyGuard.enabled { return WorkbenchPalette.green }
        return WorkbenchPalette.muted
    }

    private var policySummaryText: String {
        var parts: [String] = []
        if hasProxyAddress {
            parts.append(draft.profile.proxyGuard.enabled ? "静态熔断" : "熔断关")
            if let port = draft.profile.sharedProxyPort {
                parts.append(activeSharedPort == port ? "共享 :\(port)" : ":\(port)")
            }
        }
        if let fixed = languageStore.activeLanguage {
            parts.append(fixed)
        } else {
            parts.append("语言随出口")
        }
        return parts.joined(separator: " · ")
    }

    private var sharedPortBinding: Binding<String> {
        Binding {
            draft.profile.sharedProxyPort.map(String.init) ?? ""
        } set: { raw in
            let digits = raw.filter(\.isNumber)
            if digits.isEmpty {
                draft.profile.sharedProxyPort = nil
            } else if let value = Int(digits) {
                draft.profile.sharedProxyPort = value
            }
        }
    }

    private var policyPopover: some View {
        let pinned = draft.profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentLang = draft.profile.fingerprint.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let needsLangApply = languageStore.isEnabled && currentLang != languageStore.language

        return VStack(alignment: .leading, spacing: 12) {
            if hasProxyAddress {
                VStack(alignment: .leading, spacing: 8) {
                    Text("出口防泄漏与熔断")
                        .font(.system(size: 12, weight: .semibold))
                    Toggle("严格锁定静态 IP + 禁止中国大陆出口", isOn: $draft.profile.proxyGuard.enabled)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                        .accessibilityIdentifier("proxy-guard-enabled")

                    if draft.profile.proxyGuard.enabled {
                        HStack(spacing: 6) {
                            Image(systemName: pinned.isEmpty ? "lock.open" : "lock.fill")
                                .font(.system(size: 11))
                                .foregroundColor(pinned.isEmpty ? WorkbenchPalette.amber : WorkbenchPalette.green)
                            Text(pinned.isEmpty ? "尚未绑定（首次检测或启动时自动锁定）" : "已锁定：\(pinned)")
                                .font(.system(size: 11, design: pinned.isEmpty ? .default : .monospaced))
                                .foregroundColor(pinned.isEmpty ? WorkbenchPalette.muted : WorkbenchPalette.ink)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            if !pinned.isEmpty {
                                Button("清除") {
                                    let canPersist = workbench.saved != nil && !workbench.hasChanges
                                    draft.profile.proxyGuard.pinnedIP = ""
                                    if canPersist { workbench.clearPinnedIP(draft.profile.id) }
                                }
                                .buttonStyle(WorkbenchButtonStyle(.quiet))
                                .accessibilityIdentifier("proxy-guard-clear-pin")
                            }
                        }
                        .padding(.leading, 18)

                        Toggle("拦截本机与局域网私网访问", isOn: $draft.profile.proxyGuard.blockPrivateNetworks)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                            .padding(.leading, 18)
                            .accessibilityIdentifier("proxy-guard-block-private")
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("本机共享代理端口（Magpie / CLI）")
                        .font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 8) {
                        Text("127.0.0.1:")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(WorkbenchPalette.muted)
                        TextField("如 17001，留空关闭", text: sharedPortBinding)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 140)
                            .accessibilityIdentifier("proxy-shared-port")
                        if let live = activeSharedPort, live == draft.profile.sharedProxyPort {
                            Text("运行中")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(WorkbenchPalette.green)
                        }
                    }
                    Text("保存后由 AnyBrowser 常驻转发，关闭浏览器窗口仍在线，且共享同一套静态 IP 熔断。")
                        .font(.system(size: 11))
                        .foregroundColor(WorkbenchPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("链内 DoH（防 DNS 跨区泄露）")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("链内 DoH", selection: $draft.profile.proxyDNS) {
                        Text("跟随落地机默认 DNS").tag("")
                        Text("🇹🇼 台湾 TWNIC Quad101 (101.101.101.101)").tag("https://101.101.101.101/dns-query")
                        Text("🇸🇬/🇺🇸 Cloudflare DoH (1.1.1.1)").tag("https://1.1.1.1/dns-query")
                        Text("🇸🇬/🇺🇸 Google DoH (8.8.8.8)").tag("https://8.8.8.8/dns-query")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("proxy-doh-picker")
                    Text("开启后由代理中继在链内用纯 IP DoH 解析域名，彻底绕开代理商本地 DNS（如台湾代理飘香港）。")
                        .font(.system(size: 11))
                        .foregroundColor(WorkbenchPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("浏览器语言策略（全局）")
                    .font(.system(size: 12, weight: .semibold))
                Toggle("固定浏览器语言（不随出口 IP 切换）", isOn: $languageStore.isEnabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .accessibilityIdentifier("proxy-pin-language-toggle")

                HStack(spacing: 8) {
                    Picker("固定语言", selection: $languageStore.language) {
                        ForEach(PreferredLanguagePreference.presets) { option in
                            Text(option.label).tag(option.tag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(!languageStore.isEnabled)
                    .accessibilityIdentifier("proxy-pin-language-picker")

                    if needsLangApply {
                        Button("应用到此 Profile") {
                            draft.profile.fingerprint.language = languageStore.language
                            draft.profile.fingerprint.languages = PreferredLanguagePreference.languageList(for: languageStore.language)
                            workbench.notice = .init(text: "已将浏览器语言设为 \(languageStore.language)，保存后生效。")
                        }
                        .buttonStyle(WorkbenchButtonStyle(.neutral))
                        .accessibilityIdentifier("proxy-pin-language-apply")
                    }
                }
                .padding(.leading, 18)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: 5. Probe Result & Shared Exit

    @ViewBuilder private var result: some View {
        switch check {
        case .checking?:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在查询出口 IP…")
            }
            .font(.system(size: 12))
            .foregroundColor(WorkbenchPalette.muted)
        case .succeeded(let exit)?:
            let decision = ExitGuard.evaluate(exit, against: draft.profile.proxyGuard)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: "出口 IP \(exit.ip)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    if !summary(exit).isEmpty {
                        Text(summary(exit))
                            .font(.system(size: 12))
                            .foregroundColor(WorkbenchPalette.muted)
                    }
                    if let latencyBadge = latencyView(exit) {
                        latencyBadge
                    }
                }
                .textSelection(.enabled)
                if case .blocked(let reason, _) = decision {
                    HStack(spacing: 8) {
                        ErrorLabel(reason)
                        if !ExitGuard.isMainlandChina(exit) && !exit.countryCode.isEmpty
                            && ProxyGuardSettings.isValidPublicIP(exit.ip) {
                            Spacer(minLength: 4)
                            Button("改绑为 \(exit.ip)") {
                                let canPersist = workbench.saved != nil && !workbench.hasChanges
                                draft.profile.proxyGuard.pinnedIP = exit.ip
                                if canPersist {
                                    workbench.rebindPinnedIP(draft.profile.id, to: exit)
                                }
                            }
                            .buttonStyle(WorkbenchButtonStyle(.neutral))
                            .accessibilityIdentifier("proxy-guard-rebind")
                        }
                    }
                }
            }
            .accessibilityIdentifier("proxy-exit")
        case .failed(let message)?:
            ErrorLabel(message)
                .accessibilityIdentifier("proxy-exit-error")
        case nil:
            if let record = recordedExit {
                HStack(spacing: 6) {
                    Text(verbatim: "最近出口 \(record.exit.ip)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    Text(([summary(record.exit)].filter { !$0.isEmpty } + [Self.when(record.checkedAt)])
                        .joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundColor(WorkbenchPalette.muted)
                }
                .textSelection(.enabled)
                .accessibilityIdentifier("proxy-last-exit")
            }
        }
    }

    @ViewBuilder private var sharedExit: some View {
        let names = workbench.consistencyContext(for: draft.profile.id).profilesSharingExit
        if !names.isEmpty, workbench.saved.map({ Workbench.sameProxy($0.proxySpec, draft.profile.proxySpec) }) == true {
            Label(ConsistencyIssue.sharedExit(names) + "。", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12))
                .foregroundColor(WorkbenchPalette.amber)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("proxy-shared-exit")
        }
    }

    // MARK: Helpers

    private func transitBinding(at index: Int) -> Binding<String> {
        Binding {
            draft.profile.transitProxies.indices.contains(index) ? draft.profile.transitProxies[index] : ""
        } set: { value in
            if draft.profile.transitProxies.indices.contains(index) {
                draft.profile.transitProxies[index] = value
            }
        }
    }

    private func removeTransit(at index: Int) {
        guard draft.profile.transitProxies.indices.contains(index) else { return }
        draft.profile.transitProxies.remove(at: index)
        expandedTransits = []
    }

    private var recordedExit: (exit: ProxyExit, checkedAt: Date)? {
        guard let saved = workbench.saved, Workbench.sameProxy(saved.proxySpec, draft.profile.proxySpec) else { return nil }
        return workbench.coordinator?.lastExit(for: draft.profile.id)
    }

    private static func when(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func latencyView(_ exit: ProxyExit) -> AnyView? {
        if let hops = exit.hopLatencies, hops.count >= 2, let transit = hops.first, let full = hops.last {
            return AnyView(
                HStack(spacing: 5) {
                    Text(verbatim: "中转 \(transit.milliseconds)ms")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(latencyColor(transit.milliseconds))
                    Text("·")
                        .font(.system(size: 10))
                        .foregroundColor(WorkbenchPalette.muted)
                    Text(verbatim: "全链路 \(full.milliseconds)ms")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundColor(latencyColor(full.milliseconds))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(WorkbenchPalette.field, in: Capsule())
                .overlay { Capsule().strokeBorder(WorkbenchPalette.rule, lineWidth: 1) }
                .help("中转节点（\(transit.server)）外网延迟 \(transit.milliseconds)ms · 经最终出口（\(full.server)）全链路总耗时 \(full.milliseconds)ms")
            )
        }
        if let total = exit.totalLatencyMs {
            return AnyView(
                Text(verbatim: "\(total)ms")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(latencyColor(total))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(WorkbenchPalette.field, in: Capsule())
                    .overlay { Capsule().strokeBorder(WorkbenchPalette.rule, lineWidth: 1) }
            )
        }
        return nil
    }

    private func latencyColor(_ ms: Int) -> Color {
        if ms < 350 { return WorkbenchPalette.green }
        if ms < 900 { return WorkbenchPalette.amber }
        return WorkbenchPalette.danger
    }

    private func summary(_ exit: ProxyExit) -> String {
        let country = exit.countryCode.isEmpty ? ""
            : Locale(identifier: "zh_CN").localizedString(forRegionCode: exit.countryCode) ?? exit.countryCode
        var places: [String] = []
        for place in [exit.city, exit.region, country] where !place.isEmpty && !places.contains(place) {
            places.append(place)
        }
        var parts = places.isEmpty ? [] : [places.joined(separator: "，")]
        if !exit.timeZone.isEmpty { parts.append(exit.timeZone) }
        return parts.joined(separator: " · ")
    }

    @discardableResult
    private func checkAndRecord(_ profile: BrowserProfile) async -> ProxyExit? {
        let exit = await center.check(profile)
        guard let exit else { return nil }
        if draft.profile.id == profile.id,
           draft.profile.proxySpec == profile.proxySpec,
           case .bindInitial(let initial) = ExitGuard.evaluate(exit, against: draft.profile.proxyGuard) {
            let canPersist = workbench.saved != nil && !workbench.hasChanges
            draft.profile.proxyGuard.pinnedIP = initial.ip
            if canPersist {
                workbench.rebindPinnedIP(profile.id, to: initial)
            }
        }
        if let saved = workbench.profiles.first(where: { $0.id == profile.id }),
           Workbench.sameProxy(saved.proxySpec, profile.proxySpec) {
            try? proxyLibrary?.recordExit(exit, forProfile: profile.id)
            if saved.transitProxies.isEmpty,
               let entry = proxyLibrary?.entry(matching: profile.proxy) {
                try? proxyLibrary?.recordCheck(entry.id, exit: exit)
            }
        }
        return exit
    }

    private func fillFromExit() async {
        let profile = draft.profile
        let found: ProxyExit?
        if case .succeeded(let exit) = check {
            found = exit
        } else {
            found = await checkAndRecord(profile)
        }
        guard let exit = found, draft.profile.id == profile.id,
              draft.profile.proxySpec == profile.proxySpec else { return }
        let fixed = languageStore.activeLanguage
        guard !exit.timeZone.isEmpty || !exit.languages.isEmpty || fixed != nil else {
            workbench.notice = .init(text: "出口信息里没有时区和语言，请手动填写。", isError: true)
            return
        }
        exit.apply(to: &draft.profile.fingerprint, fixedLanguage: fixed)
        if let fixed {
            let zoneNote = exit.timeZone.isEmpty ? "" : "（\(exit.timeZone)）"
            workbench.notice = .init(text: "已按出口 IP 对齐时区\(zoneNote)，浏览器语言保持 \(fixed)，保存后生效。")
        } else {
            workbench.notice = .init(text: "已按出口 IP 填写时区和语言，保存后生效。")
        }
    }
}
