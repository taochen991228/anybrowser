@testable import AnyBrowserCore
import Foundation
import Testing

struct ProfileDockIconTests {
    @Test("dockBadgeLabel extracts compact prefix codes from Profile names")
    func dockBadgeLabelExtraction() {
        #expect(ProfileDockIcon.dockBadgeLabel(for: "103-1_卢晴祺") == "103-1")
        #expect(ProfileDockIcon.dockBadgeLabel(for: "102-1 樊怡珂") == "102-1")
        #expect(ProfileDockIcon.dockBadgeLabel(for: "104-1-陈康乐") == "104-1")
        #expect(ProfileDockIcon.dockBadgeLabel(for: "US-01_Alice") == "US-01")
        #expect(ProfileDockIcon.dockBadgeLabel(for: "工作号") == "工作号")
        #expect(ProfileDockIcon.dockBadgeLabel(for: "   ") == "AB")
    }

    @Test("prepare renders, caches, updates on rename, and removes PNG")
    func prepareCachesAndUpdatesIcon() throws {
        let storage = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-dockicon-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: storage) }

        let engine = BrowserEngine(
            version: "148.0.7778.215",
            executable: URL(fileURLWithPath: "/bin/true"),
            passkeyBoxDirectory: storage
        )
        var profile = BrowserProfile(name: "103-1_卢晴祺", port: 9333)
        let first = try ProfileDockIcon.prepare(for: profile, engine: engine, in: storage)
        #expect(first.badgeLabel == "103-1")
        let pngHeader = try Data(contentsOf: first.iconURL).prefix(8)
        #expect(pngHeader == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))

        profile.name = "104-2_陈康乐"
        let second = try ProfileDockIcon.prepare(for: profile, engine: engine, in: storage)
        #expect(second.badgeLabel == "104-2")

        ProfileDockIcon.remove(for: profile.id, in: storage)
        #expect(!FileManager.default.fileExists(atPath: first.iconURL.path))
    }
}
