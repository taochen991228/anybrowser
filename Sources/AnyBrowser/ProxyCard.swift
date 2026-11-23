import AnyBrowserCore
import SwiftUI

/// The Profile's network & proxy card: summary status, single/chained route builder (in real
/// traffic order), visual route preview, strict static-IP fail-closed guard, and exit lookup.
struct ProxyCard: View {
    @Binding var draft: ProfileDraft
    @ObservedObject var workbench: Workbench

    private var center: ProxyCenter { workbench.proxyCenter }
    private var check: ProxyCenter.Check? { center.check(for: draft.profile.id, proxy: draft.profile.proxySpec) }
    private var proxyLibrary: ProxyLibrary? { workbench.coordinator?.proxyLibrary }
    private var runState: BrowserRunState { workbench.state(for: draft.profile.id) }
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
            if let chain = parsedChain, chain.isChained {
                routePreviewStrip(chain)
            }
            if let validationError = chainValidationError {
                ErrorLabel(validationError)
            }
            if hasProxyAddress {
                Divider()
                guardSection
            }
            actionRow
            result
            sharedExit
            Divider()
            CommunityDiagnosticsSection(
                profileID: draft.profile.id,
                guardEnabled: draft.profile.proxyGuard.enabled,
                hasProxy: hasProxyAddress,
                workbench: workbench
            )
        }
        .onChange(of: draft.profile.proxySpec) { center.proxyChanged(draft.profile.id, to: $0) }
    }

    // MARK: Header & Mode Switch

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
                    draft.profile.transitProxies = [""]
                }
            } else {
                draft.profile.transitProxies = []
            }
        }
    }

    // MARK: Top Status Summary Card (Claude-Cage inspired)

    private var summaryPanel: some View {
        let badge = statusBadge
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(badge.tint.opacity(0.14))
                        .frame(width: 36, height: 36)
                    if case .checking = gateStatus, runState.isRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: badge.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(badge.tint)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(summaryTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(summarySubtitle)
                        .font(.system(size: 11))
                        .foregroundColor(WorkbenchPalette.muted)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    if runState.isRunning && draft.profile.proxyGuard.enabled && hasProxyAddress {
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

            if runState.isRunning, case let .tripped(reason, _, nextRetryAt, policyViolation) = gateStatus {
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
                            Text("正在等待自动复检（\(Self.when(nextRetryAt))）；仅当出口恢复为原锁定 IP 时才会自动放行。")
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
        .padding(14)
        .background(WorkbenchPalette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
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
            return ("无熔断保护", "network.slash", WorkbenchPalette.muted, WorkbenchPalette.rule)
        }
        if !draft.profile.proxyGuard.enabled {
            return ("保护已关闭", "shield.slash", WorkbenchPalette.amber, WorkbenchPalette.amber.opacity(0.35))
        }
        if runState.isRunning {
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
        if pinned.isEmpty {
            return ("待绑定 IP", "lock.open", WorkbenchPalette.amber, WorkbenchPalette.rule)
        }
        return ("已锁定 IP", "lock.shield.fill", WorkbenchPalette.green, WorkbenchPalette.rule)
    }

    private var summaryTitle: String {
        if !hasProxyAddress { return "未配置代理（直连系统网络）" }
        let pinned = draft.profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if runState.isRunning, case .open(let ip, _, _, _) = gateStatus {
            return "出口已锁定 · \(ip)"
        }
        if !pinned.isEmpty {
            return "锁定静态出口 · \(pinned)"
        }
        if let chain = parsedChain {
            return chain.isChained ? "链式代理（\(chain.hops.count) 跳）· \(chain.exit.server)" : "单节点代理 · \(chain.exit.server)"
        }
        return "代理地址待修正"
    }

    private var summarySubtitle: String {
        if !hasProxyAddress {
            return "留空将使用 macOS 系统网络设置，不启用本机闸门中继与静态 IP 熔断。"
        }
        if runState.isRunning, case .open(_, let country, let checkedAt, _) = gateStatus {
            let region = country.isEmpty ? "" : " · \(Locale(identifier: "zh_CN").localizedString(forRegionCode: country) ?? country)"
            return "最近巡检通过于 \(Self.when(checkedAt))\(region) · 每 45 秒自动核验，IP 变动即熔断"
        }
        if let chain = parsedChain {
            return chain.isChained ? "链路：\(chain.summary)" : "经本机熔断中继连接，启动前先验出口再放行"
        }
        return "请填写有效的代理地址（支持 HTTP / HTTPS / SOCKS5 及账号密码）。"
    }

    // MARK: Ordered Route Builder (Traffic Direction: Hop 1 -> ... -> Exit)

    @ViewBuilder private var routeEditor: some View {
        if !isChainedMode {
            HStack(alignment: .bottom, spacing: 8) {
                EditorInput("代理地址（最终出口）", placeholder: "留空使用系统网络设置；如 127.0.0.1:7890 或 socks5://用户:密码@主机:端口",
                            value: $draft.profile.proxy, identifier: "profile-proxy")
                libraryPicker(forExit: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(draft.profile.transitProxies.indices, id: \.self) { index in
                    hopRow(
                        number: index + 1,
                        title: draft.profile.transitProxies.count > 1 ? "中转节点 \(index + 1)" : "中转节点",
                        caption: index == 0 ? "第 1 跳：本机直连此中转（如本地 Clash 127.0.0.1:7890）" : "由上一跳中转连接此节点",
                        placeholder: index == 0 ? "例如 127.0.0.1:7890" : "http:// 或 socks5:// 中转代理地址",
                        isExit: false,
                        text: transitBinding(at: index),
                        identifier: "profile-transit-\(index)",
                        onRemove: { removeTransit(at: index) },
                        onPickFromLibrary: { url in draft.profile.transitProxies[index] = url }
                    )
                }

                // Exit hop (always last in traffic order)
                hopRow(
                    number: draft.profile.transitProxies.count + 1,
                    title: "最终出口",
                    caption: "目标网站看到此节点的出口 IP（支持 HTTP / SOCKS5 及账号密码）",
                    placeholder: "例如 socks5://用户名:密码@落地IP:端口",
                    isExit: true,
                    text: $draft.profile.proxy,
                    identifier: "profile-proxy",
                    onRemove: nil,
                    onPickFromLibrary: { url in draft.profile.proxy = url }
                )

                if draft.profile.transitProxies.count < 4 {
                    Button {
                        draft.profile.transitProxies.append("")
                    } label: {
                        Label("添加中转节点", systemImage: "plus")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))
                    .accessibilityIdentifier("proxy-add-transit")
                }
            }
        }
    }

    private func hopRow(number: Int, title: String, caption: String, placeholder: String,
                        isExit: Bool, text: Binding<String>, identifier: String,
                        onRemove: (() -> Void)?, onPickFromLibrary: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(number)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(isExit ? .white : WorkbenchPalette.ink)
                    .frame(width: 22, height: 22)
                    .background(isExit ? WorkbenchPalette.green : WorkbenchPalette.iconSurface, in: Circle())
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundColor(WorkbenchPalette.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(WorkbenchPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .help("移除此中转节点")
                    .accessibilityLabel("移除\(title)")
                }
            }
            HStack(spacing: 8) {
                TextField(title, text: text, prompt: Text(placeholder).foregroundColor(WorkbenchPalette.muted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .fieldSurface()
                    .accessibilityIdentifier(identifier)
                hopLibraryMenu(onPick: onPickFromLibrary)
            }
        }
        .padding(12)
        .background(isExit ? WorkbenchPalette.green.opacity(0.05) : WorkbenchPalette.field.opacity(0.65),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isExit ? WorkbenchPalette.green.opacity(0.32) : WorkbenchPalette.rule, lineWidth: 1)
        }
    }

    private func routePreviewStrip(_ chain: ProxyChain) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(WorkbenchPalette.muted)
                routeChip("浏览器", emphasized: false)
                ForEach(Array(chain.hops.enumerated()), id: \.offset) { index, hop in
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(WorkbenchPalette.muted)
                    let isLast = index == chain.hops.count - 1
                    routeChip("\(index + 1). \(hop.server)", emphasized: isLast)
                }
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(WorkbenchPalette.muted)
                routeChip("目标网站", emphasized: false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(WorkbenchPalette.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WorkbenchPalette.rule, lineWidth: 1)
        }
        .accessibilityIdentifier("proxy-route-preview")
    }

    private func routeChip(_ text: String, emphasized: Bool) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: emphasized ? .semibold : .regular, design: .monospaced))
            .foregroundColor(emphasized ? WorkbenchPalette.green : WorkbenchPalette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(emphasized ? WorkbenchPalette.green.opacity(0.12) : WorkbenchPalette.panel,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(emphasized ? WorkbenchPalette.green.opacity(0.3) : WorkbenchPalette.rule, lineWidth: 1)
            }
    }

    // MARK: Strict Static-IP Guard Section

    private var guardSection: some View {
        let pinned = draft.profile.proxyGuard.pinnedIP.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $draft.profile.proxyGuard.enabled) {
                Text("严格锁定静态 IP + 禁止中国大陆出口")
                    .font(.system(size: 13, weight: .semibold))
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("proxy-guard-enabled")

            if draft.profile.proxyGuard.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: pinned.isEmpty ? "lock.open" : "lock.fill")
                            .font(.system(size: 12))
                            .foregroundColor(pinned.isEmpty ? WorkbenchPalette.amber : WorkbenchPalette.green)
                        if pinned.isEmpty {
                            Text("尚未绑定静态 IP（首次点「检测出口」或启动时自动锁定首个非大陆出口 IP）")
                                .font(.system(size: 12))
                                .foregroundColor(WorkbenchPalette.muted)
                        } else {
                            Text(verbatim: "已锁定唯一出口 IP：\(pinned)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 4)
                        if !pinned.isEmpty {
                            Button("清除绑定") {
                                let canPersist = workbench.saved != nil && !workbench.hasChanges
                                draft.profile.proxyGuard.pinnedIP = ""
                                if canPersist {
                                    workbench.clearPinnedIP(draft.profile.id)
                                }
                            }
                            .buttonStyle(WorkbenchButtonStyle(.quiet))
                            .accessibilityIdentifier("proxy-guard-clear-pin")
                        }
                    }

                    Toggle(isOn: $draft.profile.proxyGuard.blockPrivateNetworks) {
                        Text("拦截本机与局域网私网访问（127.0.0.1 / 192.168.x.x / 10.x.x.x / 169.254.x.x）")
                            .font(.system(size: 12))
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("proxy-guard-block-private")

                    Text("仅当出口 IP 与锁定地址一字不差且非中国大陆时才放行；IP 变化一位、跨地区、变大陆或代理中途故障，都会立刻熔断并强行切断当前所有连接，绝不回退直连。")
                        .font(.system(size: 11))
                        .foregroundColor(WorkbenchPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 22)
            }
        }
    }

    // MARK: Actions & Probe Result

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                Task { await checkAndRecord(draft.profile) }
            } label: {
                Label("检测出口", systemImage: "antenna.radiowaves.left.and.right")
            }
            .buttonStyle(WorkbenchButtonStyle(.neutral))
            .accessibilityIdentifier("check-proxy")
            .help("通过当前代理链查询真实出口 IP，并在未绑定时自动锁定非大陆出口")
            Button {
                Task { await fillFromExit() }
            } label: {
                Label("按出口 IP 填写时区和语言", systemImage: "globe")
            }
            .buttonStyle(WorkbenchButtonStyle(.quiet))
            .accessibilityIdentifier("fill-from-exit")
            Spacer(minLength: 0)
        }
        .disabled(check == .checking || chainValidationError != nil)
    }

    @ViewBuilder private var result: some View {
        switch check {
        case .checking?:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在经代理链查询出口 IP…")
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "最近出口 IP \(record.exit.ip)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text(([summary(record.exit)].filter { !$0.isEmpty } + ["检测于 \(Self.when(record.checkedAt))"])
                        .joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.muted)
                }
                .textSelection(.enabled)
                .accessibilityIdentifier("proxy-last-exit")
            }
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
    }

    private var recordedExit: (exit: ProxyExit, checkedAt: Date)? {
        guard let saved = workbench.saved, Workbench.sameProxy(saved.proxySpec, draft.profile.proxySpec) else { return nil }
        return workbench.coordinator?.lastExit(for: draft.profile.id)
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

    @ViewBuilder private func libraryPicker(forExit: Bool) -> some View {
        let entries = proxyLibrary?.entries ?? []
        Menu {
            ForEach(entries) { entry in
                Button(Self.title(entry)) {
                    if forExit { draft.profile.proxy = entry.url }
                }
            }
        } label: {
            Label("代理库", systemImage: "list.bullet.rectangle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .frame(height: 34)
        .disabled(entries.isEmpty)
        .help(entries.isEmpty ? "代理库是空的" : "从代理库选择")
        .accessibilityIdentifier("proxy-from-library")
    }

    @ViewBuilder private func hopLibraryMenu(onPick: @escaping (String) -> Void) -> some View {
        let entries = proxyLibrary?.entries ?? []
        if !entries.isEmpty {
            Menu {
                ForEach(entries) { entry in
                    Button(Self.title(entry)) { onPick(entry.url) }
                }
            } label: {
                Image(systemName: "list.bullet.rectangle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(height: 34)
            .help("从代理库选择节点")
        }
    }

    private static func title(_ entry: ProxyEntry) -> String {
        let server = entry.endpoint.map { "\($0.host):\($0.port)" } ?? ""
        var title = entry.label.isEmpty ? server : "\(entry.label)（\(server)）"
        if let exit = entry.lastExit {
            title += " · " + ([exit.countryCode, exit.ip].filter { !$0.isEmpty }.joined(separator: " "))
        }
        return title
    }

    private static func when(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func summary(_ exit: ProxyExit) -> String {
        let country = exit.countryCode.isEmpty ? ""
            : Locale(identifier: "zh_CN").localizedString(forRegionCode: exit.countryCode) ?? exit.countryCode
        var places: [String] = []
        for place in [exit.city, exit.region, country] where !place.isEmpty && !places.contains(place) {
            places.append(place)
        }
        var parts = places.isEmpty ? [] : [places.joined(separator: "，")]
        if !exit.timeZone.isEmpty { parts.append("时区 \(exit.timeZone)") }
        if let language = exit.languages.first { parts.append("语言 \(language)") }
        return parts.joined(separator: " · ")
    }

    @discardableResult
    private func checkAndRecord(_ profile: BrowserProfile) async -> ProxyExit? {
        let exit = await center.check(profile)
        guard let exit else { return nil }
        // Auto-bind the very first non-CN exit IP when guard is enabled and nothing is pinned yet.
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
        guard !exit.timeZone.isEmpty || !exit.languages.isEmpty else {
            workbench.notice = .init(text: "出口信息里没有时区和语言，请手动填写。", isError: true)
            return
        }
        exit.apply(to: &draft.profile.fingerprint)
        workbench.notice = .init(text: "已按出口 IP 填写时区和语言，保存后生效。")
    }
}
