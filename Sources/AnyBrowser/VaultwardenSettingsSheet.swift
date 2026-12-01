import AnyBrowserCore
import AppKit
import SwiftUI

/// Decoupled Vaultwarden & Bitwarden Passkey settings sheet:
/// configurable server URL, pure-Swift extension patch status, and optional mobile sync-gate controls.
struct VaultwardenSettingsSheet: View {
    @ObservedObject var workbench: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var serverURLInput = VaultwardenConfig.defaultServerURL
    @State private var busyAction: String?
    @State private var feedback: (text: String, isError: Bool)?
    @State private var showLegacyPasskeyBox = false

    private var status: VaultwardenStatus { workbench.vaultwardenStatus }

    var body: some View {
        WorkbenchSheet(
            title: "Vaultwarden 与通行密钥",
            caption: "AnyBrowser 内置管理 Bitwarden 扩展补丁与账号凭据（主密码存系统钥匙串），不再依赖外部脚本或 LevelDB 注入。",
            width: 500
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Vaultwarden 服务器地址")
                    .font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    TextField("http://127.0.0.1:18222", text: $serverURLInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    Button("保存地址") {
                        saveServerURL()
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(busyAction != nil || workbench.store == nil)
                }
            }
            .padding(12)
            .fieldSurface()

            VStack(alignment: .leading, spacing: 12) {
                statusRow(
                    title: "Vaultwarden 服务",
                    detail: status.isVaultwardenOnline ? "在线 (\(status.webVaultURL.absoluteString))" : "未连接",
                    color: status.isVaultwardenOnline ? WorkbenchPalette.green : WorkbenchPalette.amber
                )
                statusRow(
                    title: "Bitwarden 扩展补丁",
                    detail: patchDescription,
                    color: patchColor
                )
                if status.syncGate.isAvailable {
                    statusRow(
                        title: "手机同步闸门",
                        detail: gateDescription,
                        color: status.syncGate.isOpen ? WorkbenchPalette.amber : WorkbenchPalette.green
                    )
                }
            }
            .padding(12)
            .fieldSurface()

            HStack(spacing: 8) {
                Button("打开 Web Vault") {
                    NSWorkspace.shared.open(status.webVaultURL)
                }
                .buttonStyle(WorkbenchButtonStyle(.neutral))
                .disabled(!status.isVaultwardenOnline)

                if status.syncGate.isAvailable {
                    if status.syncGate.isOpen {
                        Button(busyAction == "close" ? "正在关闸…" : "立即关闸") {
                            runAction(id: "close") {
                                try await VaultwardenService.closeSyncGate(storage: workbench.store?.directory)
                            }
                        }
                        .buttonStyle(WorkbenchButtonStyle(.primary))
                        .disabled(busyAction != nil)
                    } else {
                        Button(busyAction == "open" ? "正在开闸…" : "开闸同步 2 分钟") {
                            runAction(id: "open") {
                                try await VaultwardenService.openSyncGate(minutes: 2, storage: workbench.store?.directory)
                            }
                        }
                        .buttonStyle(WorkbenchButtonStyle(.neutral))
                        .disabled(busyAction != nil || !status.isVaultwardenOnline)
                    }
                }

                if needsPatch, let storage = workbench.store?.directory {
                    Button(busyAction == "patch" ? "正在打补丁…" : "应用扩展补丁") {
                        runAction(id: "patch") {
                            try await VaultwardenService.applyFido2SilentPatch(storage: storage)
                        }
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(busyAction != nil)
                }

                Spacer(minLength: 0)

                Button {
                    Task { await workbench.refreshVaultwardenStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                .help("刷新状态")
                .disabled(busyAction != nil)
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

            Divider()

            DisclosureGroup("旧版 Passkey Box 兼容设置", isExpanded: $showLegacyPasskeyBox) {
                HStack(spacing: 8) {
                    Text("全局账号：\(workbench.passkeyBoxAccount?.username ?? "未设置")")
                        .font(.system(size: 12))
                        .foregroundColor(WorkbenchPalette.muted)
                    Spacer(minLength: 0)
                    Button("配置 Passkey Box 账号…") {
                        dismiss()
                        DispatchQueue.main.async {
                            workbench.showingPasskeyBox = true
                        }
                    }
                    .buttonStyle(WorkbenchButtonStyle(.quiet))
                }
                .padding(.top, 6)
            }
            .font(.system(size: 12, weight: .medium))

            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(WorkbenchButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear {
            if let storage = workbench.store?.directory {
                serverURLInput = VaultwardenConfig.load(in: storage).serverURL
            }
            Task { await workbench.refreshVaultwardenStatus() }
        }
    }

    private var needsPatch: Bool {
        status.fido2PatchState == .unpatched || (status.fido2PatchState == .patched && !status.managedLoginPatched)
    }

    private var gateDescription: String {
        switch status.syncGate {
        case .unavailable:
            return "未配置"
        case .closed:
            return "已关闭"
        case .open(let remaining):
            let mins = remaining / 60
            let secs = remaining % 60
            return mins > 0 ? "开启中（剩余 \(mins)m\(String(format: "%02d", secs))s）" : "开启中（剩余 \(secs)s）"
        }
    }

    private var patchDescription: String {
        switch status.fido2PatchState {
        case .extensionMissing:
            return "共享扩展库中未找到 Bitwarden"
        case .patched where status.managedLoginPatched:
            return "已就绪（FIDO2 无感 + 托管自动登录）"
        case .patched:
            return "仅 FIDO2 已打补丁（待补托管自动登录）"
        case .unpatched:
            return "未启用（点击下方按钮一键应用）"
        }
    }

    private var patchColor: Color {
        switch status.fido2PatchState {
        case .patched where status.managedLoginPatched: return WorkbenchPalette.green
        case .patched, .unpatched: return WorkbenchPalette.amber
        case .extensionMissing: return WorkbenchPalette.muted
        }
    }

    private func statusRow(title: String, detail: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 8)
            Text(detail)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(WorkbenchPalette.muted)
                .lineLimit(1)
        }
    }

    private func saveServerURL() {
        guard let storage = workbench.store?.directory else { return }
        var config = VaultwardenConfig.load(in: storage)
        config.serverURL = serverURLInput
        do {
            try VaultwardenConfig.save(config, in: storage)
            serverURLInput = config.normalizedServerURL.absoluteString
            feedback = ("已保存 Vaultwarden 地址：\(serverURLInput)", false)
            Task { await workbench.refreshVaultwardenStatus() }
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }

    private func runAction(id: String, action: @escaping () async throws -> String) {
        busyAction = id
        feedback = nil
        Task { @MainActor in
            do {
                let message = try await action()
                await workbench.refreshVaultwardenStatus()
                switch id {
                case "open": feedback = ("手机同步闸门已开启（2 分钟后自动关闭）。", false)
                case "close": feedback = ("手机同步闸门已关闭。", false)
                case "patch": feedback = (message, false)
                default: feedback = (message.isEmpty ? "操作已完成。" : message, false)
                }
            } catch {
                feedback = (error.localizedDescription, true)
            }
            busyAction = nil
        }
    }
}
