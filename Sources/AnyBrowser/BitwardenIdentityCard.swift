import AnyBrowserCore
import AppKit
import SwiftUI

/// Profile editor card showing the Profile's isolated Vaultwarden / Bitwarden Passkey identity,
/// seed status, and one-click reseed/repair action. Falls back to showing legacy Passkey Box
/// settings in a collapsible group only when `loadPasskeyBox` is enabled on the Profile.
struct BitwardenIdentityCard: View {
    @Binding var draft: ProfileDraft
    @ObservedObject var workbench: Workbench

    @State private var info: ProfileBitwardenInfo?
    @State private var reseeding = false
    @State private var feedback: (text: String, isError: Bool)?
    @State private var showLegacyPasskeyBox = false

    private var isRunning: Bool {
        workbench.state(for: draft.profile.id).isRunning
    }

    var body: some View {
        WorkbenchCard {
            CardHeading(title: "Bitwarden / Passkey 身份", icon: "key")

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(statusTitle)
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(WorkbenchPalette.iconSurface, in: Capsule())

                Spacer(minLength: 0)

                if let email = info?.email, !email.isEmpty {
                    Text(verbatim: email)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(WorkbenchPalette.ink)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(email, forType: .string)
                        feedback = ("已复制账号 \(email)", false)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))
                    .help("复制 Vaultwarden 账号邮箱")
                }
            }

            if let seededAt = info?.seededAt, !seededAt.isEmpty {
                Text("预置时间：\(seededAt)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(WorkbenchPalette.muted)
            }

            if !draft.profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName) {
                HStack(spacing: 8) {
                    Label("此 Profile 尚未勾选共享 Bitwarden 扩展，启动时不会自动预置通行密钥库。", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("启用 Bitwarden") {
                        draft.profile.launch.sharedExtensions.append(SharedExtensions.bitwardenName)
                        refreshInfo()
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                }
            } else {
                HStack(spacing: 8) {
                    Button(reseeding ? "正在预置…" : (info?.isSeeded == true ? "修复 / 重新预置登录态" : "立即预置账号")) {
                        reseed()
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(reseeding || isRunning || workbench.store == nil)
                    .help(isRunning ? "请先停止此 Profile 再修复 Bitwarden 登录态" : "调用本地 Vaultwarden 自动建号并写入离线免密登录态")

                    Button("打开 Web Vault") {
                        NSWorkspace.shared.open(VaultwardenService.webVaultURL)
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))

                    Spacer(minLength: 0)

                    Button {
                        refreshInfo()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))
                    .help("刷新预置状态")
                }

                Text("每个 Profile 在首次启动前会自动在本地 Vaultwarden 创建独立账号并写入离线免密登录态（vaultTimeout = never），通行密钥与密码完全物理隔离。")
                    .font(.system(size: 12))
                    .foregroundColor(WorkbenchPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let feedback {
                if feedback.isError {
                    ErrorLabel(feedback.text)
                } else {
                    Label(feedback.text, systemImage: "checkmark.circle")
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.green)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if draft.profile.launch.loadPasskeyBox {
                Divider()
                DisclosureGroup("旧版 Passkey Box 兼容身份", isExpanded: $showLegacyPasskeyBox) {
                    IdentityCard(draft: $draft, workbench: workbench)
                        .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))
            }
        }
        .onAppear { refreshInfo() }
        .onChange(of: draft.profile.id) { _ in
            feedback = nil
            refreshInfo()
        }
        .onChange(of: draft.profile.launch.sharedExtensions) { _ in refreshInfo() }
    }

    private var statusTitle: String {
        guard let info else { return "正在读取状态…" }
        if !info.isBitwardenEnabled { return "未启用 Bitwarden" }
        if info.isSeeded { return "已预置免密登录态" }
        if info.hasExtensionStorage { return "已存在扩展数据（未在映射表中）" }
        return "待首次启动自动预置"
    }

    private var statusColor: Color {
        guard let info else { return WorkbenchPalette.muted }
        if !info.isBitwardenEnabled { return WorkbenchPalette.amber }
        if info.isSeeded { return WorkbenchPalette.green }
        return WorkbenchPalette.muted
    }

    private func refreshInfo() {
        guard let storage = workbench.store?.directory else { return }
        info = VaultwardenService.profileInfo(profile: draft.profile, storage: storage)
    }

    private func reseed() {
        guard let storage = workbench.store?.directory else { return }
        reseeding = true
        feedback = nil
        let profile = draft.profile
        Task { @MainActor in
            do {
                _ = try await VaultwardenService.reseedProfile(profile: profile, storage: storage, force: true)
                refreshInfo()
                feedback = ("已成功预置并写入免密登录态。", false)
            } catch {
                feedback = (error.localizedDescription, true)
            }
            reseeding = false
        }
    }
}
