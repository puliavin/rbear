import Foundation
import RBearCore

/// The state machine. All state is mutated on `q` (serial); slow measurements
/// run on `work` and are applied back on `q`. `snapshot()` is lock-protected
/// so status requests never wait for `q`. All interval logic uses monotonic
/// clocks (Clock.awake), so wall-clock jumps can't fake a sleep, stall the
/// watchdog or stretch a grace period.
final class Controller {
    let q = DispatchQueue(label: "rbear.ctl")
    private let work = DispatchQueue(label: "rbear.work", attributes: .concurrent)
    private let lock = NSLock()
    private var published = DaemonStatus()

    private var st = DaemonStatus()
    private var settings = Settings()
    private var activeID: String?          // server in use while on (persisted)
    private var history: History!
    private let mihomo = Mihomo()
    private var timer: DispatchSourceTimer?

    /// The server the tunnel uses: the active one while on, else the default.
    private var active: ServerProfile? { (st.desiredOn ? settings.server(activeID) : nil) ?? settings.defaultServer }
    private var serverLabel: String { active?.displayName ?? "the server" }

    /// What the kill switch enforces: while locked, not even the local network is allowed.
    private var enforced: Settings { Controller.enforced(settings, locked: st.locked) }
    static func enforced(_ s: Settings, locked: Bool) -> Settings {
        var s = s
        if locked { s.allowLAN = false }
        return s
    }

    /// Applies the kill switch and publishes whether it holds.
    private func enforce(force: Bool = false) {
        killSwitchError = KillSwitch.ensure(enforced, wifiLogin: wifiLogin != nil, force: force)
        st.killSwitch = killSwitchError == nil
    }

    private var connectingText: String {
        st.loggedInToWiFi ? "Wi-Fi login done. Connecting to \(serverLabel) — up to a minute on slow Wi-Fi…" : "Connecting to \(serverLabel)…"
    }

    private func noteNetwork() {
        let a = Probes.networkAddress()
        lastNetUp = a != nil
        if let a { lastAddress = a }
    }

    private var blockedHint: String {
        "The kill switch is blocking the internet — \(st.locked ? "open the lock and " : "")turn the VPN off to get direct internet back."
    }

    private let tickSeconds = 5.0
    private let graceSeconds = 45.0       // startup grace (two slow connection attempts)
    private let failsBeforeDown = 3       // consecutive failed probes before "not connected"

    private var tickCount = 0
    private var probing: Int?             // generation of the probe round in flight (an older one never holds up a new one)
    private var lastAwake = Clock.awake()
    private var lastTotal = Clock.total()
    private var lastWall = Date()
    private var graceUntil = 0.0          // Clock.awake()
    private var deadSince: Double?        // Clock.awake() when the tunnel stopped working
    private var deadSinceWall: Date?
    private var failStreak = 0
    /// When each SSH connection was first seen down (one slow health check
    /// must not flip the status: only ≥ proxyDownGrace seconds count).
    private var proxyDownSince: [String: Double] = [:]
    private let proxyDownGrace = 30.0
    private var wasConnected = false      // this session reached "connected" at least once
    private var disruption: (start: Date, reason: String)?
    private var configError: String?      // tunnel can't start; shown as the error
    private var killSwitchError: String?
    private var restartDelay = 30.0       // watchdog / crash backoff: 30 s → 5 min
    private var nextRestartAt = 0.0       // Clock.awake()
    private var lastTotals: (t: Double, up: Int64, down: Int64)?
    private var sessionBase: (up: Int64, down: Int64) = (0, 0)   // totals of earlier mihomo runs this session
    private var nextIPCheck = 0.0         // Clock.awake()
    private var lastNetUp = true          // network seen on the previous tick
    private var lastAddress: String?      // our address on the last network seen
    /// Woke without a network: restart mihomo when it's back, or at this time
    /// (Clock.awake()) at the latest. Starting mihomo with no default interface
    /// leaves its TUN without one ("default interface lost by monitor").
    private var waitNetUntil: Double?
    private let wakeNetWait = 60.0
    private var wifiLogin: WiFiLogin?     // the Wi-Fi login window is open (the tunnel is stopped meanwhile)
    private var generation = 0            // bumps whenever results of older probes must be dropped
    private var settingUp = Set<String>() // server ids in completeSetup right now (never pruned)

    /// Makes the place apps see fit the server while locked. Used only on `placeQ`.
    private let place = PlaceGuard()
    private let placeQ = DispatchQueue(label: "rbear.place")
    private var placeOn = false           // this lock also looks after the place
    private var placing = false           // a round is running
    private var locking = false           // the user's settings are being saved for a new lock
    private var placeCountry: (server: String?, country: String?) = (nil, nil)
    private var nextCountryCheck = 0.0    // Clock.awake()

    // MARK: lifecycle

    /// Loads state and — if the VPN should be on — puts the kill switch up
    /// before anything else; the slow part (the tunnel) follows on `q`.
    func boot() {
        q.sync {
            Store.ensureStateDir()
            settings = Store.loadSettings()
            activeID = Store.activeServerID
            st.desiredOn = Store.desiredOn
            st.locked = st.desiredOn && Store.locked
            // A lock closed by an older version has no backup: it goes on without this part.
            placeOn = st.locked && place.hasBackup
            if placeOn { st.place = PlaceStatus() }
            if !st.locked { restorePlace() }                       // left over from a crash
            if !st.desiredOn { _ = Store.setLocked(false) }        // stale: never lock a later session by itself
            if st.desiredOn {
                enforce(force: true)
            }
            history = History()
            syncSettingsState()
            setPhase(st.desiredOn ? .connecting : (st.setupDone ? .off : .notSetUp),
                     st.desiredOn ? "Starting the VPN service…" : nil)
            publish()
        }
        q.async { [self] in
            Log.info("rbeard \(RB.version) starting; VPN wanted \(st.desiredOn ? "on" : "off")\(st.locked ? ", locked on" : "")")
            if st.desiredOn {
                _ = turnOn(userInitiated: false, serverID: activeID)
            } else {
                cleanupIfLeftOn()
            }
            WiFiLogin.cleanUp()
            refreshLocalState()
            publish()
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + tickSeconds, repeating: tickSeconds, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// SIGTERM: stop mihomo but leave the kill switch (fail closed while the
    /// VPN is wanted on; rbear-off cleans up when the service is removed).
    func shutdown() {
        q.sync { wifiLogin?.stop(); mihomo.stop(); Log.info("rbeard stopping") }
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

    /// Mirrors settings / setup state into the published status.
    private func syncSettingsState() {
        st.settings = settings
        st.setUpServerIDs = settings.servers.filter { Store.setupDone($0) }.map(\.id)
        st.activeServerID = active?.id
        st.setupDone = active.map { Store.setupDone($0) } ?? false
    }

    private func refreshLocalState() {
        let ks = KillSwitch.state()
        st.pfEnabled = ks.pfEnabled
        st.killSwitch = st.desiredOn && ks.active
        st.dnsServices = DNS.snapshot()
    }

    // MARK: on / off

    /// userInitiated: the app asked → refuse cleanly (nothing changes) if the
    /// tunnel can't be built. At boot with the VPN wanted on → stay fail-closed
    /// (kill switch up, phase .error) instead of silently going direct.
    private func turnOn(userInitiated: Bool, serverID: String?) -> String? {
        let target = settings.server(serverID) ?? settings.defaultServer
        var problem: String?
        if let e = settings.validationError() { problem = e }
        else if target == nil { problem = "Add a server first" }
        else if let t = target, !Store.setupDone(t) { problem = "Server “\(t.displayName)” is not set up yet" }
        if let problem {
            if !userInitiated {
                setPhase(.error, "\(problem). \(blockedHint)")
            }
            return problem
        }
        let server = target!
        let cfg = mihomo.writeConfig(settings, server: server)
        if userInitiated, let e = cfg { return e }

        generation += 1
        endWiFiLogin()
        activeID = server.id
        Store.activeServerID = server.id
        Store.desiredOn = true
        st.desiredOn = true
        wasConnected = false
        failStreak = 0; proxyDownSince = [:]
        disruption = nil
        sessionBase = (0, 0)
        lastTotals = nil
        st.sessionUpload = 0; st.sessionDownload = 0
        st.publicIP = nil; nextIPCheck = 0
        st.connectedSince = nil
        st.proxies = []; st.callsVia = nil; st.tunnelLatencyMs = nil
        restartDelay = 30; nextRestartAt = 0
        waitNetUntil = nil; st.loggedInToWiFi = false
        noteNetwork()
        syncSettingsState()
        Log.info("Turning on via \(server.displayName) (\(server.endpoint))")

        enforce(force: true)
        if let e = killSwitchError { Log.info("ERROR kill switch: \(e)") }
        graceUntil = Clock.awake() + graceSeconds
        configError = cfg
        if let e = cfg { setPhase(.error, e) } else { startMihomo() }
        DNS.redirect()                     // after mihomo is up, so DNS never points at nothing
        return nil
    }

    private func startMihomo() {
        generation += 1                    // drop results from the previous instance
        if let t = lastTotals { sessionBase.up += t.up; sessionBase.down += t.down }
        lastTotals = nil
        st.uploadBytesPerSec = 0; st.downloadBytesPerSec = 0
        deadSince = nil; deadSinceWall = nil
        failStreak = 0; proxyDownSince = [:]
        if let e = mihomo.start() { configError = e; setPhase(.error, e); return }
        if st.phase != .error || Clock.awake() < graceUntil { setPhase(.connecting, connectingText) }
    }

    /// Something changed for the better: full startup grace, no backoff.
    private func freshStart() {
        graceUntil = Clock.awake() + graceSeconds
        restartDelay = 30; nextRestartAt = 0
    }

    /// Restart with exponential backoff (30 s → 5 min); returns false if it's too early.
    private func restartWithBackoff(_ why: String) -> Bool {
        let now = Clock.awake()
        guard now >= nextRestartAt else { return false }
        Log.info("\(why) — restarting mihomo (next retry in \(Int(restartDelay)) s at the earliest)")
        nextRestartAt = now + restartDelay
        restartDelay = min(300, restartDelay * 2)
        mihomo.stop()
        configError = active.map { mihomo.writeConfig(settings, server: $0) } ?? "Server not found"
        if configError == nil { startMihomo() }
        return true
    }

    private func turnOff() {
        generation += 1
        endWiFiLogin()
        Store.desiredOn = false
        st.desiredOn = false
        // Order keeps the internet working throughout: open pf, give DNS back,
        // then take the tunnel (and its routes) down.
        KillSwitch.disable()
        if KillSwitch.anchorLoaded() { usleep(300_000); KillSwitch.disable() }
        DNS.restore()
        mihomo.stop()
        Mihomo.killStrays()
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

    /// Why the VPN can't be locked on right now (nil = it can). Only a working
    /// tunnel may be locked, so nobody locks themselves out with a broken server.
    static func lockProblem(desiredOn: Bool, phase: Phase) -> String? {
        desiredOn && (phase == .connected || phase == .degraded) ? nil : "Connect the VPN first, then lock it"
    }

    // MARK: place (Wi-Fi, time zone, Location Services, saved country)

    private func startPlace() {
        placeOn = true
        nextCountryCheck = 0
        st.place = PlaceStatus()
        st.placeRestoring = false
        st.placeNotRestored = nil
        runPlace()
    }

    private func stopPlace() {
        placeOn = false
        st.place = nil
        st.placeRestoring = true
        restorePlace()
    }

    /// Up to 4 tries, 10 s apart, unless the lock is closed again meanwhile.
    /// The user hears about it only after the last one: Wi-Fi needs a moment to start.
    private func restorePlace(attempt: Int = 1) {
        placeQ.async { [weak self, place] in            // after a round that is still running
            let left = place.restore()                  // nothing to do without a backup
            if !left.isEmpty, attempt >= 4 { place.forget() }
            self?.q.async {
                guard let self, !self.st.locked else { return }
                self.st.placeNotRestored = left.isEmpty || attempt < 4 ? nil : left.joined(separator: ", ")
                self.st.placeRestoring = !left.isEmpty && attempt < 4
                self.publish()
                if self.st.placeRestoring {
                    self.q.asyncAfter(deadline: .now() + 10) {
                        // Not while a new lock saves its backup: this would use it up.
                        if !self.st.locked, !self.locking { self.restorePlace(attempt: attempt + 1) }
                    }
                }
            }
        }
    }

    private func runPlace() {
        guard st.locked, placeOn, !placing else { return }
        placing = true
        let server = activeID, now = Clock.awake()
        let known = placeCountry.server == server ? placeCountry.country : nil
        // Asked before Wi-Fi goes off, while the tunnel still works.
        let ask = (st.phase == .connected || st.phase == .degraded) && (known == nil || now >= nextCountryCheck)
        placeQ.async { [weak self, place] in
            let asked = ask ? Probes.ipCountry() : nil
            let country = asked ?? known
            let result = place.apply(country: country)
            let cutWiFi = place.cutWiFi
            self?.q.async {
                guard let self else { return }
                self.placing = false
                guard self.st.locked, self.placeOn, self.activeID == server else { return }
                self.placeCountry = (server, country)
                if asked != nil { self.nextCountryCheck = Clock.awake() + 600 }
                if self.st.place != result { self.st.place = result; self.publish() }
                if cutWiFi { self.leaveWiFi() }
            }
        }
    }

    /// The lock cut Wi-Fi. With a cable as the main network our address hasn't changed, so
    /// tick() sees nothing, but the SSH connections may still have used Wi-Fi: reconnect now.
    private func leaveWiFi() {
        guard wifiLogin == nil, waitNetUntil == nil, mihomo.running, configError == nil, Links.wiredInterface() != nil else { return }
        if wasConnected, disruption == nil { disruption = (Date(), "The lock turned Wi-Fi off") }
        noteNetwork()
        freshStart()
        _ = restartWithBackoff("The lock turned Wi-Fi off")
        publish()
    }

    /// VPN wanted off but something of ours is still applied (crash mid-way, old version).
    private func cleanupIfLeftOn() {
        guard KillSwitch.anchorLoaded() || DNS.anyRedirected() else { return }
        Log.info("Leftover kill switch/DNS found while off — cleaning up")
        KillSwitch.disable()
        DNS.restore()
        Mihomo.killStrays()
    }

    // MARK: tick (on q, fast)

    private func tick() {
        tickCount += 1
        let awake = Clock.awake(), total = Clock.total(), wall = Date()
        let slept = (total - lastTotal) - (awake - lastAwake)      // time spent asleep
        let wallBeforeSleep = lastWall
        lastAwake = awake; lastTotal = total; lastWall = wall

        guard st.desiredOn else {
            if tickCount % 12 == 0 { cleanupIfLeftOn(); refreshLocalState() }
            if tickCount % 2 == 0 { recordSample() }
            publish()
            return
        }

        if let login = wifiLogin {
            if slept <= 20 { tickWiFiLogin(login, awake); return }
            endWiFiLogin()
        }

        let hadNet = lastNetUp, oldAddress = lastAddress
        noteNetwork()
        let netUp = lastNetUp
        let netCameBack = netUp && !hadNet
        // Another Wi-Fi: our old address is gone and every SSH connection with it.
        let netChanged = netUp && oldAddress != nil && lastAddress != oldAddress && !Probes.ownsAddress(oldAddress!)

        if slept > 20 {
            Log.info("Woke from sleep (\(Int(slept)) s asleep) — reconnecting")
            history.endOutage(at: wallBeforeSleep)                 // don't stretch outages over the night
            if wasConnected { disruption = (wall, "Sleep / wake") }
            st.connectedSince = nil
            freshStart()
            if netUp {
                waitNetUntil = nil
                _ = restartWithBackoff("Wake")
            } else {
                Log.info("Wake — waiting for the network before reconnecting")
                waitNetUntil = awake + wakeNetWait
                setPhase(.connecting, "Waiting for the network…")
            }
        } else if let until = waitNetUntil, netUp || awake >= until {
            waitNetUntil = nil
            freshStart()
            _ = restartWithBackoff(netUp ? "Network is up after wake" : "Still no network \(Int(wakeNetWait)) s after wake")
        } else if waitNetUntil == nil, mihomo.running, configError == nil,
                  netChanged || (netCameBack && st.phase != .connected && st.phase != .degraded) {
            // Reconnect now instead of waiting for the checks to fail and the watchdog's backoff.
            if wasConnected, disruption == nil { disruption = (wall, "Network changed") }
            freshStart()
            _ = restartWithBackoff(netChanged ? "The network changed" : "Network is back")
        } else if waitNetUntil == nil, !mihomo.running {
            if wasConnected, disruption == nil { disruption = (wall, "mihomo stopped") }
            if restartWithBackoff("mihomo is not running"), let e = configError {
                setPhase(.error, e)
            } else if configError == nil, !mihomo.running, Clock.awake() >= graceUntil {
                let last = mihomo.lastLine
                setPhase(.error, "mihomo keeps stopping\(last.isEmpty ? "" : ": \(last.suffix(160))")")
            }
        }

        // The kill switch must hold whatever else happens (full check every 10 s, every 5 s while locked).
        if tickCount % 2 == 0 || st.locked {
            enforce()
            st.pfEnabled = st.killSwitch || KillSwitch.pfEnabled()
            if let e = killSwitchError { Log.info("ERROR kill switch: \(e)") }
        }
        runPlace()                                                // someone may turn Wi-Fi back on
        if tickCount % 3 == 0 { DNS.redirect() }                  // reads are cheap; writes only on change
        if tickCount % 6 == 0 { st.dnsServices = DNS.snapshot() }
        if tickCount % 2 == 0 { recordSample() }
        if let e = configError { setPhase(.error, e) }
        publish()

        guard configError == nil, mihomo.running, probing != generation else { return }
        let gen = generation
        probing = gen
        let server = active?.ip ?? ""
        let doPing = tickCount % 6 == 0
        let doEgress = tickCount % 6 == 3
        // Not up yet: keep connecting instead of waiting 15–30 s for mihomo's next scheduled check.
        let doCheck = st.phase != .connected && st.phase != .degraded && !st.speedTestRunning
        work.async { [weak self] in
            let lock = NSLock()
            var latency: Int?, ping: Double?, pool = Mihomo.PoolState()
            var totals: (Int, Int64, Int64)?, at = Clock.awake(), leak = false
            let g = DispatchGroup()
            DispatchQueue.global().async(group: g) {
                // Connecting: first let an SSH connection come up, then test the tunnel.
                if doCheck {
                    let p = Mihomo.connectAndWait()
                    lock.lock(); pool = p; lock.unlock()
                    guard p.bulkUp else { return }
                }
                let v = Probes.tunnelLatency(); lock.lock(); latency = v; lock.unlock()
            }
            if doPing { DispatchQueue.global().async(group: g) { let v = Probes.ping(server); lock.lock(); ping = v; lock.unlock() } }
            if doEgress { DispatchQueue.global().async(group: g) { let v = KillSwitch.directEgressPossible(); lock.lock(); leak = v; lock.unlock() } }
            if !doCheck { DispatchQueue.global().async(group: g) { let v = Mihomo.pool(); lock.lock(); pool = v; lock.unlock() } }
            DispatchQueue.global().async(group: g) {
                let v = Mihomo.totals(); let t = Clock.awake(); lock.lock(); totals = v; at = t; lock.unlock()
            }
            let finished = g.wait(timeout: .now() + (doCheck ? 32 : 15)) == .success
            lock.lock()
            let r = (latency, ping, pool, totals, at, leak)
            lock.unlock()
            self?.q.async {
                guard let self else { return }
                if self.probing == gen { self.probing = nil }
                guard gen == self.generation, self.st.desiredOn else { return }
                if r.5 {
                    Log.info("ALERT: a direct connection bypassed the tunnel — reloading the kill switch")
                    self.enforce(force: true)
                    self.killSwitchError = self.killSwitchError ?? "traffic could bypass the tunnel"
                    self.st.killSwitch = false
                }
                // A probe round that didn't finish counts as a failure, never as "no news".
                if finished {
                    self.apply(latency: r.0, ping: doPing ? r.1 : self.st.serverPingMs, pool: r.2, totals: r.3, at: r.4)
                } else {
                    self.apply(latency: nil, ping: self.st.serverPingMs, pool: Mihomo.PoolState(), totals: nil, at: Clock.awake())
                }
            }
        }
    }

    // MARK: Wi-Fi login (captive portal)

    /// Stops the tunnel and lets only the login window out. The kill switch stays up.
    private func startWiFiLogin() -> Reply {
        guard st.desiredOn else { return .fail("The VPN is off — log in to the Wi-Fi as usual") }
        guard st.phase != .connected, st.phase != .degraded else { return .fail("The VPN already works — no login is needed") }
        if wifiLogin == nil {
            guard let iface = Probes.physicalInterface() else { return .fail("Connect to a Wi-Fi network first") }
            generation += 1
            mihomo.stop()
            guard let login = WiFiLogin(interface: iface) else {
                resumeTunnel("The Wi-Fi login could not start")
                return .fail("Could not open the Wi-Fi login page")
            }
            wifiLogin = login
            st.wifiLogin = true
            waitNetUntil = nil
            enforce()
            Log.info("Wi-Fi login started on \(iface): only the login window may use the network")
            setPhase(.connecting, "Log in to the Wi-Fi in the login window. Everything else stays blocked.")
        }
        publish()
        var r = statusReply(); r.wifiLogin = wifiLogin?.info; return r
    }

    /// Closes the opening for the login window. Doesn't touch the tunnel.
    private func endWiFiLogin() {
        guard let login = wifiLogin else { return }
        login.stop()
        wifiLogin = nil
        st.wifiLogin = false
        enforce()
        Log.info("Wi-Fi login ended")
    }

    /// Starts the tunnel again after a Wi-Fi login.
    private func resumeTunnel(_ why: String) {
        endWiFiLogin()
        noteNetwork()
        freshStart()
        _ = restartWithBackoff(why)
        if let e = configError { setPhase(.error, e) }
        publish()
    }

    private func tickWiFiLogin(_ login: WiFiLogin, _ awake: Double) {
        enforce()
        runPlace()
        if tickCount % 3 == 0 { DNS.redirect() }
        if tickCount % 2 == 0 { recordSample() }
        publish()
        if let e = killSwitchError { return resumeTunnel("Wi-Fi login stopped: \(e)") }
        if !login.running { return resumeTunnel("The Wi-Fi login proxy stopped") }
        if Probes.physicalInterface() != login.interface { return resumeTunnel("The network changed during the Wi-Fi login") }
        if awake >= login.expires { return resumeTunnel("The Wi-Fi login took too long") }

        guard probing != generation else { return }
        let gen = generation
        probing = gen
        work.async { [weak self] in
            let leak = KillSwitch.directEgressPossible()
            let online = !leak && login.online()
            self?.q.async {
                guard let self else { return }
                if self.probing == gen { self.probing = nil }
                guard self.wifiLogin === login else { return }
                if leak { self.resumeTunnel("ALERT: other traffic could get out during the Wi-Fi login") }
                else if online { self.st.loggedInToWiFi = true; self.resumeTunnel("Logged in to the Wi-Fi") }
            }
        }
    }

    // MARK: measurements → state (on q)

    private func apply(latency: Int?, ping: Double?, pool: Mihomo.PoolState, totals: (Int, Int64, Int64)?, at: Double) {
        let now = Clock.awake(), wall = Date()
        st.proxies = pool.proxies
        st.callsVia = pool.callsVia
        st.tunnelLatencyMs = latency
        st.serverPingMs = ping

        if let (n, up, down) = totals {
            st.openConnections = n
            if let last = lastTotals, up >= last.up, down >= last.down {
                let dt = max(0.5, at - last.t)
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
        for p in pool.proxies {
            if p.state == .down { proxyDownSince[p.name] = proxyDownSince[p.name] ?? now } else { proxyDownSince[p.name] = nil }
        }
        func confirmedDown(_ p: ProxyInfo) -> Bool { proxyDownSince[p.name].map { now - $0 >= proxyDownGrace } ?? false }
        let probeOK = healthy > 0 && latency != nil
        failStreak = probeOK ? 0 : failStreak + 1
        let wasUp = st.phase == .connected || st.phase == .degraded
        let up = probeOK || (healthy > 0 && wasUp && failStreak < failsBeforeDown)

        if !st.killSwitch {
            // Never claim to be connected while traffic could bypass the tunnel.
            setPhase(.error, "Kill switch is not active\(killSwitchError.map { ": \($0)" } ?? "") — traffic could bypass the tunnel")
        } else if up {
            // One failed probe is not worth a status change; two are.
            let rtUp = rt.filter { !confirmedDown($0) }.count
            let bulkUp = bulk.filter { !confirmedDown($0) }.count
            var why: [String] = []
            if bulkUp < bulk.count { why.append("\(bulkUp) of \(bulk.count) SSH connections up") }
            if rtUp < rt.count { why.append("\(rtUp) of \(rt.count) call connections up") }
            if failStreak >= 2 { why.append("test requests through the tunnel are failing") }
            setPhase(why.isEmpty ? .connected : .degraded,
                     why.isEmpty ? nil : "Tunnel works with problems: " + why.joined(separator: "; "))
            if st.connectedSince == nil { st.connectedSince = wall }
            wasConnected = true
            st.loggedInToWiFi = false
            deadSince = nil; deadSinceWall = nil
            disruption = nil
            restartDelay = 30; nextRestartAt = 0
            history.endOutage()
            refreshPublicIP(now)
        } else {
            if deadSince == nil { deadSince = now; deadSinceWall = wall }
            if now < graceUntil || waitNetUntil != nil {
                setPhase(.connecting, waitNetUntil != nil ? "Waiting for the network…" : connectingText)
            } else if healthy > 0, Probes.defaultInterface() == nil {
                // The tunnel is up, but apps have no DNS until macOS accepts the Wi-Fi: restarting won't help.
                setPhase(.connecting, "The tunnel is ready — waiting for macOS to accept this Wi-Fi (up to a minute or two)…")
            } else {
                st.connectedSince = nil
                let offline = Probes.networkAddress() == nil
                let reason: String
                if offline, st.locked, placeOn { reason = "No network. The lock keeps Wi-Fi off, so plug in a cable" }
                else if offline { reason = "No network (Wi-Fi or cable is off)" }
                else if !pool.apiReachable { reason = "mihomo is not responding" }
                else { reason = healthy == 0 ? "No connection to the server" : "The tunnel does not pass traffic" }
                setPhase(.error, "\(reason) (\(serverLabel)). \(blockedHint)")
                if wasConnected {
                    history.beginOutage(disruption?.reason ?? reason, start: disruption?.start ?? deadSinceWall ?? wall)
                }
                // Watchdog: restarting can't fix a missing network; otherwise back off.
                if !offline, let d = deadSince, now - d >= graceSeconds, !st.speedTestRunning {
                    _ = restartWithBackoff("Watchdog: tunnel down for \(Int(now - d)) s")
                }
            }
        }
        publish()
    }

    /// Public IP: right after (re)connecting, then every 10 minutes.
    private func refreshPublicIP(_ now: Double) {
        guard now >= nextIPCheck else { return }
        nextIPCheck = now + 600
        let gen = generation
        work.async { [weak self] in
            let ip = Probes.publicIP()
            self?.q.async {
                guard let self, gen == self.generation, self.st.desiredOn else { return }
                if ip == nil { self.nextIPCheck = Clock.awake() + 30 }
                self.st.publicIP = ip
                self.publish()
            }
        }
    }

    private func recordSample() {
        history.add(Sample(t: Date(), phase: st.phase, tunnelMs: st.tunnelLatencyMs, pingMs: st.serverPingMs,
                           up: st.uploadBytesPerSec, down: st.downloadBytesPerSec))
    }

    // MARK: commands (called from socket threads)

    private func statusReply() -> Reply { var r = Reply(); r.status = st; return r }

    func handle(_ req: Request) -> Reply {
        switch req.cmd {
        case .status:
            var r = Reply(); r.status = snapshot(); return r

        case .connect:
            return q.sync {
                // "Turn on" (no server given) uses the starred default; a given id switches to it.
                let wanted = req.serverID ?? (st.desiredOn ? activeID : nil)
                let switching = st.desiredOn && wanted != nil && wanted != activeID
                if !st.desiredOn || switching || st.phase == .error || st.phase == .notSetUp {
                    if switching { Log.info("Switching server") }
                    if let e = turnOn(userInitiated: true, serverID: wanted) {
                        refreshLocalState(); publish(); return .fail(e)
                    }
                }
                refreshLocalState(); publish()
                return statusReply()
            }

        case .disconnect:
            return q.sync {
                // Enforced here, not only in the app: no client can open direct internet while locked.
                if st.locked { return .fail("The VPN is locked on — open the lock first") }
                turnOff(); refreshLocalState(); publish()
                return statusReply()
            }

        case .setLock:
            guard let on = req.locked else { return .fail("The lock state is missing") }
            // The user's settings are saved before anything changes; without that there is no lock.
            // Not on `q`: an earlier restore may still be running.
            var saved = false
            if on {
                let answer: Reply? = q.sync {
                    if st.locked { return statusReply() }
                    if locking { return .fail("The lock is already closing") }
                    if let e = Controller.lockProblem(desiredOn: st.desiredOn, phase: st.phase) { return .fail(e) }
                    locking = true
                    return nil
                }
                if let answer { return answer }
                saved = placeQ.sync { place.capture() }
            }
            return q.sync {
                defer { if on { locking = false; if !st.locked { restorePlace() } } }    // refused after all
                if on, !saved { return .fail("Could not save your current settings (is the disk full?), so the lock stays open") }
                guard on != st.locked else { return statusReply() }
                if on, let e = Controller.lockProblem(desiredOn: st.desiredOn, phase: st.phase) { return .fail(e) }
                guard Store.setLocked(on) else { return .fail("Could not save the lock (is the disk full?)") }
                st.locked = on
                enforce()       // stricter rules when locked, the normal ones back when not
                if on, let e = killSwitchError {
                    _ = Store.setLocked(false); st.locked = false
                    enforce()
                    publish()
                    return .fail("Could not lock: \(e)")
                }
                if on { KillSwitch.dropLANStates(); startPlace() } else { stopPlace() }
                Log.info(on ? "VPN locked on" : "VPN unlocked")
                publish()
                return statusReply()
            }

        case .startWiFiLogin:
            return q.sync { startWiFiLogin() }

        case .stopWiFiLogin:
            return q.sync {
                if wifiLogin != nil {
                    st.loggedInToWiFi = req.loggedIn == true
                    resumeTunnel(st.loggedInToWiFi ? "Logged in to the Wi-Fi" : "Wi-Fi login closed")
                }
                return statusReply()
            }

        case .history:
            return q.sync {
                var r = Reply(); r.history = history.reply(range: max(60, req.rangeSeconds ?? 3600)); return r
            }

        case .connections:
            var r = Reply()
            r.connections = Array(Mihomo.connections()
                .sorted { $0.upload + $0.download > $1.upload + $1.download }.prefix(300))
            return r

        case .logs:
            var r = Reply(); r.logs = Log.tail(req.lines ?? 300); return r

        case .speedTest:
            return q.sync {
                guard st.phase == .connected || st.phase == .degraded else {
                    return .fail("The speed test works only while the VPN is connected")
                }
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
                    return .fail("The leak test works only while the VPN is connected")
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
            guard var s = req.settings else { return .fail("Settings are missing") }
            if s.server(s.defaultServerID) == nil { s.defaultServerID = s.servers.first?.id }
            if let e = s.validationError() { return .fail(e) }
            return q.sync {
                if st.desiredOn, let cur = settings.server(activeID) {
                    guard let still = s.server(cur.id) else {
                        return .fail("You cannot delete the server the VPN is using now — turn the VPN off first")
                    }
                    if still.endpoint != cur.endpoint {
                        return .fail("You cannot change the address of the server the VPN is using now — turn the VPN off first")
                    }
                }
                // Keep servers a concurrent setup just added.
                for id in settingUp where s.server(id) == nil { if let sv = settings.server(id) { s.servers.append(sv) } }
                let tunnelChanged = s.poolSize != settings.poolSize || s.realtimePoolSize != settings.realtimePoolSize
                guard Store.saveSettings(s) else { return .fail("Could not save the settings (is the disk full?)") }
                settings = s
                Store.pruneServerDirs(keeping: s, alsoKeep: settingUp)
                syncSettingsState()
                Log.info("Settings saved: \(s.servers.count) server(s), default \(s.defaultServer?.displayName ?? "-"), pool \(s.poolSize)+\(s.realtimePoolSize), LAN \(s.allowLAN)")
                if st.desiredOn {
                    if tunnelChanged {
                        applyWhileOn()
                    } else {
                        enforce()   // server list or LAN rule changed
                    }
                } else {
                    setPhase(st.setupDone ? .off : .notSetUp)
                }
                publish()
                return statusReply()
            }

        case .prepareSetup:
            return q.sync {
                Store.ensureStateDir()
                if !fileExists(RB.tunnelKey) {
                    let r = sh("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "rbear-tunnel", "-f", RB.tunnelKey])
                    if !r.ok { return .fail("Could not create the tunnel key: \(r.err.trimmed)") }
                }
                guard let pub = readFile(RB.tunnelKey + ".pub")?.trimmed, !pub.isEmpty else {
                    return .fail("Could not read the tunnel key")
                }
                var r = Reply(); r.publicKey = pub; return r
            }

        case .completeSetup:
            guard let sv = req.server, let keys = req.hostKeys else { return .fail("Server or its host keys are missing") }
            if let e = sv.validationError() { return .fail(e) }
            let clean = Settings.normalizeHostKeys(keys)
            guard !clean.isEmpty else { return .fail("No host keys received from the server") }
            let blocked: Reply? = q.sync {
                if st.desiredOn, let cur = settings.server(activeID), cur.id == sv.id, cur.endpoint != sv.endpoint {
                    return .fail("You cannot change the address of the server the VPN is using now — turn the VPN off first")
                }
                if settings.server(sv.id) == nil && settings.servers.count >= 20 { return .fail("Too many servers") }
                settingUp.insert(sv.id)
                return nil
            }
            if let blocked { return blocked }
            defer { q.sync { _ = settingUp.remove(sv.id) } }
            // Verify with temporary files on this thread: the server's working
            // keys stay untouched unless it really works, and q stays free.
            // (While the VPN is on, this check itself goes through the tunnel.)
            Store.ensureServerDir(sv.id)
            let tmpKnown = Store.knownHostsFile(sv.id) + ".new"
            guard writeFile(tmpKnown, clean.map { "\(sv.hostSpec) \($0)" }.joined(separator: "\n") + "\n") else {
                return .fail("Could not write the server keys")
            }
            if let e = Probes.verifyForwarding(sv, knownHosts: tmpKnown) {
                try? FileManager.default.removeItem(atPath: tmpKnown)
                return .fail("The tunnel test failed: \(e)")
            }
            return q.sync {
                guard writeFile(Store.hostKeysFile(sv.id), clean.joined(separator: "\n") + "\n"),
                      rename(tmpKnown, Store.knownHostsFile(sv.id)) == 0,
                      writeFile(Store.setupMarker(sv.id), sv.endpoint + "\n") else {
                    return .fail("Could not save the server keys")
                }
                var next = settings
                if let i = next.servers.firstIndex(where: { $0.id == sv.id }) { next.servers[i] = sv } else { next.servers.append(sv) }
                if next.server(next.defaultServerID) == nil { next.defaultServerID = sv.id }
                guard Store.saveSettings(next) else { return .fail("Could not save the settings (is the disk full?)") }
                settings = next
                syncSettingsState()
                Log.info("Setup complete for \(sv.displayName) (\(sv.endpoint))")
                if st.desiredOn {
                    if sv.id == activeID {
                        applyWhileOn()
                    } else {
                        enforce()   // allow the new server
                    }
                } else {
                    setPhase(st.setupDone ? .off : .notSetUp)
                }
                publish()
                return statusReply()
            }
        }
    }

    /// New tunnel settings for the same server while on: reload rules and restart mihomo.
    private func applyWhileOn() {
        endWiFiLogin()
        enforce()
        configError = active.map { mihomo.writeConfig(settings, server: $0) } ?? "Server not found"
        if let e = configError { setPhase(.error, e); return }
        freshStart()
        mihomo.stop()
        startMihomo()
    }
}
