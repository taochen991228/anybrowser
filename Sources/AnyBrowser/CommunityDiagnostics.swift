import AnyBrowserCore
import SwiftUI

/// Community supplemental diagnostic websites (inspired by Claude-Cage's safety panel).
/// Opened strictly inside the selected Profile's running browser via DevTools Protocol so the
/// site observes that Profile's own proxy chain exit IP and fingerprint — never the host browser.
struct CommunityDiagnosticSite: Identifiable {
    struct LinkItem: Identifiable {
        var id: String { url }
        let label: String
        let url: String
    }

    var id: String { url }
    let name: String
    let source: String
    let icon: String
    let url: String
    let description: String
    let attribution: String?
    let links: [LinkItem]

    static let all: [CommunityDiagnosticSite] = [
        CommunityDiagnosticSite(
            name: "IP 质量",
            source: "ip.net.coffee",
            icon: "globe.badge.chevron.backward",
            url: "https://ip.net.coffee/claude/",
            description: "查看出口 IP 属性、ASN、家宽/机房类型与信誉风险评分。",
            attribution: nil,
            links: []
        ),
        CommunityDiagnosticSite(
            name: "浏览器特征",
            source: "fuck-claude.vercel.app",
            icon: "person.badge.shield.checkmark",
            url: "https://fuck-claude.vercel.app/",
            description: "检测时区、语言、中文字体等暴露信号的社区评估。",
            attribution: "原项目 FuckClaude 由 LinXiaoTao 创建并维护",
            links: [
                LinkItem(label: "开源仓库", url: "https://github.com/LinXiaoTao/FuckClaude"),
            ]
        ),
    ]
}

/// Renders the two community check cards (or compact bar) with EgressGate-aware enablement.
struct CommunityDiagnosticsSection: View {
    let profileID: UUID
    let guardEnabled: Bool
    let hasProxy: Bool
    var compact: Bool = false
    @ObservedObject var workbench: Workbench

    private var availability: (allowed: Bool, willLaunch: Bool, reason: String?) {
        workbench.canOpenExternalPages(for: profileID, guardEnabled: guardEnabled, hasProxy: hasProxy)
    }

    private var openButtonTitle: String {
        if !availability.willLaunch { return "在此 Profile 中打开" }
        let needsSave = workbench.draft?.profile.id == profileID && (workbench.saved == nil || workbench.hasChanges)
        return needsSave ? "保存并启动打开" : "启动并打开"
    }

    var body: some View {
        let state = availability
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(alignment: .center, spacing: 8) {
                Label("社区补充检查", systemImage: "safari")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                Text("已自动加入浏览器书签栏 · 提示项不参与熔断")
                    .font(.system(size: 11))
                    .foregroundColor(WorkbenchPalette.muted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    let urls = CommunityDiagnosticSite.all.map(\.url)
                    Task { await workbench.openInBrowser(urls, for: profileID) }
                } label: {
                    Label(state.willLaunch ? "启动并打开两项" : "一键打开两项", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                .disabled(!state.allowed)
                .help(state.reason ?? "在当前 Profile 的浏览器中同时打开这两个检测页（未启动时自动保存并启动）")
                .accessibilityIdentifier("community-check-open-all")
            }

            if compact {
                HStack(spacing: 8) {
                    ForEach(CommunityDiagnosticSite.all) { site in
                        Button {
                            Task { await workbench.openInBrowser([site.url], for: profileID) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: site.icon)
                                    .font(.system(size: 11))
                                Text("\(site.name)（\(site.source)）")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10))
                            }
                        }
                        .buttonStyle(WorkbenchButtonStyle(.neutral))
                        .disabled(!state.allowed)
                        .help(state.reason ?? site.description)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                LazyVGrid(columns: EditorInput.columns, alignment: .leading, spacing: 10) {
                    ForEach(CommunityDiagnosticSite.all) { site in
                        siteCard(site, state: state)
                    }
                }
            }

            if let reason = state.reason {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundColor(WorkbenchPalette.amber)
            } else {
                Text("仅在点击后才通过此 Profile 的代理与指纹环境访问第三方站点，绝不走系统默认浏览器；评分仅供参考。")
                    .font(.system(size: 11))
                    .foregroundColor(WorkbenchPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("community-diagnostics-section")
    }

    private func siteCard(_ site: CommunityDiagnosticSite,
                          state: (allowed: Bool, willLaunch: Bool, reason: String?)) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: site.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(WorkbenchPalette.ink)
                    .frame(width: 24, height: 24)
                    .background(WorkbenchPalette.iconSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(site.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(verbatim: site.source)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(WorkbenchPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Text(site.description)
                .font(.system(size: 12))
                .foregroundColor(WorkbenchPalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    Task { await workbench.openInBrowser([site.url], for: profileID) }
                } label: {
                    HStack(spacing: 4) {
                        Text(openButtonTitle)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .buttonStyle(WorkbenchButtonStyle(.neutral))
                .disabled(!state.allowed)
                .help(state.reason ?? "在当前 Profile 的浏览器窗口中打开 \(site.url)")
                .accessibilityIdentifier("community-check-\(site.source)")

                Spacer(minLength: 0)
            }

            if let attribution = site.attribution {
                HStack(spacing: 6) {
                    Text(attribution)
                        .font(.system(size: 10))
                        .foregroundColor(WorkbenchPalette.muted)
                        .lineLimit(1)
                    ForEach(site.links) { link in
                        Button {
                            Task { await workbench.openInBrowser([link.url], for: profileID) }
                        } label: {
                            Text(link.label)
                                .font(.system(size: 10, weight: .medium))
                                .underline()
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(state.allowed ? WorkbenchPalette.ink : WorkbenchPalette.muted)
                        .disabled(!state.allowed)
                        .help(state.reason ?? link.url)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .background(WorkbenchPalette.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(WorkbenchPalette.rule, lineWidth: 1)
        }
    }
}
