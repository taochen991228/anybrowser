import AnyBrowserCore
import AppKit
import SwiftUI

/// Profile editor card showing the Profile's isolated Vaultwarden / Bitwarden Passkey identity,
/// managed-config auto-login status, one-click reset, and manual account binding.
struct BitwardenIdentityCard: View {
    @Binding var draft: ProfileDraft
    @ObservedObject var workbench: Workbench

    @State private var info: ProfileBitwardenInfo?
    @State private var reseeding = false
    @State private var feedback: (text: String, isError: Bool)?
    @State private var showManualBind = false
    @State private var bindEmail = ""
    @State private var bindPassword = ""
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
                Text("绑定时间：\(seededAt)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(WorkbenchPalette.muted)
            }

            if !draft.profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName) {
                HStack(spacing: 8) {
                    Label("此 Profile 尚未勾选共享 Bitwarden 扩展，启动时不会自动登录通行密钥库。", systemImage: "exclamationmark.triangle")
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
                    Button(reseeding ? "正在准备…" : (info?.isSeeded == true ? "重置并重新自动登录" : "自动建号并准备登录")) {
                        reseed()
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(reseeding || isRunning || workbench.store == nil)
                    .help(isRunning ? "请先停止此 Profile 再重置 Bitwarden 登录态" : "通过 managed-config.json 让 Bitwarden 扩展在下次启动时自动登录并解锁")

                    Button("打开 Web Vault") {
                        NSWorkspace.shared.open(VaultwardenService.serverURL(in: workbench.store?.directory))
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))

                    Spacer(minLength: 0)

                    Button {
                        refreshInfo()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))
                    .help("刷新状态")
                }

                DisclosureGroup("手动绑定已有 Vaultwarden 账号", isExpanded: $showManualBind) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("账号邮箱（如 103-1@vw.local）", text: $bindEmail)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        SecureField("主密码（仅加密存入 macOS 钥匙串）", text: $bindPassword)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                        HStack {
                            Button("保存并准备自动登录") {
                                manualBind()
                            }
                            .buttonStyle(WorkbenchButtonStyle(.neutral))
                            .disabled(reseeding || isRunning || workbench.store == nil)
                            Spacer()
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))

                Text("主密码加密保存在系统钥匙串；首次启动时通过临时 managed-config.json 交给 Bitwarden 扩展自行登录解锁，完成后自动清理该临时文件。")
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
            bindEmail = ""
            bindPassword = ""
            refreshInfo()
        }
        .onChange(of: draft.profile.launch.sharedExtensions) { _ in refreshInfo() }
    }

    private var statusTitle: String {
        guard let info else { return "正在读取状态…" }
        if !info.isBitwardenEnabled { return "未启用 Bitwarden" }
        if info.hasExtensionStorage && info.email != nil { return "已登录免密态" }
        if info.hasPendingManagedConfig && info.email != nil { return "已就绪（启动后自动登录）" }
        if info.hasExtensionStorage { return "已存在扩展数据（未绑定邮箱）" }
        return "待首次启动自动配置"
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
        if bindEmail.isEmpty, let existing = info?.email {
            bindEmail = existing
        }
    }

    private func reseed() {
        guard let storage = workbench.store?.directory else { return }
        reseeding = true
        feedback = nil
        let profile = draft.profile
        Task { @MainActor in
            do {
                let message = try await VaultwardenService.reseedProfile(profile: profile, storage: storage, force: true)
                refreshInfo()
                feedback = (message, false)
            } catch {
                feedback = (error.localizedDescription, true)
            }
            reseeding = false
        }
    }

    private func manualBind() {
        guard let storage = workbench.store?.directory else { return }
        reseeding = true
        feedback = nil
        let profile = draft.profile
        let email = bindEmail
        let password = bindPassword
        Task { @MainActor in
            do {
                try await VaultwardenService.bindAccount(
                    email: email,
                    password: password,
                    for: profile,
                    storage: storage,
                    resetStorage: true
                )
                bindPassword = ""
                showManualBind = false
                refreshInfo()
                feedback = ("已绑定账号 \(email)，下次启动此 Profile 时将自动登录并解锁。", false)
            } catch {
                feedback = (error.localizedDescription, true)
            }
            reseeding = false
        }
    }
}
