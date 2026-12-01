import AnyBrowserCore
import Foundation
import XCTest

final class BitwardenDecoupleTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("anybrowser-bw-decouple-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testVaultwardenConfigRoundTrip() throws {
        var cfg = VaultwardenConfig.load(in: tempDir)
        XCTAssertEqual(cfg.serverURL, VaultwardenConfig.defaultServerURL)

        cfg.serverURL = "http://127.0.0.1:19999///"
        cfg.locale = "en-US"
        try VaultwardenConfig.save(cfg, in: tempDir)

        let reloaded = VaultwardenConfig.load(in: tempDir)
        XCTAssertEqual(reloaded.serverURL, "http://127.0.0.1:19999")
        XCTAssertEqual(reloaded.locale, "en-US")
    }

    func testAccountStoreAndIsolatedPasswordStore() throws {
        let profileID = UUID()
        let record = VaultwardenAccountRecord(
            email: "p-12345678@vw.local",
            name: "Test Profile",
            userId: nil,
            createdAt: "2026-12-01T00:00:00Z"
        )
        try VaultwardenAccountStore.save(record, password: "SuperSecretPassword123", for: profileID, in: tempDir)

        XCTAssertEqual(VaultwardenAccountStore.record(for: profileID, in: tempDir), record)
        XCTAssertEqual(VaultwardenAccountStore.password(for: profileID, in: tempDir), "SuperSecretPassword123")

        VaultwardenAccountStore.remove(for: profileID, in: tempDir)
        XCTAssertNil(VaultwardenAccountStore.record(for: profileID, in: tempDir))
        XCTAssertNil(VaultwardenAccountStore.password(for: profileID, in: tempDir))
    }

    func testBitwardenPatcherAppliesBothPatchesIdempotently() throws {
        let extDir = tempDir.appendingPathComponent("Bitwarden", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let bgURL = extDir.appendingPathComponent("background.js")

        // Minimal synthetic Bitwarden background.js matching the exact MV3 anchors
        let fixture = """
        function x(){convertAddLoginQueueMessageToCipherView(e){const a=new UriV;a.uri=e;const b=new LogV;b.u=1;const c=new CipV;return c.x=1,c.type=CType.Login}}
        pickCredential(e){return fn(this,arguments,void 0,function*({cipherIds:a,userVerification:b,assumeUserPresence:c,masterPasswordRepromptRequired:d}){if(c&&1===a.length&&!d)return{cipherId:a[0],userVerified:b};return null})}
        makeCredential(e){const r=yield s.confirmNewCredential({credentialName:p.rpEntity.name,userName:p.userEntity.name,userHandle:u.arrayToString(p.userEntity.id),userVerification:p.requireUserVerification,rpId:p.rpEntity.id});const id=yield Re(this.accountService.activeAccount$.pipe(mh));}
        bootstrap(){yield this.migrationRunner.run();const n=yield Re(this.accountService.accounts$),a=Object.keys(n);yield this.tokenService.cleanupTokenStorage(a),yield this.ipcContentScriptManagerService.init(),yield this.ipcService.init(),yield this.sharedUnlockPeerService.start();return a}
        """
        try Data(fixture.utf8).write(to: bgURL)

        let before = BitwardenPatcher.status(in: extDir)
        XCTAssertTrue(before.extensionPresent)
        XCTAssertFalse(before.fido2Patched)
        XCTAssertFalse(before.managedLoginPatched)

        let after = try BitwardenPatcher.patchIfNeeded(in: extDir)
        XCTAssertTrue(after.isFullyPatched)

        let patchedText = try String(contentsOf: bgURL, encoding: .utf8)
        XCTAssertTrue(patchedText.contains(BitwardenPatcher.fido2Marker))
        XCTAssertTrue(patchedText.contains(BitwardenPatcher.managedLoginMarker))
        XCTAssertTrue(patchedText.contains("managed-config.json"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: extDir.appendingPathComponent("background.js.orig").path))

        // Second pass must be an idempotent no-op
        let again = try BitwardenPatcher.patchIfNeeded(in: extDir)
        XCTAssertTrue(again.isFullyPatched)
        let secondText = try String(contentsOf: bgURL, encoding: .utf8)
        XCTAssertEqual(patchedText, secondText)
    }

    func testBitwardenInstallWritesAndCleansManagedConfig() async throws {
        let sharedDir = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: tempDir)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"name":"Bitwarden","version":"2026.11.0"}"#.utf8)
            .write(to: sharedDir.appendingPathComponent("manifest.json"))
        let fixture = """
        function x(){convertAddLoginQueueMessageToCipherView(e){const a=new UriV;a.uri=e;const b=new LogV;b.u=1;const c=new CipV;return c.x=1,c.type=CType.Login}}
        pickCredential(e){return fn(this,arguments,void 0,function*({cipherIds:a,userVerification:b,assumeUserPresence:c,masterPasswordRepromptRequired:d}){if(c&&1===a.length&&!d)return{cipherId:a[0],userVerified:b};return null})}
        makeCredential(e){const r=yield s.confirmNewCredential({credentialName:p.rpEntity.name,userName:p.userEntity.name,userHandle:u.arrayToString(p.userEntity.id),userVerification:p.requireUserVerification,rpId:p.rpEntity.id});const id=yield Re(this.accountService.activeAccount$.pipe(mh));}
        bootstrap(){yield this.migrationRunner.run();const n=yield Re(this.accountService.accounts$),a=Object.keys(n);yield this.tokenService.cleanupTokenStorage(a),yield this.ipcContentScriptManagerService.init(),yield this.ipcService.init(),yield this.sharedUnlockPeerService.start();return a}
        """
        try Data(fixture.utf8).write(to: sharedDir.appendingPathComponent("background.js"))

        var profile = BrowserProfile(name: "Decouple Test", port: 9222, seed: 42)
        profile.launch.sharedExtensions = [SharedExtensions.bitwardenName]

        let record = VaultwardenAccountRecord(
            email: "test@vw.local",
            name: "Decouple Test",
            userId: nil,
            createdAt: "2026-12-01T00:00:00Z"
        )
        try VaultwardenAccountStore.save(record, password: "TestMasterPassword99", for: profile.id, in: tempDir)

        let userDataDir = tempDir.appendingPathComponent("Profiles/\(profile.id.uuidString.lowercased())", isDirectory: true)
        await BitwardenInstall.prepare(for: profile, in: tempDir, userDataDirectory: userDataDir)

        let isolatedDir = BitwardenInstall.directory(in: tempDir, for: profile.id)
        let managedURL = isolatedDir.appendingPathComponent(BitwardenInstall.managedConfigFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path))

        let managedData = try Data(contentsOf: managedURL)
        let managed = try JSONDecoder().decode(BitwardenManagedConfig.self, from: managedData)
        XCTAssertEqual(managed.email, "test@vw.local")
        XCTAssertEqual(managed.password, "TestMasterPassword99")
        XCTAssertEqual(managed.vaultTimeout, "never")

        // Once Chromium persists Local Extension Settings, next prepare removes managed-config.json
        let extStorage = userDataDir
            .appendingPathComponent("Default/Local Extension Settings/\(SharedExtensions.bitwardenExtensionID)", isDirectory: true)
        try FileManager.default.createDirectory(at: extStorage, withIntermediateDirectories: true)

        await BitwardenInstall.prepare(for: profile, in: tempDir, userDataDirectory: userDataDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedURL.path))
    }
}
