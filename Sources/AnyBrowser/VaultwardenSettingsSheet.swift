import AnyBrowserCore
import AppKit
import SwiftUI

/// Local Vaultwarden & Bitwarden Passkey status, sync-gate control, FIDO2 patch status,
/// and a collapsible entry to legacy Passkey Box settings.
struct VaultwardenSettingsSheet: View {
    @ObservedObject var workbench: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var busyAction: String?
    @State private var feedback: (text: String, isError: Bool)?
    @State private var showLegacyPasskeyBox = false

    private var status: VaultwardenStatus { workbench.vaultwardenStatus }

    var body: some View {
        WorkbenchSheet(
            title: "Vaultwarden 与通行密钥",
            caption: "所有新建 Profile 默认使用共享 Bitwarden 扩展连接本机 Vaultwarden（127.0.0.1:18222），首次启动时自动创建独立隔离账号并离线热加载免密登录态。",
            width: 480
        ) {
            VStack(alignment: .leading, spacing: 12) {
                statusRow(
                    title: "本机 Vaultwarden",
                    detail: status.isVaultwardenOnline ? "运行中 (127.0.0.1:18222)" : "未运行",
                    color: status.isVaultwardenOnline ? WorkbenchPalette.green : WorkbenchPalette.amber
                )
                statusRow(
                    title: "公网同步闸门",
                    detail: gateDescription,
                    color: status.syncGate.isOpen ? WorkbenchPalette.amber : WorkbenchPalette.green
                )
                statusRow(
                    title: "Bitwarden FIDO2 静默补丁",
                    detail: patchDescription,
                    color: patchColor
                )
            }
            .padding(12)
            .fieldSurface()

            HStack(spacing: 8) {
                Button("打开 Web Vault") {
                    NSWorkspace.shared.open(status.webVaultURL)
                }
                .buttonStyle(WorkbenchButtonStyle(.neutral))
                .disabled(!status.isVaultwardenOnline)

                if status.syncGate.isOpen {
                    Button(busyAction == "close" ? "正在关闸…" : "立即关闸") {
                        runGateAction(id: "close") { try await VaultwardenService.closeSyncGate() }
                    }
                    .buttonStyle(WorkbenchButtonStyle(.primary))
                    .disabled(busyAction != nil)
                } else {
                    Button(busyAction == "open" ? "正在开闸…" : "开闸同步 2 分钟") {
                        runGateAction(id: "open") { try await VaultwardenService.openSyncGate(minutes: 2) }
                    }
                    .buttonStyle(WorkbenchButtonStyle(.neutral))
                    .disabled(busyAction != nil || !status.isVaultwardenOnline)
                }

                if status.fido2PatchState == .unpatched, let storage = workbench.store?.directory {
                    Button(busyAction == "patch" ? "正在打补丁…" : "启用静默补丁") {
                        runGateAction(id: "patch") { try await VaultwardenService.applyFido2SilentPatch(storage: storage) }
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
            Task { await workbench.refreshVaultwardenStatus() }
        }
    }

    private var gateDescription: String {
        switch status.syncGate {
        case .closed:
            return "已关闭（零外网暴露）"
        case .open(let remaining):
            let mins = remaining / 60
            let secs = remaining % 60
            return mins > 0 ? "开启中（剩余 \(mins)m\(String(format: "%02d", secs))s）" : "开启中（剩余 \(secs)s）"
        }
    }

    private var patchDescription: String {
        switch status.fido2PatchState {
        case .patched:
            return "已启用（create/单凭据 get 自动静默放行）"
        case .unpatched:
            return "未启用（注册/登录将弹出确认窗口）"
        case .extensionMissing:
            return "共享扩展库中未找到 Bitwarden"
        }
    }

    private var patchColor: Color {
        switch status.fido2PatchState {
        case .patched: return WorkbenchPalette.green
        case .unpatched: return WorkbenchPalette.amber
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

    private func runGateAction(id: String, action: @escaping () async throws -> String) {
        busyAction = id
        feedback = nil
        Task { @MainActor in
            do {
                _ = try await action()
                await workbench.refreshVaultwardenStatus()
                switch id {
                case "open": feedback = ("公网同步闸门已开启（2 分钟后自动关闭）。", false)
                case "close": feedback = ("公网同步闸门已关闭。", false)
                case "patch": feedback = ("已为共享 Bitwarden 扩展应用 FIDO2 静默补丁，重启浏览器后生效。", false)
                default: feedback = ("操作已完成。", false)
                }
            } catch {
                feedback = (error.localizedDescription, true)
            }
            busyAction = nil
        }
    }
}
