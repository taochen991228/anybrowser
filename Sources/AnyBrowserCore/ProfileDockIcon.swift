import AppKit
import CoreGraphics
import Foundation

/// Renders and caches a high-contrast badged PNG icon per Profile for runtime Dock branding
/// (`libAnyBrowserDockIcon.dylib`), keeping the stock `Chromium.app` binary and signature intact.
public enum ProfileDockIcon {
    private static let iconVersion = 1

    private struct Stamp: Codable, Equatable {
        let badgeLabel: String
        let iconVersion: Int
    }

    public struct Prepared: Sendable {
        public let badgeLabel: String
        public let colorHex: String
        public let iconURL: URL
    }

    /// Extracts a short, high-legibility Dock badge label from a Profile name.
    /// Examples: `"103-1_卢晴祺"` -> `"103-1"`, `"102-1 樊怡珂"` -> `"102-1"`,
    /// `"104-1-陈康乐"` -> `"104-1"`, `"工作号"` -> `"工作号"`.
    public static func dockBadgeLabel(for profileName: String) -> String {
        let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "AB" }

        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "_|·•/"))
        if let range = trimmed.rangeOfCharacter(from: separators) {
            let prefix = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty && prefix.count <= 10 {
                return prefix
            }
        }

        let hyphenParts = trimmed.split(separator: "-", omittingEmptySubsequences: true)
        if hyphenParts.count >= 3 {
            let candidate = "\(hyphenParts[0])-\(hyphenParts[1])"
            if candidate.count <= 10, candidate.allSatisfy(\.isASCII) {
                return candidate
            }
        }

        if trimmed.count <= 8 { return trimmed }
        return String(trimmed.prefix(8))
    }

    public static func iconsDirectory(in storage: URL) -> URL {
        storage.appendingPathComponent("DockIcons", isDirectory: true)
    }

    public static func iconURL(in storage: URL, for id: UUID) -> URL {
        iconsDirectory(in: storage).appendingPathComponent("\(id.uuidString.lowercased()).png")
    }

    private static func stampURL(in storage: URL, for id: UUID) -> URL {
        iconsDirectory(in: storage).appendingPathComponent("\(id.uuidString.lowercased()).json")
    }

    /// Removes the cached Dock icon PNG and stamp for a deleted Profile.
    public static func remove(for id: UUID, in storage: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: iconURL(in: storage, for: id))
        try? fm.removeItem(at: stampURL(in: storage, for: id))
    }

    /// Ensures the Profile's badged 512x512 PNG exists on disk and returns its path + label.
    public static func prepare(for profile: BrowserProfile, engine: BrowserEngine, in storage: URL) throws -> Prepared {
        let fm = FileManager.default
        let root = iconsDirectory(in: storage)
        try PrivateDirectory.ensure(root)

        let badgeLabel = dockBadgeLabel(for: profile.name)
        let colorHex = badgeColorHex(for: badgeLabel)
        let targetIcon = iconURL(in: storage, for: profile.id)
        let stampFile = stampURL(in: storage, for: profile.id)
        let expected = Stamp(badgeLabel: badgeLabel, iconVersion: iconVersion)

        if let data = try? Data(contentsOf: stampFile),
           let existing = try? JSONDecoder().decode(Stamp.self, from: data),
           existing == expected,
           fm.isReadableFile(atPath: targetIcon.path) {
            return Prepared(badgeLabel: badgeLabel, colorHex: colorHex, iconURL: targetIcon)
        }

        let baseIconURL = engine.executable
            .deletingLastPathComponent() // MacOS
            .deletingLastPathComponent() // Contents
            .appendingPathComponent("Resources/app.icns")
        let baseIcon = NSImage(contentsOf: baseIconURL)
        let pngData = try renderBadgePNG(baseIcon: baseIcon, label: badgeLabel, size: 512)
        try pngData.write(to: targetIcon, options: .atomic)
        let encoded = try JSONEncoder().encode(expected)
        try encoded.write(to: stampFile, options: .atomic)
        return Prepared(badgeLabel: badgeLabel, colorHex: colorHex, iconURL: targetIcon)
    }

    // MARK: - Icon Rendering

    private static let badgePalette: [NSColor] = [
        NSColor(srgbRed: 0.09, green: 0.45, blue: 0.91, alpha: 1), // Vivid Blue
        NSColor(srgbRed: 0.05, green: 0.62, blue: 0.43, alpha: 1), // Emerald
        NSColor(srgbRed: 0.90, green: 0.36, blue: 0.07, alpha: 1), // Tangerine
        NSColor(srgbRed: 0.56, green: 0.24, blue: 0.86, alpha: 1), // Purple
        NSColor(srgbRed: 0.84, green: 0.16, blue: 0.35, alpha: 1), // Crimson Rose
        NSColor(srgbRed: 0.04, green: 0.56, blue: 0.68, alpha: 1), // Teal
        NSColor(srgbRed: 0.28, green: 0.32, blue: 0.84, alpha: 1), // Indigo
        NSColor(srgbRed: 0.78, green: 0.48, blue: 0.04, alpha: 1), // Amber
    ]

    private static func badgeColor(for label: String) -> NSColor {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in label.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return badgePalette[Int(hash % UInt64(badgePalette.count))]
    }

    public static func badgeColorHex(for label: String) -> String {
        let color = badgeColor(for: label).usingColorSpace(.sRGB) ?? badgePalette[0]
        let r = Int((color.redComponent * 255).rounded())
        let g = Int((color.greenComponent * 255).rounded())
        let b = Int((color.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Renders a compact, high-contrast rounded-square toolbar extension icon (e.g. 48x48 / 128x128)
    /// showing the Profile's badge label in bold white on its signature color.
    public static func renderToolbarBadgePNG(label: String, size: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw BrowserRuntimeError.message("无法创建扩展图标渲染缓冲区。")
        }
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw BrowserRuntimeError.message("无法创建扩展图标图形上下文。")
        }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let s = CGFloat(size)
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: s, height: s).fill()

        let inset = s * 0.04
        let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.22, yRadius: s * 0.22)
        badgeColor(for: label).setFill()
        path.fill()

        // Stack hyphenated codes like "103-1" onto two lines ("103" / "-1") so the font is ~2x
        // larger and clearly legible at 16pt toolbar size.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping

        if let dashIndex = label.lastIndex(of: "-"),
           dashIndex > label.startIndex,
           label.index(after: dashIndex) < label.endIndex {
            let topLine = String(label[..<dashIndex])
            let bottomLine = String(label[dashIndex...])
            let maxLineWidth = rect.width * 0.90

            func fitted(_ text: String, maxHeight: CGFloat, startFont: CGFloat) -> ([NSAttributedString.Key: Any], NSSize) {
                var size = startFont
                var attrs: [NSAttributedString.Key: Any] = [:]
                var measured = NSSize.zero
                while size >= s * 0.16 {
                    attrs = [
                        .font: NSFont.systemFont(ofSize: size, weight: .heavy),
                        .foregroundColor: NSColor.white,
                        .paragraphStyle: paragraph,
                    ]
                    measured = (text as NSString).size(withAttributes: attrs)
                    if measured.width <= maxLineWidth && measured.height <= maxHeight { break }
                    size -= max(1, s * 0.025)
                }
                return (attrs, measured)
            }

            let (topAttrs, topSize) = fitted(topLine, maxHeight: rect.height * 0.54, startFont: s * 0.52)
            let (botAttrs, botSize) = fitted(bottomLine, maxHeight: rect.height * 0.46, startFont: s * 0.44)
            let gap = -s * 0.06
            let totalH = topSize.height + botSize.height + gap
            let baseY = rect.minY + (rect.height - totalH) / 2

            let botRect = NSRect(
                x: rect.minX + (rect.width - botSize.width) / 2,
                y: baseY,
                width: botSize.width,
                height: botSize.height
            )
            let topRect = NSRect(
                x: rect.minX + (rect.width - topSize.width) / 2,
                y: baseY + botSize.height + gap,
                width: topSize.width,
                height: topSize.height
            )
            (topLine as NSString).draw(in: topRect, withAttributes: topAttrs)
            (bottomLine as NSString).draw(in: botRect, withAttributes: botAttrs)
        } else {
            let maxTextWidth = rect.width * 0.88
            let maxTextHeight = rect.height * 0.78
            var fontSize = s * 0.54
            var attributes: [NSAttributedString.Key: Any] = [:]
            var textSize = NSSize.zero
            while fontSize >= s * 0.16 {
                let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
                attributes = [
                    .font: font,
                    .foregroundColor: NSColor.white,
                    .paragraphStyle: paragraph,
                ]
                textSize = (label as NSString).size(withAttributes: attributes)
                if textSize.width <= maxTextWidth && textSize.height <= maxTextHeight {
                    break
                }
                fontSize -= max(1, s * 0.03)
            }

            let textRect = NSRect(
                x: rect.minX + (rect.width - textSize.width) / 2,
                y: rect.minY + (rect.height - textSize.height) / 2,
                width: textSize.width,
                height: textSize.height
            )
            (label as NSString).draw(in: textRect, withAttributes: attributes)
        }

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw BrowserRuntimeError.message("无法编码扩展图标 PNG 数据。")
        }
        return png
    }

    static func renderBadgePNG(baseIcon: NSImage?, label: String, size: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw BrowserRuntimeError.message("无法创建图标渲染缓冲区。")
        }
        rep.size = NSSize(width: size, height: size)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw BrowserRuntimeError.message("无法创建图标图形上下文。")
        }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high

        let s = CGFloat(size)
        let fullRect = NSRect(x: 0, y: 0, width: s, height: s)
        NSColor.clear.setFill()
        fullRect.fill()

        if let baseIcon {
            let iconInset = s * 0.06
            let iconRect = NSRect(
                x: iconInset,
                y: iconInset + s * 0.04,
                width: s - iconInset * 2,
                height: s - iconInset * 2
            )
            baseIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else {
            let fallbackRect = fullRect.insetBy(dx: s * 0.1, dy: s * 0.1)
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: fallbackRect).fill()
        }

        let pillWidth = s * 0.90
        let pillHeight = s * 0.40
        let pillRect = NSRect(
            x: (s - pillWidth) / 2,
            y: s * 0.05,
            width: pillWidth,
            height: pillHeight
        )
        let cornerRadius = pillHeight * 0.30
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: cornerRadius, yRadius: cornerRadius)

        let pillShadow = NSShadow()
        pillShadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        pillShadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
        pillShadow.shadowBlurRadius = s * 0.03
        NSGraphicsContext.saveGraphicsState()
        pillShadow.set()
        badgeColor(for: label).setFill()
        pillPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.95).setStroke()
        pillPath.lineWidth = max(2, s * 0.022)
        pillPath.stroke()

        let maxTextWidth = pillWidth * 0.86
        let maxTextHeight = pillHeight * 0.78
        var fontSize = pillHeight * 0.68
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping

        let textShadow = NSShadow()
        textShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        textShadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
        textShadow.shadowBlurRadius = s * 0.012

        var attributes: [NSAttributedString.Key: Any] = [:]
        var textSize = NSSize.zero
        while fontSize >= s * 0.12 {
            let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
            attributes = [
                .font: font,
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph,
                .shadow: textShadow,
            ]
            textSize = (label as NSString).size(withAttributes: attributes)
            if textSize.width <= maxTextWidth && textSize.height <= maxTextHeight {
                break
            }
            fontSize -= s * 0.02
        }

        let textRect = NSRect(
            x: pillRect.minX + (pillRect.width - textSize.width) / 2,
            y: pillRect.minY + (pillRect.height - textSize.height) / 2,
            width: textSize.width,
            height: textSize.height
        )
        (label as NSString).draw(in: textRect, withAttributes: attributes)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw BrowserRuntimeError.message("无法编码图标 PNG 数据。")
        }
        return png
    }
}
