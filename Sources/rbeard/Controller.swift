import Foundation
import RBearCore

/// The state machine. All state is mutated on `q` (serial) and `q` is never
/// blocked for long: measurements run on `work` and are applied back on `q`,
/// so app commands (e.g. "turn off") are handled immediately.
/// `snapshot()` is lock-protected so status requests never wait at all.
final class Controller {
    let q = DispatchQueue(label: "rbear.ctl")
    private let work = DispatchQueue(label: "rbear.work", attributes: .concurrent)
    private let lock = NSLock()
    private var published = DaemonStatus()

    private var st = DaemonStatus()
    private var settings = Settings()
    private var activeID: String?          // server in use while on (persisted)
    /// The server the tunnel uses: the active one while on, else the default.
    private var active: ServerProfile? { (st.desiredOn ? settings.server(activeID) : nil) ?? settings.defaultServer }
    private var serverLabel: String { active?.displayName ?? "сервер" }
    private var history: History!
    private let mihomo = Mihomo()
    private var timer: DispatchSourceTimer?

    private let tickSeconds = 5.0
    private let graceSeconds = 30.0       // startup grace, and the watchdog threshold
    private let failsBeforeDown = 3       // consecutive failed probes before "not connected"

    private var tickCount = 0
    private var tickInFlight = false
    private var lastWall = Date()
    private var lastMono = DispatchTime.now().uptimeNanoseconds   // stops during sleep
    private var graceUntil = Date.distantPast
    private var deadSince: Date?
    private var failStreak = 0
    private var wasConnected = false      // this session reached "connected" at least once
    private var disruption: (start: Date, reason: String)?
    private var configError: String?      // tunnel can't start; shown as the error
    private var killSwitchError: String?
    private var lastTotals: (t: Date, up: Int64, down: Int64)?
    private var sessionBase: (up: Int64, down: Int64) = (0, 0)   // totals of earlier mihomo runs this session
    private var lastIPCheck = Date.distantPast
    private var generation = 0            // bumps on on/off so late async results are dropped

    // MARK: lifecycle

    /// Loads state synchronously (fast) so the socket can open right away; the
    /// slow part (bringing the tunnel up) runs afterwards on `q`.
    func boot() {
        q.sync {
            Store.ensureStateDir()
            history = History()
            settings = Store.loadSettings()
            activeID = Store.activeServerID
            st.desiredOn = Store.desiredOn
            syncSettingsState()
            setPhase(Store.desiredOn ? .connecting : (st.setupDone ? .off : .notSetUp),
                     Store.desiredOn ? "Запуск службы VPN…" : nil)
            publish()
        }
        q.async { [self] in
            Log.info("rbeard \(RB.version) starting; VPN wanted \(Store.desiredOn ? "on" : "off")")
            st.desiredOn = false
            if Store.desiredOn {
                _ = turnOn(userInitiated: false, serverID: activeID)
            } else {
                cleanupIfLeftOn()
                setPhase(st.setupDone ? .off : .notSetUp)
            }
            refreshLocalState()
            publish()
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + tickSeconds, repeating: tickSeconds)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// SIGTERM: stop mihomo but leave the kill switch (fail closed while the
    /// VPN is wanted on; rbear-off cleans up when the service is removed).
    func shutdown() {
        q.sync { mihomo.stop(); Log.info("rbeard stopping") }
    }

    func snapshot() -> DaemonStatus { lock.lock(); defer { lock.unlock() }; return published }

    private func publish() { lock.lock(); published = st; lock.unlock() }

    private func setPhase(_ p: Phase, _ msg: String? = nil) {
        if st.phase != p {
            st.phaseSince = Date()
            Log.info("Phase: \(st.phase.rawValue) -> \(p.rawValue)\(msg.map { " (\($0))" } ?? "")")
        }
        st.phase = p
        st.message = msg
    }

    // MARK: on / off

    /// userInitiated: the app asked → refuse cleanly (internet untouched) if the
    /// tunnel can't be built. Boot with desired=on → fail closed instead.
    private func turnOn(userInitiated: Bool, serverID: String?) -> String? {
        let target = settings.server(serverID) ?? settings.defaultServer
        if let e = settings.validationError() { cleanupIfLeftOn(); setPhase(.notSetUp, e); return e }
        guard let target else {
            cleanupIfLeftOn()
            let m = "Добавьте сервер в настройках"
            setPhase(.notSetUp, m)
            return m
        }
        guard Store.setupDone(target) else {
            cleanupIfLeftOn()
            let m = "Сервер «\(target.displayName)» не настроен — откройте Настройки"
            setPhase(.notSetUp, m)
            return m
        }
        configError = mihomo.writeConfig(settings, server: target)
        if userInitiated, let e = configError { return e }

        generation += 1
        activeID = target.id
        Store.activeServerID = target.id
        Store.desiredOn = true
        st.desiredOn = true
        syncSettingsState()
        Log.info("Turning on via \(target.displayName) (\(target.endpoint))")
        wasConnected = false
        failStreak = 0
        disruption = nil
        sessionBase = (0, 0)
        st.sessionUpload = 0; st.sessionDownload = 0
        killSwitchError = KillSwitch.enable(settings)
        if let e = killSwitchError { Log.info("ERROR kill switch: \(e)") }
        DNS.redirect()
        graceUntil = Date().addingTimeInterval(graceSeconds)
        if let e = configError {
            setPhase(.error, e)
        } else {
            startMihomo()
        }
        return nil
    }

    private func startMihomo() {
        if let t = lastTotals { sessionBase.up += t.up; sessionBase.down += t.down }
        lastTotals = nil
        st.uploadBytesPerSec = 0; st.downloadBytesPerSec = 0
        deadSince = nil
        failStreak = 0
        if let e = mihomo.start() { configError = e; setPhase(.error, e); return }
        if st.phase != .error || Date() < graceUntil { setPhase(.connecting, "Подключение к \(serverLabel)…") }
    }

    private func turnOff() {
        generation += 1
        Store.desiredOn = false
        st.desiredOn = false
        mihomo.stop()
        Mihomo.killStrays()
        KillSwitch.disable()
        if KillSwitch.anchorLoaded() { usleep(300_000); KillSwitch.disable() }
        DNS.restore()
        history.endOutage()
        configError = nil; killSwitchError = nil; disruption = nil
        st.connectedSince = nil
        st.proxies = []; st.callsVia = nil; st.openConnections = 0
        st.uploadBytesPerSec = 0; st.downloadBytesPerSec = 0
        st.sessionUpload = 0; st.sessionDownload = 0
        st.tunnelLatencyMs = nil; st.serverPingMs = nil
        st.publicIP = nil
        lastTotals = nil
        syncSettingsState()
        setPhase(st.setupDone ? .off : .notSetUp)
        Log.info("VPN off, direct internet restored")
    }

    /// Desired off but something of ours is still applied (crash mid-way, old version).
    private func cleanupIfLeftOn() {
        guard KillSwitch.anchorLoaded() || DNS.anyRedirected() else { return }
        Log.info("Leftover kill switch/DNS found while off — cleaning up")
        Mihomo.killStrays()
        KillSwitch.disable()
        DNS.restore()
    }

    /// Mirrors settings / setup state into the published status.
    private func syncSettingsState() {
        st.settings = settings
        st.setUpServerIDs = settings.servers.filter { Store.setupDone($0) }.map(\.id)
        st.activeServerID = active?.id
        st.setupDone = active.map { Store.setupDone($0) } ?? false
    }

    private func refreshLocalState() {
        st.pfEnabled = KillSwitch.pfEnabled()
        st.killSwitch = st.desiredOn && KillSwitch.active()
        st.dnsServices = DNS.snapshot()
    }

    // MARK: tick (on q, fast)

    private func tick() {
        tickCount += 1
        let now = Date()
        let mono = DispatchTime.now().uptimeNanoseconds
        let slept = now.timeIntervalSince(lastWall) - Double(mono &- lastMono) / 1e9
        lastWall = now; lastMono = mono

        guard st.desiredOn else {
            if tickCount % 6 == 0 { cleanupIfLeftOn(); refreshLocalState() }
            if tickCount % 2 == 0 { recordSample() }
            publish()
            return
        }

        if slept > 20 {
            Log.info("Woke from sleep (\(Int(slept)) s asleep) — reconnecting")
            if wasConnected { disruption = (now, "Сон / пробуждение") }
            st.connectedSince = nil
            graceUntil = now.addingTimeInterval(graceSeconds)
            mihomo.stop()
            configError = active.map { mihomo.writeConfig(settings, server: $0) } ?? "Сервер не найден"
            if configError == nil { startMihomo() }
        } else if !mihomo.running {
            if wasConnected, disruption == nil { disruption = (now, "mihomo завершился") }
            let prev = configError
            configError = active.map { mihomo.writeConfig(settings, server: $0) } ?? "Сервер не найден"
            if let e = configError {
                if e != prev { Log.info("ERROR: cannot start tunnel: \(e)") }
            } else {
                Log.info("mihomo is not running — restarting")
                startMihomo()
            }
        }

        // The kill switch must hold whatever else happens.
        if KillSwitch.active() {
            killSwitchError = nil
            st.killSwitch = true
        } else {
            let prev = killSwitchError
            Log.info("Kill switch missing — re-applying")
            killSwitchError = KillSwitch.enable(settings)   // nil = verified active
            if let e = killSwitchError, e != prev { Log.info("ERROR kill switch: \(e)") }
            st.killSwitch = killSwitchError == nil
        }
        st.pfEnabled = KillSwitch.pfEnabled()
        if tickCount % 3 == 0 { DNS.redirect() }
        if tickCount % 6 == 0 { st.dnsServices = DNS.snapshot() }
        if tickCount % 2 == 0 { recordSample() }

        if let e = configError { setPhase(.error, e) }
        publish()

        guard configError == nil, !tickInFlight else { return }
        tickInFlight = true
        let gen = generation
        let server = active?.ip ?? ""
        let doPing = tickCount % 2 == 0
        work.async { [weak self] in
            var latency: Int?, ping: Double?
            var pool = Mihomo.PoolState()
            var conns: (Int, Int64, Int64, [ConnectionInfo])?
            var connsAt = Date()
            let g = DispatchGroup()
            DispatchQueue.global().async(group: g) { latency = Probes.tunnelLatency() }
            if doPing { DispatchQueue.global().async(group: g) { ping = Probes.ping(server) } }
            DispatchQueue.global().async(group: g) {
                pool = Mihomo.pool()
                conns = Mihomo.connections()
                connsAt = Date()
            }
            let finished = g.wait(timeout: .now() + 9) == .success
            self?.q.async {
                guard let self else { return }
                self.tickInFlight = false
                guard finished, gen == self.generation, self.st.desiredOn else { return }
                self.apply(latency: latency, ping: doPing ? ping : self.st.serverPingMs, pool: pool, conns: conns, at: connsAt)
            }
        }
    }

    // MARK: measurements → state (on q)

    private func apply(latency: Int?, ping: Double?, pool: Mihomo.PoolState,
                       conns: (Int, Int64, Int64, [ConnectionInfo])?, at: Date) {
        let now = Date()
        st.proxies = pool.proxies
        st.callsVia = pool.callsVia
        st.tunnelLatencyMs = latency
        st.serverPingMs = ping

        if let (n, up, down, _) = conns {
            st.openConnections = n
            if let last = lastTotals, up >= last.up, down >= last.down {
                let dt = max(0.5, at.timeIntervalSince(last.t))
                st.uploadBytesPerSec = Double(up - last.up) / dt
                st.downloadBytesPerSec = Double(down - last.down) / dt
            }
            lastTotals = (at, up, down)
            st.sessionUpload = sessionBase.up + up
            st.sessionDownload = sessionBase.down + down
        } else {
            st.uploadBytesPerSec = 0; st.downloadBytesPerSec = 0
        }

        let bulk = pool.proxies.filter { $0.group == .bulk }
        let rt = pool.proxies.filter { $0.group == .realtime }
        let healthy = bulk.filter { $0.state == .up }.count
        let probeOK = healthy > 0 && latency != nil
        failStreak = probeOK ? 0 : failStreak + 1
        let wasUp = st.phase == .connected || st.phase == .degraded
        let up = probeOK || (healthy > 0 && wasUp && failStreak < failsBeforeDown)

        if !st.killSwitch {
            // Never claim to be connected while traffic could bypass the tunnel.
            setPhase(.error, "Kill switch не активен\(killSwitchError.map { ": \($0)" } ?? "") — трафик может идти мимо туннеля")
        } else if up {
            let degraded = healthy < bulk.count || rt.contains { $0.state == .down } || !probeOK
            setPhase(degraded ? .degraded : .connected,
                     degraded ? "Часть SSH-соединений недоступна (\(healthy) из \(bulk.count))" : nil)
            if st.connectedSince == nil { st.connectedSince = now }
            wasConnected = true
            deadSince = nil
            disruption = nil
            history.endOutage()
            refreshPublicIP(now)
        } else {
            if deadSince == nil { deadSince = now }
            if now < graceUntil {
                setPhase(.connecting, "Подключение к \(serverLabel)…")
            } else {
                st.connectedSince = nil
                let reason: String
                if !pool.apiReachable && mihomo.running {
                    reason = "mihomo не отвечает"
                } else {
                    reason = healthy == 0 ? "Нет связи с сервером" : "Туннель не пропускает трафик"
                }
                setPhase(.error, "\(reason) (\(serverLabel)). Интернет заблокирован kill switch — выключите VPN, чтобы вернуть прямой интернет.")
                if wasConnected {
                    history.beginOutage(disruption?.reason ?? reason, start: disruption?.start ?? deadSince ?? now)
                }
            }
            // Watchdog: whole pool dead for a while → restart mihomo (not during a speed test).
            if let d = deadSince, now.timeIntervalSince(d) >= graceSeconds, now >= graceUntil, !st.speedTestRunning {
                Log.info("Watchdog: tunnel down for \(Int(now.timeIntervalSince(d))) s — restarting mihomo")
                mihomo.stop()
                startMihomo()
            }
        }
        publish()
    }

    private func refreshPublicIP(_ now: Date) {
        guard now.timeIntervalSince(lastIPCheck) > 60 else { return }
        lastIPCheck = now
        let gen = generation
        work.async { [weak self] in
            let ip = Probes.publicIP()
            self?.q.async {
                guard let self, gen == self.generation, self.st.desiredOn else { return }
                self.st.publicIP = ip
                self.publish()
            }
        }
    }

    private func recordSample() {
        history.add(Sample(t: Date(), phase: st.phase, tunnelMs: st.tunnelLatencyMs, pingMs: st.serverPingMs,
                           up: st.uploadBytesPerSec, down: st.downloadBytesPerSec,
                           healthy: st.proxies.filter { $0.group == .bulk && $0.state == .up }.count))
    }

    // MARK: commands (called from socket threads)

    private func statusReply() -> Reply { var r = Reply(); r.status = st; return r }

    func handle(_ req: Request) -> Reply {
        switch req.cmd {
        case .status:
            var r = Reply(); r.status = snapshot(); return r

        case .connect:
            return q.sync {
                let switching = st.desiredOn && req.serverID != nil && req.serverID != activeID
                if !st.desiredOn || switching || st.phase == .error || st.phase == .notSetUp {
                    if switching { Log.info("Switching server") }
                    if let e = turnOn(userInitiated: true, serverID: req.serverID ?? activeID) {
                        refreshLocalState(); publish(); return .fail(e)
                    }
                }
                refreshLocalState(); publish()
                return statusReply()
            }

        case .disconnect:
            return q.sync {
                turnOff(); refreshLocalState(); publish()
                return statusReply()
            }

        case .history:
            return q.sync {
                var r = Reply(); r.history = history.reply(range: max(60, req.rangeSeconds ?? 3600)); return r
            }

        case .connections:
            var r = Reply()
            r.connections = Array((Mihomo.connections()?.3 ?? [])
                .sorted { $0.upload + $0.download > $1.upload + $1.download }.prefix(300))
            return r

        case .logs:
            var r = Reply(); r.logs = Log.tail(req.lines ?? 300); return r

        case .speedTest:
            return q.sync {
                if !st.speedTestRunning {
                    st.speedTestRunning = true; publish()
                    work.async { [weak self] in
                        let res = Probes.speedTest()
                        Log.info("Speed test: ↓\(res.downloadMbps.map { String(format: "%.1f", $0) } ?? "-") ↑\(res.uploadMbps.map { String(format: "%.1f", $0) } ?? "-") Mbit/s")
                        self?.q.async { self?.st.lastSpeedTest = res; self?.st.speedTestRunning = false; self?.publish() }
                    }
                }
                return statusReply()
            }

        case .leakCheck:
            return q.sync {
                guard st.phase == .connected || st.phase == .degraded else {
                    return .fail("Проверка утечек доступна, только когда VPN подключён")
                }
                if !st.leakCheckRunning {
                    st.leakCheckRunning = true; publish()
                    let expected = active?.ip ?? ""
                    work.async { [weak self] in
                        let res = Probes.leakCheck(expected: expected)
                        self?.q.async { self?.st.lastLeakCheck = res; self?.st.leakCheckRunning = false; self?.publish() }
                    }
                }
                return statusReply()
            }

        case .saveSettings:
            guard var s = req.settings else { return .fail("Не переданы настройки") }
            if let e = s.validationError() { return .fail(e) }
            return q.sync {
                if st.desiredOn, let cur = settings.server(activeID) {
                    guard let still = s.server(cur.id) else {
                        return .fail("Нельзя удалить сервер, через который сейчас работает VPN — сначала выключите VPN")
                    }
                    if still.endpoint != cur.endpoint {
                        return .fail("Нельзя менять адрес сервера, через который сейчас работает VPN — сначала выключите VPN")
                    }
                }
                if s.defaultServerID == nil || s.server(s.defaultServerID) == nil { s.defaultServerID = s.servers.first?.id }
                let tunnelChanged = s.poolSize != settings.poolSize || s.realtimePoolSize != settings.realtimePoolSize
                    || s.allowLAN != settings.allowLAN
                settings = s
                Store.saveSettings(s)
                Store.pruneServerDirs(keeping: s)
                syncSettingsState()
                Log.info("Settings saved: \(s.servers.count) server(s), default \(s.defaultServer?.displayName ?? "-"), pool \(s.poolSize)+\(s.realtimePoolSize), LAN \(s.allowLAN)")
                if st.desiredOn {
                    killSwitchError = KillSwitch.enable(settings)   // server list may have changed
                    if tunnelChanged { applyWhileOn() }
                } else {
                    setPhase(st.setupDone ? .off : .notSetUp)
                }
                publish()
                return statusReply()
            }

        case .prepareSetup:
            guard let sv = req.server else { return .fail("Не передан сервер") }
            if let e = sv.validationError() { return .fail(e) }
            return q.sync {
                Store.ensureStateDir()
                if !fileExists(RB.tunnelKey) {
                    let r = sh("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "rbear-tunnel", "-f", RB.tunnelKey])
                    if !r.ok { return .fail("Не удалось создать ключ туннеля: \(r.err.trimmed)") }
                }
                guard let pub = readFile(RB.tunnelKey + ".pub")?.trimmed, !pub.isEmpty else {
                    return .fail("Не удалось прочитать ключ туннеля")
                }
                var r = Reply(); r.publicKey = pub; return r
            }

        case .completeSetup:
            guard let sv = req.server, let keys = req.hostKeys else { return .fail("Не переданы сервер или его ключи") }
            if let e = sv.validationError() { return .fail(e) }
            let clean = Settings.normalizeHostKeys(keys)
            guard !clean.isEmpty else { return .fail("Не получены ключи сервера") }
            let blocked: Reply? = q.sync {
                if st.desiredOn, let cur = settings.server(activeID), cur.id == sv.id, cur.endpoint != sv.endpoint {
                    return .fail("Нельзя менять адрес сервера, через который сейчас работает VPN — сначала выключите VPN")
                }
                if settings.server(sv.id) == nil && settings.servers.count >= 20 { return .fail("Слишком много серверов") }
                return nil
            }
            if let blocked { return blocked }
            // Verify with temporary files on this thread: the server's working
            // keys stay untouched unless it really works, and q stays free.
            // (While the VPN is on, this check itself goes through the tunnel.)
            Store.ensureServerDir(sv.id)
            let tmpKnown = Store.knownHostsFile(sv.id) + ".new"
            guard writeFile(tmpKnown, clean.map { "\(sv.hostSpec) \($0)" }.joined(separator: "\n") + "\n") else {
                return .fail("Не удалось записать ключи сервера")
            }
            if let e = Probes.verifyForwarding(sv, knownHosts: tmpKnown) {
                try? FileManager.default.removeItem(atPath: tmpKnown)
                return .fail("Проверка проброса не прошла: \(e)")
            }
            return q.sync {
                guard writeFile(Store.hostKeysFile(sv.id), clean.joined(separator: "\n") + "\n"),
                      rename(tmpKnown, Store.knownHostsFile(sv.id)) == 0,
                      writeFile(Store.setupMarker(sv.id), sv.endpoint + "\n") else {
                    return .fail("Не удалось сохранить ключи сервера")
                }
                if let i = settings.servers.firstIndex(where: { $0.id == sv.id }) {
                    settings.servers[i] = sv
                } else {
                    settings.servers.append(sv)
                }
                if settings.server(settings.defaultServerID) == nil { settings.defaultServerID = sv.id }
                Store.saveSettings(settings)
                syncSettingsState()
                Log.info("Setup complete for \(sv.displayName) (\(sv.endpoint))")
                if st.desiredOn {
                    killSwitchError = KillSwitch.enable(settings)
                    if sv.id == activeID { applyWhileOn() }
                } else {
                    setPhase(st.setupDone ? .off : .notSetUp)
                }
                publish()
                return statusReply()
            }
        }
    }

    /// New settings for the same server while on: reload rules and restart mihomo.
    private func applyWhileOn() {
        killSwitchError = KillSwitch.enable(settings)
        configError = active.map { mihomo.writeConfig(settings, server: $0) } ?? "Сервер не найден"
        if let e = configError { setPhase(.error, e); return }
        wasConnected = false
        graceUntil = Date().addingTimeInterval(graceSeconds)
        mihomo.stop()
        startMihomo()
    }
}
