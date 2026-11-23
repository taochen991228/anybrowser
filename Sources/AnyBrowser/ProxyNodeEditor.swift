import AnyBrowserCore
import AppKit
import SwiftUI

/// Structured proxy node editor (Protocol / Host / Port / Username / Password) with instant
/// smart-paste recognition: pasting `ip:port:user:pass`, `user:pass@ip:port`, `socks5://...`,
/// space/pipe-delimited lines, or multi-line provider snippets into any field (or clicking
/// 「粘贴识别」) immediately splits and fills every field.
struct ProxyNodeEditor: View {
    @Binding var text: String
    var allowHTTPS: Bool = true
    var hostPlaceholder: String = "主机 / IP（支持直接粘贴完整代理）"
    var portPlaceholder: String = "端口"
    var identifierPrefix: String
    var libraryEntries: [ProxyEntry] = []

    @State private var scheme: String = "http"
    @State private var host: String = ""
    @State private var port: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var showCredentials: Bool = false
    @State private var lastWrittenText: String?
    @State private var pasteFeedback: (text: String, isError: Bool)?
    /// Incremented only on smart-paste so the active macOS NSTextField field editor flushes the
    /// raw pasted string and renders the split `host` / `port` / `username` / `password` cleanly.
    @State private var smartPasteRevision: Int = 0

    private var availableSchemes: [String] {
        allowHTTPS ? ["http", "socks5", "https"] : ["http", "socks5"]
    }

    private var credentialsVisible: Bool {
        showCredentials || !username.isEmpty || !password.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Protocol + Host/IP + Port + Smart Paste + Library
            HStack(spacing: 8) {
                Picker("协议", selection: schemeBinding) {
                    ForEach(availableSchemes, id: \.self) { proto in
                        Text(proto.uppercased()).tag(proto)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 90, height: 34)
                .accessibilityIdentifier("\(identifierPrefix)-scheme")

                TextField("主机 / IP", text: hostBinding,
                          prompt: Text(hostPlaceholder).foregroundColor(WorkbenchPalette.muted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .fieldSurface()
                    .id("\(identifierPrefix)-host-\(smartPasteRevision)")
                    .accessibilityIdentifier(identifierPrefix)

                TextField("端口", text: portBinding,
                          prompt: Text(portPlaceholder).foregroundColor(WorkbenchPalette.muted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10)
                    .frame(width: 82, height: 34)
                    .fieldSurface()
                    .id("\(identifierPrefix)-port-\(smartPasteRevision)")
                    .accessibilityIdentifier("\(identifierPrefix)-port")

                Button {
                    pasteFromClipboard()
                } label: {
                    Label("粘贴识别", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                .help("从剪贴板自动识别协议、IP、端口、账号和密码")
                .accessibilityIdentifier("\(identifierPrefix)-smart-paste")

                if !credentialsVisible {
                    Button {
                        showCredentials = true
                    } label: {
                        Image(systemName: "key")
                            .font(.system(size: 12))
                            .foregroundColor(WorkbenchPalette.muted)
                            .frame(width: 28, height: 34)
                    }
                    .buttonStyle(.plain)
                    .help("填写账号密码")
                    .accessibilityIdentifier("\(identifierPrefix)-show-credentials")
                }

                if !libraryEntries.isEmpty {
                    Menu {
                        ForEach(libraryEntries) { entry in
                            Button(Self.libraryTitle(entry)) {
                                applyExternalText(entry.url, announce: "已从代理库填入")
                            }
                        }
                    } label: {
                        Image(systemName: "list.bullet.rectangle")
                            .frame(width: 28, height: 34)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("从代理库选择节点")
                    .accessibilityIdentifier("\(identifierPrefix)-from-library")
                }
            }

            // Row 2: Username + Password (auto-expanded when credentials exist or toggled open)
            if credentialsVisible {
                HStack(spacing: 8) {
                    TextField("账号", text: usernameBinding,
                              prompt: Text("账号").foregroundColor(WorkbenchPalette.muted))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .fieldSurface()
                        .id("\(identifierPrefix)-user-\(smartPasteRevision)")
                        .accessibilityIdentifier("\(identifierPrefix)-username")

                    HStack(spacing: 4) {
                        Group {
                            if showPassword {
                                TextField("密码", text: passwordBinding,
                                          prompt: Text("密码").foregroundColor(WorkbenchPalette.muted))
                            } else {
                                SecureField("密码", text: passwordBinding,
                                            prompt: Text("密码").foregroundColor(WorkbenchPalette.muted))
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .id("\(identifierPrefix)-pass-\(smartPasteRevision)")
                        .accessibilityIdentifier("\(identifierPrefix)-password")

                        if !password.isEmpty {
                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 11))
                                    .foregroundColor(WorkbenchPalette.muted)
                            }
                            .buttonStyle(.plain)
                            .help(showPassword ? "隐藏密码" : "显示密码")
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .fieldSurface()
                }
            }

            if let feedback = pasteFeedback {
                HStack(spacing: 5) {
                    Image(systemName: feedback.isError ? "exclamationmark.circle" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(feedback.text)
                        .font(.system(size: 11))
                        .lineLimit(2)
                }
                .foregroundColor(feedback.isError ? WorkbenchPalette.amber : WorkbenchPalette.green)
                .accessibilityIdentifier("\(identifierPrefix)-paste-feedback")
            }
        }
        .onAppear { syncFromExternal(text) }
        .onChange(of: text) { newValue in
            if newValue != lastWrittenText {
                syncFromExternal(newValue)
            }
        }
    }

    // MARK: Field Bindings with Smart-Paste Interception

    private var schemeBinding: Binding<String> {
        Binding {
            availableSchemes.contains(scheme) ? scheme : "http"
        } set: { newValue in
            scheme = newValue
            pasteFeedback = nil
            writeBack()
        }
    }

    private var hostBinding: Binding<String> {
        Binding {
            host
        } set: { newValue in
            if shouldAttemptSmartParse(newValue), applySmartParse(newValue) {
                return
            }
            host = newValue
            pasteFeedback = nil
            writeBack()
        }
    }

    private var portBinding: Binding<String> {
        Binding {
            port
        } set: { newValue in
            if shouldAttemptSmartParse(newValue), applySmartParse(newValue) {
                return
            }
            port = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            pasteFeedback = nil
            writeBack()
        }
    }

    private var usernameBinding: Binding<String> {
        Binding {
            username
        } set: { newValue in
            if shouldAttemptSmartParse(newValue), applySmartParse(newValue) {
                return
            }
            username = newValue
            pasteFeedback = nil
            writeBack()
        }
    }

    private var passwordBinding: Binding<String> {
        Binding {
            password
        } set: { newValue in
            if shouldAttemptSmartParse(newValue), applySmartParse(newValue) {
                return
            }
            password = newValue
            pasteFeedback = nil
            writeBack()
        }
    }

    // MARK: Smart-Paste & Sync

    private func shouldAttemptSmartParse(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Trigger smart parse whenever the pasted string looks like a combined proxy
        // (contains `://`, `@`, newlines, separators, or `host:port` where it's not a bare IPv6).
        if trimmed.contains("://") || trimmed.contains("@") || trimmed.contains("\n")
            || trimmed.contains("\t") || trimmed.contains("|") || trimmed.contains(";")
            || trimmed.contains(" ") || trimmed.contains(",") {
            return true
        }
        if trimmed.contains(":"), !trimmed.hasPrefix("[") {
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count >= 2, let maybePort = Int(parts[1]), (1...65535).contains(maybePort) {
                return true
            }
        }
        return false
    }

    @discardableResult
    private func applySmartParse(_ raw: String) -> Bool {
        let preferredScheme = availableSchemes.contains(scheme) ? scheme : "http"
        guard let result = ProxyEndpoint.smartParse(raw, defaultScheme: preferredScheme) else {
            return false
        }
        var ep = result.endpoint
        if !allowHTTPS && ep.scheme == "https" {
            ep.scheme = "http"
        }
        scheme = ep.scheme
        host = ep.host
        port = String(ep.port)
        username = ep.username ?? ""
        password = ep.password ?? ""

        var summary = "已识别：\(ep.scheme.uppercased()) · \(ep.host):\(ep.port)"
        if let user = ep.username, !user.isEmpty {
            summary += " · 账号 \(user)"
        }
        pasteFeedback = (summary, false)
        writeBack()
        DispatchQueue.main.async {
            smartPasteRevision &+= 1
        }
        return true
    }

    private func pasteFromClipboard() {
        guard let clip = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty else {
            pasteFeedback = ("剪贴板为空，请先复制代理地址（如 IP:端口:账号:密码）。", true)
            return
        }
        if !applySmartParse(clip) {
            pasteFeedback = ("无法识别剪贴板内容，支持 IP:端口:账号:密码、socks5://账号:密码@IP:端口 等格式。", true)
        }
    }

    private func applyExternalText(_ value: String, announce: String? = nil) {
        syncFromExternal(value)
        writeBack()
        if let announce {
            pasteFeedback = (announce, false)
        }
    }

    private func syncFromExternal(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            scheme = "http"
            host = ""
            port = ""
            username = ""
            password = ""
            lastWrittenText = raw
            return
        }
        if let ep = try? ProxyEndpoint.parse(trimmed) {
            scheme = availableSchemes.contains(ep.scheme) ? ep.scheme : "http"
            host = ep.host
            port = String(ep.port)
            username = ep.username ?? ""
            password = ep.password ?? ""
            lastWrittenText = raw
            return
        }
        if let smart = ProxyEndpoint.smartParse(trimmed, defaultScheme: scheme) {
            let ep = smart.endpoint
            scheme = availableSchemes.contains(ep.scheme) ? ep.scheme : "http"
            host = ep.host
            port = String(ep.port)
            username = ep.username ?? ""
            password = ep.password ?? ""
            lastWrittenText = raw
            return
        }
        // Fallback for partially typed raw value
        host = trimmed
        port = ""
        username = ""
        password = ""
        lastWrittenText = raw
    }

    private func writeBack() {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pw = password

        let composed: String
        if h.isEmpty && p.isEmpty && u.isEmpty && pw.isEmpty {
            composed = ""
        } else if !h.isEmpty, let portInt = Int(p), (1...65535).contains(portInt) {
            let candidate = ProxyEndpoint(
                scheme: availableSchemes.contains(scheme) ? scheme : "http",
                host: h.lowercased(),
                port: portInt,
                username: u.isEmpty ? nil : u,
                password: u.isEmpty ? nil : pw
            )
            // Validate via ProxyEndpoint.parse so invalid host characters still surface validation errors.
            if (try? ProxyEndpoint.parse(candidate.url)) != nil {
                composed = candidate.url
            } else {
                composed = "\(scheme)://\(h):\(p)"
            }
        } else {
            // Incomplete input: keep a non-empty string so validation feedback accurately reflects it.
            let prefix = "\(scheme)://"
            composed = p.isEmpty ? "\(prefix)\(h)" : "\(prefix)\(h):\(p)"
        }
        lastWrittenText = composed
        if text != composed {
            text = composed
        }
    }

    private static func libraryTitle(_ entry: ProxyEntry) -> String {
        let server = entry.endpoint.map { "\($0.host):\($0.port)" } ?? ""
        var title = entry.label.isEmpty ? server : "\(entry.label)（\(server)）"
        if let exit = entry.lastExit {
            title += " · " + ([exit.countryCode, exit.ip].filter { !$0.isEmpty }.joined(separator: " "))
        }
        return title
    }
}
