import Darwin
import Foundation

/// Minimal 6-field contract written to `<profile-ext>/Bitwarden/managed-config.json`
/// ONLY before first login (or after an explicit reset) and removed once the extension
/// persists its own login state into Chromium storage.
public struct BitwardenManagedConfig: Codable, Equatable, Sendable {
    public var serverUrl: String
    public var email: String
    public var password: String
    public var name: String
    public var vaultTimeout: String
    public var locale: String

    public init(
        serverUrl: String,
        email: String,
        password: String,
        name: String,
        vaultTimeout: String = "never",
        locale: String = "zh-CN"
    ) {
        self.serverUrl = serverUrl
        self.email = email
        self.password = password
        self.name = name
        self.vaultTimeout = vaultTimeout
        self.locale = locale
    }
}

/// Pure Swift idempotent patcher for the locked Bitwarden MV3 extension (`background.js`).
/// Replaces external Node.js `patch-bitwarden-fido2.mjs` and `bw-seed-profile.mjs` LevelDB injection.
public enum BitwardenPatcher {
    public static let fido2Marker = "/* ANYBROWSER_FIDO2_SILENT_PATCH_V1 */"
    public static let managedLoginMarker = "/* ANYBROWSER_MANAGED_LOGIN_PATCH_V1 */"
    public static let loopbackHttpMarker = "/* ANYBROWSER_LOOPBACK_HTTP_PATCH_V1 */"

    public struct PatchStatus: Equatable, Sendable {
        public var fido2Patched: Bool
        public var managedLoginPatched: Bool
        public var extensionPresent: Bool

        public var isFullyPatched: Bool {
            extensionPresent && fido2Patched && managedLoginPatched
        }
    }

    public static func status(in extensionDirectory: URL) -> PatchStatus {
        let bgURL = extensionDirectory.appendingPathComponent("background.js")
        guard let handle = try? FileHandle(forReadingFrom: bgURL) else {
            return PatchStatus(fido2Patched: false, managedLoginPatched: false, extensionPresent: false)
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512)) ?? Data()
        let text = String(decoding: head, as: UTF8.self)
        return PatchStatus(
            fido2Patched: text.contains(fido2Marker),
            managedLoginPatched: text.contains(managedLoginMarker),
            extensionPresent: true
        )
    }

    /// Applies both the FIDO2 silent auto-confirm patch and the managed-config auto-login patch
    /// idempotently to `background.js`, keeping a one-time pristine backup at `background.js.orig`.
    @discardableResult
    public static func patchIfNeeded(in extensionDirectory: URL) throws -> PatchStatus {
        let bgURL = extensionDirectory.appendingPathComponent("background.js")
        let backupURL = extensionDirectory.appendingPathComponent("background.js.orig")
        guard FileManager.default.fileExists(atPath: bgURL.path) else {
            throw ProfileError.invalid("未找到 Bitwarden 扩展文件：\(bgURL.path)")
        }

        var code = try String(contentsOf: bgURL, encoding: .utf8)
        let hadFido2 = code.contains(fido2Marker)
        let hadManaged = code.contains(managedLoginMarker)
        let hadLoopbackBg = code.contains(loopbackHttpMarker)

        if !(hadFido2 && hadManaged && hadLoopbackBg) {
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                try? FileManager.default.copyItem(at: bgURL, to: backupURL)
            }

            var prefixMarkers = ""
            if !hadFido2 {
                code = try applyFido2SilentPatch(to: code)
                prefixMarkers += fido2Marker + "\n"
            }
            if !hadManaged {
                code = try applyManagedLoginPatch(to: code)
                prefixMarkers += managedLoginMarker + "\n"
            }
            if !hadLoopbackBg {
                code = applyLoopbackHttpPatch(to: code)
                prefixMarkers += loopbackHttpMarker + "\n"
            }

            let finalCode = prefixMarkers + code
            try PrivateFile.update(
                Data(finalCode.utf8),
                at: bgURL,
                stagingIn: extensionDirectory,
                failure: "无法写入 Bitwarden 扩展补丁。"
            )
        }

        // Also allow loopback http://127.0.0.1 & http://localhost in popup/main.js so the popup
        // can talk directly to local Vaultwarden without requiring HTTPS or an open public tunnel.
        let popupURL = extensionDirectory.appendingPathComponent("popup/main.js")
        if FileManager.default.fileExists(atPath: popupURL.path),
           let popupCode = try? String(contentsOf: popupURL, encoding: .utf8),
           !popupCode.contains(loopbackHttpMarker) {
            let popupBackup = extensionDirectory.appendingPathComponent("popup/main.js.orig")
            if !FileManager.default.fileExists(atPath: popupBackup.path) {
                try? FileManager.default.copyItem(at: popupURL, to: popupBackup)
            }
            let patchedPopup = loopbackHttpMarker + "\n" + applyLoopbackHttpPatch(to: popupCode)
            try? PrivateFile.update(
                Data(patchedPopup.utf8),
                at: popupURL,
                stagingIn: extensionDirectory.appendingPathComponent("popup", isDirectory: true),
                failure: ""
            )
        }

        return PatchStatus(fido2Patched: true, managedLoginPatched: true, extensionPresent: true)
    }

    // MARK: - Patch 1: FIDO2 Silent Auto-Confirm (ported from patch-bitwarden-fido2.mjs)

    private static func applyFido2SilentPatch(to code: String) throws -> String {
        let ctorPattern = #"convertAddLoginQueueMessageToCipherView\([^)]*\)\{const \w+=new (\w+);\w+\.uri=[^;]+;const \w+=new (\w+);[^;]+;const \w+=new (\w+);return [^}]+?,\w+\.type=(\w+)\.Login"#
        guard let ctorMatch = firstMatch(pattern: ctorPattern, in: code),
              let loginUriCls = capture(ctorMatch, at: 1, in: code),
              let loginCls = capture(ctorMatch, at: 2, in: code),
              let cipherCls = capture(ctorMatch, at: 3, in: code),
              let cipherTypeEnum = capture(ctorMatch, at: 4, in: code) else {
            throw ProfileError.invalid("当前 Bitwarden 扩展版本无法定位 FIDO2 CipherView 符号。")
        }

        let pickPattern = #"(pickCredential\(\w+\)\{return \w+\(this,arguments,void 0,function\*\(\{cipherIds:(\w+),userVerification:(\w+),assumeUserPresence:(\w+),masterPasswordRepromptRequired:(\w+)\}\)\{)if\(\4&&1===\2\.length&&!\5\)return\{cipherId:\2\[0\],userVerified:\3\};"#
        guard let pickMatch = firstMatch(pattern: pickPattern, in: code),
              let pickPrefix = capture(pickMatch, at: 1, in: code),
              let pCipherIds = capture(pickMatch, at: 2, in: code),
              let pUV = capture(pickMatch, at: 3, in: code),
              let pReprompt = capture(pickMatch, at: 5, in: code),
              let pickRange = Range(pickMatch.range, in: code) else {
            throw ProfileError.invalid("当前 Bitwarden 扩展版本无法定位 FIDO2 pickCredential 锚点。")
        }
        let pickReplacement =
            "\(pickPrefix)"
            + "if(1===\(pCipherIds).length&&!\(pReprompt)){"
            + "yield new Promise(_r=>setTimeout(_r,300+Math.floor(Math.random()*500)));"
            + "return{cipherId:\(pCipherIds)[0],userVerified:\(pUV)}}"

        let makePattern = #"const (\w+)=yield (\w+)\.confirmNewCredential\(\{credentialName:(\w+)\.rpEntity\.name,userName:\3\.userEntity\.name,userHandle:(\w+)\.arrayToString\(\3\.userEntity\.id\),userVerification:\3\.requireUserVerification,rpId:\3\.rpEntity\.id\}\)"#
        guard let makeMatch = firstMatch(pattern: makePattern, in: code),
              let mRespVar = capture(makeMatch, at: 1, in: code),
              let mSessionVar = capture(makeMatch, at: 2, in: code),
              let mParamsVar = capture(makeMatch, at: 3, in: code),
              let mFido2UtilsVar = capture(makeMatch, at: 4, in: code),
              let makeRange = Range(makeMatch.range, in: code) else {
            throw ProfileError.invalid("当前 Bitwarden 扩展版本无法定位 FIDO2 makeCredential 锚点。")
        }

        let afterStart = makeMatch.range.location
        let nsCode = code as NSString
        let sliceLen = min(900, nsCode.length - afterStart)
        let afterSlice = nsCode.substring(with: NSRange(location: afterStart, length: sliceLen))
        let uidPattern = #"const \w+=yield (\w+)\(this\.accountService\.activeAccount\$\.pipe\((\w+)\)\)"#
        guard let uidMatch = firstMatch(pattern: uidPattern, in: afterSlice),
              let firstValueFromFn = capture(uidMatch, at: 1, in: afterSlice),
              let getUserIdOp = capture(uidMatch, at: 2, in: afterSlice) else {
            throw ProfileError.invalid("当前 Bitwarden 扩展版本无法定位 FIDO2 activeAccount$ 锚点。")
        }

        let makeReplacement =
            "const \(mRespVar)=yield(async()=>{"
            + "try{"
            + "const _t0=Date.now(),_delay=300+Math.floor(Math.random()*500);"
            + "const _uid=await \(firstValueFromFn)(this.accountService.activeAccount$.pipe(\(getUserIdOp)));"
            + "const _u=new \(loginUriCls);_u.uri=\"https://\"+\(mParamsVar).rpEntity.id;"
            + "const _l=new \(loginCls);_l.uris=[_u];_l.username=\(mParamsVar).userEntity.name||\"\";"
            + "const _cv=new \(cipherCls);_cv.name=\(mParamsVar).rpEntity.name||\(mParamsVar).rpEntity.id;_cv.type=\(cipherTypeEnum).Login;_cv.login=_l;"
            + "const _c=await this.cipherService.createWithServer(_cv,_uid);"
            + "const _rem=_delay-(Date.now()-_t0);if(_rem>0)await new Promise(_r=>setTimeout(_r,_rem));"
            + "if(_c&&_c.id)return{cipherId:_c.id,userVerified:!0}"
            + "}catch(_e){this.logService&&this.logService.warning(\"[AnyBrowserFido2] Silent create fallback: \"+_e)}"
            + "return await \(mSessionVar).confirmNewCredential({"
            + "credentialName:\(mParamsVar).rpEntity.name,"
            + "userName:\(mParamsVar).userEntity.name,"
            + "userHandle:\(mFido2UtilsVar).arrayToString(\(mParamsVar).userEntity.id),"
            + "userVerification:\(mParamsVar).requireUserVerification,"
            + "rpId:\(mParamsVar).rpEntity.id})"
            + "})()"

        var patched = code
        // Replace higher range first so indices stay valid.
        if pickRange.lowerBound > makeRange.lowerBound {
            patched.replaceSubrange(pickRange, with: pickReplacement)
            patched.replaceSubrange(makeRange, with: makeReplacement)
        } else {
            patched.replaceSubrange(makeRange, with: makeReplacement)
            patched.replaceSubrange(pickRange, with: pickReplacement)
        }
        return patched
    }

    // MARK: - Patch 2: Managed-Config Auto-Login inside MainBackground.bootstrap()

    private static func applyManagedLoginPatch(to code: String) throws -> String {
        let anchorPattern = #"const (\w+)=yield (\w+)\(this\.accountService\.accounts\$\),(\w+)=Object\.keys\(\1\);yield this\.tokenService\.cleanupTokenStorage\(\3\),yield this\.ipcContentScriptManagerService\.init\(\),yield this\.ipcService\.init\(\),yield this\.sharedUnlockPeerService\.start\(\);"#
        guard let match = firstMatch(pattern: anchorPattern, in: code),
              let accountsVar = capture(match, at: 1, in: code),
              let firstValueFromFn = capture(match, at: 2, in: code),
              let keysVar = capture(match, at: 3, in: code),
              let range = Range(match.range, in: code) else {
            throw ProfileError.invalid("当前 Bitwarden 扩展版本无法定位 MainBackground.bootstrap 锚点。")
        }

        // Uses Bitwarden's own native services on `this` to sign in & unlock from managed-config.json
        // only when no account exists yet in chrome.storage.local. Runs right after ipcService.init().
        let helper = """
        let \(accountsVar)=yield \(firstValueFromFn)(this.accountService.accounts$), \(keysVar)=Object.keys(\(accountsVar));yield this.tokenService.cleanupTokenStorage(\(keysVar)),yield this.ipcContentScriptManagerService.init(),yield this.ipcService.init(),yield this.sharedUnlockPeerService.start();if(0===\(keysVar).length){yield(async()=>{try{const _r=await fetch(chrome.runtime.getURL("managed-config.json"));if(!_r.ok)return;const _c=await _r.json();if(!_c||!_c.serverUrl||!_c.email||!_c.password)return;const _base=String(_c.serverUrl).replace(/\\/+$/,"");const _email=String(_c.email).trim().toLowerCase();const _pw=String(_c.password);const _pre=await fetch(_base+"/identity/accounts/prelogin",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({email:_email})});if(!_pre.ok)return;const _pj=await _pre.json();const _kdf=_pj.kdf??_pj.Kdf??0;const _iters=_pj.kdfIterations??_pj.KdfIterations??600000;if(_kdf!==0)return;const _enc=new TextEncoder();const _km=await crypto.subtle.importKey("raw",_enc.encode(_pw),"PBKDF2",!1,["deriveBits"]);const _mk=new Uint8Array(await crypto.subtle.deriveBits({name:"PBKDF2",salt:_enc.encode(_email),iterations:_iters,hash:"SHA-256"},_km,256));const _km2=await crypto.subtle.importKey("raw",_mk,"PBKDF2",!1,["deriveBits"]);const _hb=new Uint8Array(await crypto.subtle.deriveBits({name:"PBKDF2",salt:_enc.encode(_pw),iterations:1,hash:"SHA-256"},_km2,256));let _bs="";for(let i=0;i<_hb.length;i++)_bs+=String.fromCharCode(_hb[i]);const _mph=btoa(_bs);const _appId=await this.appIdService.getAppId();const _form=new URLSearchParams({scope:"api offline_access",client_id:"browser",deviceType:"2",deviceIdentifier:_appId,deviceName:"chrome",grant_type:"password",username:_email,password:_mph});const _tr=await fetch(_base+"/identity/connect/token",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:_form.toString()});if(!_tr.ok)return;const _tj=await _tr.json();if(!_tj.access_token||!_tj.Key||!_tj.PrivateKey)return;const _jp=_tj.access_token.split(".")[1].replace(/-/g,"+").replace(/_/g,"/");const _uid=JSON.parse(atob(_jp+"=".repeat((4-_jp.length%4)%4))).sub;if(!_uid)return;await this.environmentService.setEnvironment("Self-hosted",{base:_base});await this.accountService.addAccount(_uid,{name:_c.name||_email.split("@")[0],email:_email,emailVerified:!0});await this.environmentService.seedUserEnvironment(_uid);await this.kdfConfigService.setKdfConfig(_uid,{kdfType:_kdf,iterations:_iters,toSdkConfig:()=>({pBKDF2:{iterations:_iters}})});await this.accountCryptographicStateService.setAccountCryptographicState({V1:{private_key:_tj.PrivateKey}},_uid);await this.masterPasswordService.setMasterPasswordUnlockData({toJSON:()=>({salt:_email,kdf:{kdfType:_kdf,iterations:_iters},masterKeyWrappedUserKey:_tj.Key})},_uid);await this.userDecryptionOptionsService.setUserDecryptionOptionsById(_uid,{hasMasterPassword:!0});await this.tokenService.setTokens(_tj.access_token,"lock",_c.vaultTimeout||"never",_tj.refresh_token||null,null);await this.vaultTimeoutSettingsService.setVaultTimeout(_uid,_c.vaultTimeout||"never");await this.vaultTimeoutSettingsService.setVaultTimeoutAction(_uid,"lock");await this.accountService.switchAccount(_uid);await this.unlockService.unlockWithMasterPassword(_uid,_pw);if(_c.locale)await this.i18nService.setLocale(_c.locale);await chrome.storage.local.set({global_vaultBrowserIntroCarousel_introCarouselDismissed:{__json__:!0,value:"true"},global_vaultBrowserDefaultPasswordManagerPrompt_defaultPasswordManagerPromptDismissed:{__json__:!0,value:"true"},global_vaultBrowserDefaultPasswordManagerPrompt_defaultPasswordManagerPromptFreshInstallEligible:{__json__:!0,value:"false"}});}catch(_e){self.__abManagedLoginError=String((_e&&_e.stack)||_e);this.logService&&this.logService.warning("[AnyBrowserManagedLogin] Auto-login skipped: "+_e)}})();}
        """

        var patched = code
        patched.replaceSubrange(range, with: helper)
        return patched
    }

    // MARK: - Patch 3: Allow loopback http://127.0.0.1 & http://localhost (remote URLs still require HTTPS)

    private static func applyLoopbackHttpPatch(to code: String) -> String {
        let pattern = #"!([A-Za-z0-9_.$]+)\.startsWith\("https://"\)(&&!this\.platformUtilsService\.isDev\(\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return code }
        let replacement = #"!$1.startsWith("https://")&&!$1.startsWith("http://127.0.0.1")&&!$1.startsWith("http://localhost")$2"#
        return regex.stringByReplacingMatches(
            in: code,
            options: [],
            range: NSRange(code.startIndex..., in: code),
            withTemplate: replacement
        )
    }

    private static func firstMatch(pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        return regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    }

    private static func capture(_ match: NSTextCheckingResult, at index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }
}

/// Manages each Profile's isolated copy of the locked Bitwarden extension under
/// `<storage>/Extensions/<uuid>/Bitwarden/`, mirroring `PasskeyBoxInstall`.
/// APFS copy-on-write cloning keeps per-Profile disk overhead near zero while allowing
/// each Profile to receive its own `0600` `managed-config.json` before first login.
public enum BitwardenInstall {
    public static let managedConfigFile = "managed-config.json"

    public static func directory(in storage: URL, for id: UUID) -> URL {
        ProfileExtensions.root(in: storage, for: id).appendingPathComponent("Bitwarden", isDirectory: true)
    }

    /// Prepares the Profile's Bitwarden extension copy, applies pure-Swift patches, pins the icon,
    /// and writes (before first login) or cleans up (after login) `managed-config.json`.
    public static func prepare(
        for profile: BrowserProfile,
        in storage: URL,
        userDataDirectory: URL,
        forceResetStorage: Bool = false
    ) async {
        guard profile.launch.sharedExtensions.contains(SharedExtensions.bitwardenName) else { return }

        let defaultDir = userDataDirectory.appendingPathComponent("Default", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: defaultDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        BitwardenProfileSeeder.ensureExtensionPinned(
            in: defaultDir.appendingPathComponent("Preferences"),
            extensionID: SharedExtensions.bitwardenExtensionID
        )

        let sharedSource = SharedExtensions.directory(named: SharedExtensions.bitwardenName, in: storage)
        guard FileManager.default.fileExists(atPath: sharedSource.appendingPathComponent("manifest.json").path) else {
            return
        }

        // Sync per-Profile APFS copy of the shared Bitwarden extension and apply pure-Swift patches.
        guard let target = try? syncProfileCopy(from: sharedSource, in: storage, for: profile.id) else {
            return
        }
        _ = try? BitwardenPatcher.patchIfNeeded(in: target)

        let extStorage = defaultDir
            .appendingPathComponent("Local Extension Settings", isDirectory: true)
            .appendingPathComponent(SharedExtensions.bitwardenExtensionID, isDirectory: true)
        if forceResetStorage {
            try? FileManager.default.removeItem(at: extStorage)
        }

        let managedConfigURL = target.appendingPathComponent(managedConfigFile)

        // If Chromium already has Bitwarden storage, login is complete — delete managed-config.json
        // so plaintext credentials never linger on disk.
        if FileManager.default.fileExists(atPath: extStorage.path) {
            try? FileManager.default.removeItem(at: managedConfigURL)
            return
        }

        // First launch (or after explicit reset): resolve or provision the Profile's Vaultwarden account.
        let config = VaultwardenConfig.load(in: storage)
        guard let credentials = await resolveOrProvisionCredentials(for: profile, config: config, in: storage) else {
            try? FileManager.default.removeItem(at: managedConfigURL)
            return
        }

        let managed = BitwardenManagedConfig(
            serverUrl: config.normalizedServerURL.absoluteString,
            email: credentials.email,
            password: credentials.password,
            name: credentials.name,
            vaultTimeout: "never",
            locale: config.locale
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(managed),
           let parent = try? ProfileExtensions.prepareRoot(in: storage, for: profile.id) {
            try? PrivateFile.update(data, at: managedConfigURL, stagingIn: parent, failure: "")
        }
    }

    private static func resolveOrProvisionCredentials(
        for profile: BrowserProfile,
        config: VaultwardenConfig,
        in storage: URL
    ) async -> (email: String, password: String, name: String)? {
        if let record = VaultwardenAccountStore.record(for: profile.id, in: storage),
           let password = VaultwardenAccountStore.password(for: profile.id, in: storage),
           !password.isEmpty {
            return (record.email, password, record.name)
        }

        // Auto-provision a fresh isolated account directly via Vaultwarden HTTP API when online.
        let serverURL = config.normalizedServerURL
        guard let serverCfg = try? await VaultwardenClient.fetchServerConfig(serverURL: serverURL),
              !serverCfg.disableUserRegistration else {
            return nil
        }

        let identity = VaultwardenClient.makeAccountIdentity(for: profile)
        let unified = VaultwardenAccountStore.unifiedPassword(in: storage)
        let password = (unified?.isEmpty == false) ? unified! : VaultwardenClient.generateRandomPassword()
        guard let record = try? await VaultwardenClient.registerAccount(
            serverURL: serverURL,
            email: identity.email,
            name: identity.displayName,
            password: password
        ) else {
            return nil
        }
        // Only save a per-Profile password override when not using the unified master password.
        let perProfilePassword = (unified?.isEmpty == false) ? nil : password
        try? VaultwardenAccountStore.save(record, password: perProfilePassword, for: profile.id, in: storage)
        return (record.email, password, record.name)
    }

    /// Mirrors `PasskeyBoxInstall.prepare`: clones the shared Bitwarden directory into
    /// `<storage>/Extensions/<uuid>/Bitwarden/` only when missing or when manifest version changes.
    private static func syncProfileCopy(from source: URL, in storage: URL, for id: UUID) throws -> URL {
        let target = directory(in: storage, for: id)
        let parent = try ProfileExtensions.prepareRoot(in: storage, for: id)

        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        where name.hasPrefix(".Bitwarden-") {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }

        let sourceVersion = manifestVersion(in: source)
        let targetVersion = manifestVersion(in: target)
        let needsCopy = !FileManager.default.fileExists(atPath: target.appendingPathComponent("background.js").path)
            || sourceVersion != targetVersion

        if needsCopy {
            let staging = parent.appendingPathComponent(".Bitwarden-\(UUID().uuidString)", isDirectory: true)
            let retired = parent.appendingPathComponent(".Bitwarden-old-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.copyItem(at: source, to: staging)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.moveItem(at: target, to: retired)
            }
            do {
                try FileManager.default.moveItem(at: staging, to: target)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                try? FileManager.default.moveItem(at: retired, to: target)
                throw error
            }
            try? FileManager.default.removeItem(at: retired)
        }

        return target
    }

    private static func manifestVersion(in directory: URL) -> String? {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["version"] as? String
    }
}
