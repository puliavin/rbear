import Foundation
import RBearCore

/// Persistent state: settings (server list), desired on/off, active server,
/// per-server setup (host keys bound to user@ip:port), history.
enum Store {
    static let settingsBackup = RB.settingsFile + ".bak"
    static let legacySetupMarker = RB.stateDir + "/setup-server"   // ≤ 2.0.1

    static func hostKeysFile(_ id: String) -> String { RB.serverDir(id) + "/host_keys" }
    static func knownHostsFile(_ id: String) -> String { RB.serverDir(id) + "/known_hosts" }
    static func setupMarker(_ id: String) -> String { RB.serverDir(id) + "/setup" }

    static func ensureStateDir() {
        let fm = FileManager.default
        for d in [RB.stateDir, RB.historyDir, RB.serversDir] where !fm.fileExists(atPath: d) {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        chmod(RB.stateDir, 0o700)
        chown(RB.stateDir, 0, 0)
    }

    static func ensureServerDir(_ id: String) {
        try? FileManager.default.createDirectory(atPath: RB.serverDir(id), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    static func loadSettings() -> Settings {
        var loaded: Settings?
        for path in [RB.settingsFile, settingsBackup] {
            guard let d = FileManager.default.contents(atPath: path) else { continue }
            if let s = try? JSON.decoder.decode(Settings.self, from: d) {
                if path == settingsBackup { Log.info("settings.json unreadable — using the backup") }
                loaded = s
                break
            }
            // Keep the unreadable file for inspection; never overwrite the backup with defaults.
            _ = rename(path, path + ".corrupt")
            Log.info("Unreadable \(path) moved to \(path).corrupt")
        }
        if loaded == nil, let migrated = migrateBashConf() { loaded = migrated }
        guard var s = loaded else { return Settings() }
        migrateSingleServerLayout(&s)
        saveSettings(s)
        return s
    }

    @discardableResult
    static func saveSettings(_ s: Settings) -> Bool {
        guard let d = try? JSON.encoder.encode(s) else { return false }
        let text = String(decoding: d, as: UTF8.self)
        guard writeFile(RB.settingsFile, text) else { Log.info("ERROR: cannot write settings (disk full?)"); return false }
        writeFile(settingsBackup, text)
        return true
    }

    /// One-time import of the bash-era rbear.conf (KEY="value" lines).
    static func migrateBashConf() -> Settings? {
        guard let text = readFile(RB.legacyConf) else { return nil }
        var kv: [String: String] = [:]
        for raw in text.lines {
            var l = raw.trimmed
            if l.hasPrefix("#") || l.isEmpty { continue }
            if l.hasPrefix("export ") { l = String(l.dropFirst(7)) }
            let p = l.split(separator: "=", maxSplits: 1).map { String($0).trimmed }
            guard p.count == 2 else { continue }
            var v = p[1]
            if let q = v.first, q == "\"" || q == "'", let end = v.dropFirst().firstIndex(of: q) {
                v = String(v[v.index(after: v.startIndex)..<end])          // quoted value
            } else if let hash = v.firstIndex(of: "#") {
                v = String(v[..<hash]).trimmed                              // inline comment
            }
            kv[p[0]] = v
        }
        var s = Settings()
        let sv = ServerProfile(id: "legacy", name: "", ip: kv["SSH_IP"] ?? "",
                               port: Int(kv["SSH_PORT"] ?? "") ?? 22, user: kv["SSH_USER"] ?? "root")
        s.servers = [sv]
        s.defaultServerID = sv.id
        s.poolSize = Int(kv["POOL_SIZE"] ?? "") ?? 6
        s.realtimePoolSize = Int(kv["RT_POOL_SIZE"] ?? "") ?? 2
        s.allowLAN = (kv["ALLOW_LAN"] ?? "1") == "1"
        guard s.validationError() == nil else {
            Log.info("Legacy rbear.conf ignored: \(s.validationError() ?? "")")
            return nil
        }
        // The bash version had installed the tunnel key on this server.
        if fileExists(RB.tunnelKey), fileExists(RB.legacyHostKeysFile), !fileExists(legacySetupMarker) {
            _ = writeFile(legacySetupMarker, sv.endpoint + "\n")
        }
        _ = rename(RB.legacyConf, RB.legacyConf + ".migrated")
        Log.info("Migrated settings from the bash version: \(sv.endpoint)")
        return s
    }

    /// ≤ 2.0.1 kept one server's host keys globally: move them under that server.
    static func migrateSingleServerLayout(_ s: inout Settings) {
        guard fileExists(RB.legacyHostKeysFile) else { return }
        let marker = (readFile(legacySetupMarker) ?? "").trimmed
        if let sv = s.servers.first(where: { $0.endpoint == marker }) {
            ensureServerDir(sv.id)
            let keys = Settings.normalizeHostKeys((readFile(RB.legacyHostKeysFile) ?? "").lines)
            if !keys.isEmpty {
                _ = writeFile(hostKeysFile(sv.id), keys.joined(separator: "\n") + "\n")
                _ = writeFile(knownHostsFile(sv.id), keys.map { "\(sv.hostSpec) \($0)" }.joined(separator: "\n") + "\n")
                _ = writeFile(setupMarker(sv.id), sv.endpoint + "\n")
                Log.info("Moved host keys of \(sv.endpoint) to the per-server layout")
            }
        }
        for f in [RB.legacyHostKeysFile, RB.legacyKnownHostsFile, legacySetupMarker] {
            try? FileManager.default.removeItem(atPath: f)
        }
    }

    static func setupDone(_ sv: ServerProfile) -> Bool {
        fileExists(RB.tunnelKey) && fileExists(hostKeysFile(sv.id))
            && (readFile(setupMarker(sv.id)) ?? "").trimmed == sv.endpoint
    }

    /// Removes per-server data of servers no longer in the list (except ones being set up right now).
    static func pruneServerDirs(keeping s: Settings, alsoKeep: Set<String> = []) {
        let keep = Set(s.servers.map(\.id)).union(alsoKeep)
        for d in (try? FileManager.default.contentsOfDirectory(atPath: RB.serversDir)) ?? [] where !keep.contains(d) {
            try? FileManager.default.removeItem(atPath: RB.serverDir(d))
            Log.info("Removed data of deleted server \(d)")
        }
    }

    /// "Off" is the absence of the file: unlinking works even on a full disk, so a
    /// failed write can never turn the VPN (and its kill switch) back on at boot.
    static var desiredOn: Bool {
        get { (readFile(RB.desiredFile) ?? "").trimmed == "on" }
        set {
            if newValue { writeFile(RB.desiredFile, "on\n") } else { unlink(RB.desiredFile) }
        }
    }

    /// The lock only means something while the VPN is wanted on.
    static var locked: Bool { fileExists(RB.lockedFile) }

    /// False if the change could not be made durable (e.g. the disk is full).
    static func setLocked(_ on: Bool) -> Bool {
        if on { return writeFile(RB.desiredFile, "on\n") && writeFile(RB.lockedFile, "locked\n") }
        unlink(RB.lockedFile)
        return !locked
    }

    static var activeServerID: String? {
        get { (readFile(RB.activeServerFile) ?? "").trimmed.nilIfEmpty }
        set { _ = writeFile(RB.activeServerFile, (newValue ?? "") + "\n") }
    }
}


/// Samples every 10 s (JSONL per day, kept 7 days) and outages (kept 30 days).
final class History {
    private(set) var samples: [Sample] = []
    private(set) var outages: [Outage] = []
    private var currentDay = ""
    private let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private var outagesFile: String { RB.historyDir + "/outages.json" }
    static let keepSamples: TimeInterval = 7 * 86400
    static let keepOutages: TimeInterval = 30 * 86400

    init() {
        let cutoff = Date().addingTimeInterval(-History.keepSamples)
        for f in dayFiles() {
            for l in (readFile(RB.historyDir + "/" + f) ?? "").lines {
                if let s = try? JSON.decoder.decode(Sample.self, from: Data(l.utf8)), s.t >= cutoff { samples.append(s) }
            }
        }
        if let d = FileManager.default.contents(atPath: outagesFile),
           let o = try? JSON.decoder.decode([Outage].self, from: d) {
            // Outage reasons written by 2.0.x were Russian; show them in English.
            let legacy: [String: String] = [
                "\u{0421}\u{043e}\u{043d} / \u{043f}\u{0440}\u{043e}\u{0431}\u{0443}\u{0436}\u{0434}\u{0435}\u{043d}\u{0438}\u{0435}": "Sleep / wake",
                "mihomo \u{0437}\u{0430}\u{0432}\u{0435}\u{0440}\u{0448}\u{0438}\u{043b}\u{0441}\u{044f}": "mihomo stopped",
                "mihomo \u{043d}\u{0435} \u{043e}\u{0442}\u{0432}\u{0435}\u{0447}\u{0430}\u{0435}\u{0442}": "mihomo is not responding",
                "\u{041d}\u{0435}\u{0442} \u{0441}\u{0432}\u{044f}\u{0437}\u{0438} \u{0441} \u{0441}\u{0435}\u{0440}\u{0432}\u{0435}\u{0440}\u{043e}\u{043c}": "No connection to the server",
            ]
            outages = o.map { var x = $0; if let en = legacy[x.reason] { x.reason = en }; return x }
            // An outage left open by a crash/reboot ends at the last known sample.
            if let i = outages.indices.last, outages[i].end == nil {
                outages[i].end = max(outages[i].start, samples.last?.t ?? outages[i].start)
            }
        }
        prune()
    }

    private func dayFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: RB.historyDir)) ?? []).filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    /// Drops day files older than the retention window and old outages.
    private func prune() {
        let oldest = Date().addingTimeInterval(-History.keepSamples - 86400)
        for f in dayFiles() {
            if let day = dayFmt.date(from: String(f.dropLast(6))), day < oldest {
                try? FileManager.default.removeItem(atPath: RB.historyDir + "/" + f)
            }
        }
        let before = outages.count
        outages.removeAll { ($0.end ?? Date()) < Date().addingTimeInterval(-History.keepOutages) }
        if outages.count != before { saveOutages() }
    }

    func add(_ s: Sample) {
        samples.append(s)
        let cutoff = Date().addingTimeInterval(-History.keepSamples)
        if let first = samples.first, first.t < cutoff { samples.removeAll { $0.t < cutoff } }
        let day = dayFmt.string(from: s.t)
        if day != currentDay { currentDay = day; prune() }
        guard let d = try? JSON.encoder.encode(s) else { return }
        appendLine(RB.historyDir + "/" + day + ".jsonl", String(decoding: d, as: UTF8.self))
    }

    var openOutage: Outage? { outages.last.flatMap { $0.end == nil ? $0 : nil } }

    func beginOutage(_ reason: String, start: Date) {
        guard openOutage == nil else { return }
        outages.append(Outage(start: start, end: nil, reason: reason))
        saveOutages()
        Log.info("Outage started: \(reason)")
    }

    func endOutage(at end: Date = Date()) {
        guard let i = outages.indices.last, outages[i].end == nil else { return }
        outages[i].end = max(outages[i].start, end)
        saveOutages()
        Log.info("Outage ended after \(Int(outages[i].duration)) s")
    }

    private func saveOutages() {
        if let d = try? JSON.encoder.encode(outages) { writeFile(outagesFile, String(decoding: d, as: UTF8.self)) }
    }

    func reply(range: TimeInterval) -> HistoryReply {
        let from = Date().addingTimeInterval(-range)
        var pts = samples.filter { $0.t >= from }

        // Uptime weighted by time (each sample stands for the gap to the next, ≤ 20 s).
        var wanted = 0.0, good = 0.0
        for (i, s) in pts.enumerated() where s.phase != .off && s.phase != .notSetUp {
            let next = i + 1 < pts.count ? pts[i + 1].t : Date()
            let w = min(20, max(0, next.timeIntervalSince(s.t)))
            wanted += w
            if s.phase == .connected || s.phase == .degraded { good += w }
        }
        let uptime = wanted > 0 ? good / wanted : nil

        // Downsample to ≤ 720 points (keep worst-case latency and worst phase per bucket).
        if pts.count > 720 {
            let step = Int((Double(pts.count) / 720).rounded(.up))
            pts = stride(from: 0, to: pts.count, by: step).map { i in
                let chunk = pts[i..<min(i + step, pts.count)]
                var s = chunk.last!
                s.tunnelMs = chunk.compactMap(\.tunnelMs).max()
                s.pingMs = chunk.compactMap(\.pingMs).max()
                s.up = chunk.map(\.up).reduce(0, +) / Double(chunk.count)
                s.down = chunk.map(\.down).reduce(0, +) / Double(chunk.count)
                if let bad = chunk.first(where: { $0.phase == .error || $0.phase == .connecting }) { s.phase = bad.phase }
                return s
            }
        }
        return HistoryReply(samples: pts, outages: outages.filter { ($0.end ?? Date()) >= from }, uptimeFraction: uptime)
    }
}
