import Foundation

// Strict fail-closed egress gate lifecycle for running Profiles:
// 1. Every proxied Profile with `proxyGuard.enabled` starts its `AnyBrowserRelay` with the gate CLOSED.
// 2. Before start pages open, `verifyAndArmGateOnLaunch` checks the real exit IP through the Profile's
//    proxy chain. On the very first non-CN check with no pinned IP yet, it auto-binds `pinnedIP`.
// 3. Only an exact match to `pinnedIP` (and non-CN) opens the gate with a 90s lease.
// 4. While running, a background watchdog re-verifies every 45s to renew the lease.
//    - Any IP change (even 1 digit) or CN exit trips the gate immediately, kills all active TCP
//      connections, and stays closed until the user manually intervenes.
//    - A transient proxy/network outage trips the gate immediately, then auto-rechecks on a
//      15s → 30s → 60s backoff; it ONLY re-opens if the exit IP returns to the exact `pinnedIP`.
// 5. A manual pause stays closed until the user clicks "复检并恢复".
extension LaunchCoordinator {
    /// Current runtime gate status for `id`.
    public func gateStatus(for id: UUID) -> ProfileGateStatus {
        if let status = gateStatuses[id] { return status }
        guard let profile = profile(id), profile.proxyGuard.enabled,
              (try? profile.proxyChain()) != nil else { return .unprotected }
        return .unprotected
    }

    /// Runs right after Chromium + AnyBrowserRelay are up, before start URLs navigate.
    func verifyAndArmGateOnLaunch(for id: UUID) async -> [String] {
        guard runtime.hasRelayControl(for: id),
              let current = profile(id), current.proxyGuard.enabled,
              (try? current.proxyChain()) != nil else {
            gateStatuses[id] = .unprotected
            return []
        }
        gateStatuses[id] = .checking("正在验证出口 IP，外网暂未放行…")
        let result = await evaluateAndApplyGate(for: id, allowInitialBind: true, startAutoRetryOnTransient: true)
        switch result {
        case .opened:
            startGateWatchdog(for: id)
            return []
        case .tripped(let reason):
            return ["外网已熔断：\(reason)"]
        }
    }

    /// Manually pauses outbound traffic immediately, killing all active connections. Never auto-resumes.
    public func pauseNetwork(for id: UUID) {
        stopGateWatchdog(for: id)
        let reason = "已手动暂停外网"
        _ = runtime.closeRelayGate(for: id, reason: reason)
        gateStatuses[id] = .paused(reason: reason)
    }

    /// Re-verifies exit IP immediately and opens the gate only if it matches `pinnedIP` and is non-CN.
    @discardableResult
    public func recheckAndResume(for id: UUID) async -> Bool {
        stopGateWatchdog(for: id)
        guard let current = profile(id), current.proxyGuard.enabled,
              (try? current.proxyChain()) != nil else {
            gateStatuses[id] = .unprotected
            return false
        }
        guard runtime.hasRelayControl(for: id) else {
            gateStatuses[id] = .tripped(reason: "此浏览器不是由当前 AnyBrowser 实例启动，无法热控闸门，请重启该 Profile。",
                                        observedIP: nil, nextRetryAt: nil, policyViolation: true)
            return false
        }
        gateStatuses[id] = .checking("正在复检出口 IP…")
        let result = await evaluateAndApplyGate(for: id, allowInitialBind: true, startAutoRetryOnTransient: true)
        if case .opened = result {
            startGateWatchdog(for: id)
            return true
        }
        return false
    }

    /// Explicitly binds (or rebinds) a Profile's static pinned IP to `exit`, refusing mainland China.
    public func rebindPinnedIP(for id: UUID, to exit: ProxyExit) throws {
        guard var current = profile(id) else { throw ProfileError.invalid("找不到这个 Profile。") }
        if current.proxyGuard.blockMainlandChina && (ExitGuard.isMainlandChina(exit) || exit.countryCode.isEmpty) {
            throw ProfileError.invalid("检测到中国大陆或未知地区出口（\(exit.ip)），禁止绑定为静态出口。")
        }
        guard ProxyGuardSettings.isValidPublicIP(exit.ip) else {
            throw ProfileError.invalid("出口地址 \(exit.ip) 不是有效的公网 IP。")
        }
        current.proxyGuard.pinnedIP = exit.ip
        try store.save(current)
        try? proxyLibrary.recordExit(exit, forProfile: id, proxy: current.proxySpec)
    }

    /// Clears a Profile's pinned IP. If the Profile is currently running with guard enabled, closes
    /// the gate immediately so it cannot continue unchecked.
    public func clearPinnedIP(for id: UUID) throws {
        guard var current = profile(id) else { throw ProfileError.invalid("找不到这个 Profile。") }
        current.proxyGuard.pinnedIP = ""
        try store.save(current)
        if (runtime.status(for: id).isRunning || runtime.hasSharedRelay(for: id)), current.proxyGuard.enabled {
            stopGateWatchdog(for: id)
            _ = runtime.closeRelayGate(for: id, reason: "静态 IP 绑定已清除，请复检并重新绑定")
            gateStatuses[id] = .tripped(reason: "静态 IP 绑定已清除，请点击「复检并恢复」重新绑定非大陆出口 IP。",
                                        observedIP: nil, nextRetryAt: nil, policyViolation: true)
        }
    }

    /// Stops any running watchdog and clears gate status once a Profile's browser stops.
    func clearGateState(for id: UUID) {
        stopGateWatchdog(for: id)
        gateStatuses[id] = nil
    }

    // MARK: Internal gate evaluation & watchdog

    private enum GateApplyOutcome {
        case opened
        case tripped(String)
    }

    private func evaluateAndApplyGate(for id: UUID, allowInitialBind: Bool,
                                      startAutoRetryOnTransient: Bool,
                                      retryStep: Int = 0) async -> GateApplyOutcome {
        guard var current = profile(id), current.proxyGuard.enabled,
              (try? current.proxyChain()) != nil else {
            gateStatuses[id] = .unprotected
            return .opened
        }
        let spec = current.proxySpec
        let exit = await exitLookup(spec)
        // Re-check that the Profile wasn't stopped or manually paused while the probe was in flight.
        if case .paused = gateStatuses[id] { return .tripped("已手动暂停外网") }
        guard let latest = profile(id) else { return .tripped("Profile 已被移除") }
        current = latest

        guard let exit else {
            let reason = "无法通过代理查询出口 IP（代理可能已断开或超时），已自动熔断。"
            _ = runtime.closeRelayGate(for: id, reason: reason)
            if startAutoRetryOnTransient {
                scheduleTransientRetry(for: id, reason: reason, step: retryStep)
            } else {
                gateStatuses[id] = .tripped(reason: reason, observedIP: nil, nextRetryAt: nil, policyViolation: false)
            }
            return .tripped(reason)
        }

        try? proxyLibrary.recordExit(exit, forProfile: id, proxy: current.proxySpec)
        switch ExitGuard.evaluate(exit, against: current.proxyGuard) {
        case .allowed:
            let lease = ProxyGuardSettings.defaultLeaseSeconds
            let now = Date()
            _ = runtime.openRelayGate(for: id, lease: lease)
            gateStatuses[id] = .open(ip: exit.ip, country: exit.countryCode,
                                     checkedAt: now, leaseUntil: now.addingTimeInterval(lease))
            return .opened

        case .bindInitial(let initial):
            guard allowInitialBind else {
                let reason = "未绑定静态出口 IP，已熔断。"
                _ = runtime.closeRelayGate(for: id, reason: reason)
                gateStatuses[id] = .tripped(reason: reason, observedIP: initial.ip, nextRetryAt: nil, policyViolation: true)
                return .tripped(reason)
            }
            if !store.isReadOnly {
                var updated = current
                updated.proxyGuard.pinnedIP = initial.ip
                try? store.save(updated)
            }
            let lease = ProxyGuardSettings.defaultLeaseSeconds
            let now = Date()
            _ = runtime.openRelayGate(for: id, lease: lease)
            gateStatuses[id] = .open(ip: initial.ip, country: initial.countryCode,
                                     checkedAt: now, leaseUntil: now.addingTimeInterval(lease))
            return .opened

        case .blocked(let reason, let isPolicyViolation):
            _ = runtime.closeRelayGate(for: id, reason: reason)
            if !isPolicyViolation && startAutoRetryOnTransient {
                scheduleTransientRetry(for: id, reason: reason, step: retryStep)
            } else {
                // Policy violation (IP drift or CN exit): stay strictly closed, never auto-reopen.
                gateStatuses[id] = .tripped(reason: reason, observedIP: exit.ip, nextRetryAt: nil, policyViolation: true)
            }
            return .tripped(reason)
        }
    }

    private func startGateWatchdog(for id: UUID) {
        stopGateWatchdog(for: id)
        gateWatchdogs[id] = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(ProxyGuardSettings.checkIntervalSeconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard (self.runtime.status(for: id).isRunning || self.runtime.hasSharedRelay(for: id)),
                      self.runtime.hasRelayControl(for: id) else {
                    self.clearGateState(for: id)
                    return
                }
                if case .paused = self.gateStatuses[id] { return }
                let outcome = await self.evaluateAndApplyGate(for: id, allowInitialBind: false,
                                                              startAutoRetryOnTransient: true, retryStep: 0)
                if case .tripped(let reason) = outcome {
                    self.lateWarnings.send((id, ["外网已自动熔断：\(reason)"]))
                    return
                }
            }
        }
    }

    /// Auto-rechecks after a transient proxy/network outage on a 15s → 30s → 60s backoff.
    /// Re-opens ONLY if the observed IP returns to the exact `pinnedIP` and is non-CN.
    private func scheduleTransientRetry(for id: UUID, reason: String, step: Int) {
        stopGateWatchdog(for: id)
        let delays: [TimeInterval] = [15, 30, 60]
        let delay = delays[min(step, delays.count - 1)]
        let nextAt = Date().addingTimeInterval(delay)
        gateStatuses[id] = .tripped(reason: reason, observedIP: nil, nextRetryAt: nextAt, policyViolation: false)
        gateWatchdogs[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard (self.runtime.status(for: id).isRunning || self.runtime.hasSharedRelay(for: id)),
                  self.runtime.hasRelayControl(for: id) else {
                self.clearGateState(for: id)
                return
            }
            if case .paused = self.gateStatuses[id] { return }
            let outcome = await self.evaluateAndApplyGate(for: id, allowInitialBind: false,
                                                          startAutoRetryOnTransient: true, retryStep: step + 1)
            if case .opened = outcome {
                self.startGateWatchdog(for: id)
            }
        }
    }

    private func stopGateWatchdog(for id: UUID) {
        gateWatchdogs[id]?.cancel()
        gateWatchdogs[id] = nil
    }
}
