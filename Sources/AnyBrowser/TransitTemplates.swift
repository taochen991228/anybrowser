import AnyBrowserCore
import SwiftUI
import UniformTypeIdentifiers

/// A reusable transit proxy template (e.g., local Clash `127.0.0.1:7890`, Surge, Mihomo, or a
/// dedicated relay VPS) that can be clicked, dragged into any transit hop, or pinned as the
/// default Hop 1 whenever chained proxy mode is enabled.
struct TransitTemplate: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var url: String

    init(id: UUID = UUID(), name: String, url: String) {
        self.id = id
        self.name = name
        self.url = url
    }

    var endpoint: ProxyEndpoint? {
        try? ProxyEndpoint.parse(url)
    }

    var displayServer: String {
        if let ep = endpoint {
            return "\(ep.host):\(ep.port)"
        }
        return url
    }

    var displayBadge: String {
        if let ep = endpoint {
            let proto = ep.scheme == "http" ? "" : "\(ep.scheme.uppercased()) "
            return "\(name) · \(proto)\(ep.host):\(ep.port)"
        }
        return name
    }
}

/// Persists reusable transit node templates and the pinned default transit in UserDefaults.
@MainActor
final class TransitTemplateStore: ObservableObject {
    static let shared = TransitTemplateStore()

    private static let templatesKey = "anybrowser.transitTemplates.v1"
    private static let defaultIDKey = "anybrowser.defaultTransitTemplateID.v1"
    private static let seededKey = "anybrowser.transitTemplatesSeeded.v1"

    @Published private(set) var templates: [TransitTemplate] = []
    @Published private(set) var defaultTemplateID: UUID?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    var defaultTemplate: TransitTemplate? {
        guard let id = defaultTemplateID else { return nil }
        return templates.first { $0.id == id }
    }

    /// URL to pre-fill as Hop 1 when switching a profile into chained mode.
    var defaultHopURL: String {
        defaultTemplate?.url ?? ""
    }

    func isDefault(_ template: TransitTemplate) -> Bool {
        defaultTemplateID == template.id
    }

    func setDefault(_ template: TransitTemplate?) {
        defaultTemplateID = template?.id
        save()
    }

    func toggleDefault(_ template: TransitTemplate) {
        if defaultTemplateID == template.id {
            defaultTemplateID = nil
        } else {
            defaultTemplateID = template.id
        }
        save()
    }

    @discardableResult
    func add(name: String, rawURL: String, makeDefault: Bool = false) throws -> TransitTemplate {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProfileError.invalid("请填写中转模板名称，例如 Clash。")
        }
        guard let parsed = ProxyEndpoint.smartParse(rawURL) else {
            throw ProfileError.invalid("中转代理地址无效，请填写有效的主机和端口。")
        }
        let normalized = parsed.endpoint.url
        if let existingIndex = templates.firstIndex(where: { $0.url == normalized }) {
            templates[existingIndex].name = trimmedName
            let updated = templates[existingIndex]
            if makeDefault { defaultTemplateID = updated.id }
            save()
            return updated
        }
        let item = TransitTemplate(name: trimmedName, url: normalized)
        templates.append(item)
        if makeDefault {
            defaultTemplateID = item.id
        }
        save()
        return item
    }

    func update(_ id: UUID, name: String, rawURL: String) throws {
        guard let idx = templates.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw ProfileError.invalid("请填写中转模板名称。")
        }
        guard let parsed = ProxyEndpoint.smartParse(rawURL) else {
            throw ProfileError.invalid("中转代理地址无效。")
        }
        templates[idx].name = trimmedName
        templates[idx].url = parsed.endpoint.url
        save()
    }

    func remove(_ id: UUID) {
        templates.removeAll { $0.id == id }
        if defaultTemplateID == id {
            defaultTemplateID = nil
        }
        save()
    }

    func restorePresets() {
        for preset in Self.builtinPresets {
            if !templates.contains(where: { $0.url == preset.url }) {
                templates.append(preset)
            }
        }
        if defaultTemplateID == nil, let clash = templates.first(where: { $0.url == "http://127.0.0.1:7890" }) {
            defaultTemplateID = clash.id
        }
        save()
    }

    static var builtinPresets: [TransitTemplate] {
        [
            TransitTemplate(name: "Clash", url: "http://127.0.0.1:7890"),
            TransitTemplate(name: "Clash Verge / Mihomo", url: "http://127.0.0.1:7897"),
            TransitTemplate(name: "Surge", url: "http://127.0.0.1:6152"),
            TransitTemplate(name: "本地 SOCKS5", url: "socks5://127.0.0.1:10808"),
        ]
    }

    private func load() {
        if let data = defaults.data(forKey: Self.templatesKey),
           let decoded = try? JSONDecoder().decode([TransitTemplate].self, from: data) {
            templates = decoded
        }
        if let idString = defaults.string(forKey: Self.defaultIDKey) {
            defaultTemplateID = UUID(uuidString: idString)
        }
        if !defaults.bool(forKey: Self.seededKey) {
            let presets = Self.builtinPresets
            if templates.isEmpty {
                templates = presets
            }
            if defaultTemplateID == nil {
                defaultTemplateID = templates.first(where: { $0.url == "http://127.0.0.1:7890" })?.id
            }
            defaults.set(true, forKey: Self.seededKey)
            save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(templates) {
            defaults.set(data, forKey: Self.templatesKey)
        }
        if let id = defaultTemplateID {
            defaults.set(id.uuidString, forKey: Self.defaultIDKey)
        } else {
            defaults.removeObject(forKey: Self.defaultIDKey)
        }
    }
}

/// Modal sheet for managing reusable transit node templates and choosing the default Hop 1.
struct TransitTemplatesSheet: View {
    @ObservedObject var store: TransitTemplateStore
    var initialURL: String = ""
    @Environment(\.dismiss) private var dismiss

    @State private var newName: String = ""
    @State private var newURL: String = ""
    @State private var makeNewDefault: Bool = false
    @State private var error: String?

    var body: some View {
        WorkbenchSheet(
            title: "中转节点模板库",
            caption: "把常用的前置中转（如本地 Clash 127.0.0.1:7890）固定为模板。设为「默认」的模板会在切换到链式代理时自动填入第 1 跳，也可以随时一键点选或拖入任意中转节点。",
            width: 640
        ) {
            addSection
            Rectangle().fill(WorkbenchPalette.rule).frame(height: 1)
            listSection
            HStack {
                Button("恢复内置常用模板") {
                    store.restorePresets()
                }
                .buttonStyle(WorkbenchButtonStyle(.quiet))
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(WorkbenchButtonStyle(.primary))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .onAppear {
            if !initialURL.isEmpty && newURL.isEmpty {
                newURL = initialURL
            }
        }
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("新增中转模板")
                .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                TextField("模板名称", text: $newName,
                          prompt: Text("例如 Clash / 东京中转").foregroundColor(WorkbenchPalette.muted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .fieldSurface()
                    .accessibilityIdentifier("transit-template-name")
                Toggle("设为默认第 1 跳", isOn: $makeNewDefault)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .fixedSize()
            }
            ProxyNodeEditor(
                text: $newURL,
                allowHTTPS: true,
                hostPlaceholder: "中转主机 / IP（如 127.0.0.1 或粘贴完整代理）",
                portPlaceholder: "7890",
                identifierPrefix: "transit-template-new"
            )
            HStack(spacing: 8) {
                Button {
                    saveNewTemplate()
                } label: {
                    Label("保存到模板库", systemImage: "plus.circle.fill")
                }
                .buttonStyle(WorkbenchButtonStyle(.primary))
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("transit-template-save")
                if let error {
                    ErrorLabel(error)
                }
                Spacer()
            }
        }
    }

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已保存模板（\(store.templates.count)）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let def = store.defaultTemplate {
                    Label("默认第 1 跳：\(def.name)", systemImage: "star.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(WorkbenchPalette.amber)
                }
            }
            if store.templates.isEmpty {
                Text("还没有中转模板，可以在上方添加或点击左下角恢复内置模板。")
                    .font(.system(size: 12))
                    .foregroundColor(WorkbenchPalette.muted)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(store.templates) { template in
                            templateRow(template)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private func templateRow(_ template: TransitTemplate) -> some View {
        let starred = store.isDefault(template)
        return HStack(spacing: 10) {
            Button {
                store.toggleDefault(template)
            } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundColor(starred ? WorkbenchPalette.amber : WorkbenchPalette.muted)
            }
            .buttonStyle(.plain)
            .help(starred ? "取消默认第 1 跳" : "固定为默认第 1 跳（开启链式代理时自动填入）")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(template.name)
                        .font(.system(size: 12, weight: .semibold))
                    if starred {
                        Text("默认")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(WorkbenchPalette.amber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(WorkbenchPalette.amber.opacity(0.14), in: Capsule())
                    }
                }
                Text(verbatim: template.endpoint?.server ?? template.url)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(WorkbenchPalette.muted)
            }
            Spacer(minLength: 8)
            Button(role: .destructive) {
                store.remove(template.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(WorkbenchPalette.muted)
            }
            .buttonStyle(.plain)
            .help("删除此模板")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(WorkbenchPalette.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(starred ? WorkbenchPalette.amber.opacity(0.35) : WorkbenchPalette.rule, lineWidth: 1)
        }
    }

    private func saveNewTemplate() {
        error = nil
        do {
            try store.add(name: newName, rawURL: newURL, makeDefault: makeNewDefault)
            newName = ""
            newURL = ""
            makeNewDefault = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}
